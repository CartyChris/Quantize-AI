#!/usr/bin/env python3
"""Quantize AI — search a model's weights.

One query, ranked results in sections:
  tensors      tensor names, with synonyms and layer:N name:x shape:N bits:N
  numbers      max>x, std<x, zeros>n%, nan, outliers, value:x (exact coordinates)
  tokens       substring or /regex/ over the vocabulary, with nearest neighbours in embedding space
  concept      MLP neurons whose output weights point toward the query's words (read through the unembedding)
  activations  MLP neurons that fire on the query text more than on neutral text            (MLX / Safetensors only)

Nothing here writes to a model. Tensors are read one at a time (chunks of rows), so memory stays low. Everything
but `activations` needs only numpy (and mlx for MLX-quantized folders). Lines starting with "QAI " are JSON.
Matches are statistical associations in the weights, never stored facts.
"""
import argparse
import hashlib
import json
import os
import re
import struct
import sys
from pathlib import Path

import numpy as np

from qai_explain import GGUF
from qai_lab import is_gguf
from qai_wsp import emit, fail, layers_of

CHUNK = 8192          # vocabulary rows handled at a time
VALUES = 2_000_000    # weights handled at a time when scanning a tensor
KINDS = ("auto", "tensors", "numbers", "tokens", "concept", "activations")
DTYPES = {"F32": np.float32, "F16": np.float16, "BF16": np.uint16, "F64": np.float64, "U32": np.uint32}

SYNONYMS = {
    "attention": ["attn", "attention"], "attn": ["attn", "attention"], "self_attn": ["attn", "attention"],
    "mlp": ["mlp", "ffn", "feed_forward"], "feedforward": ["mlp", "ffn", "feed_forward"], "ffn": ["mlp", "ffn", "feed_forward"],
    "embedding": ["embed", "token_embd", "wte"], "embeddings": ["embed", "token_embd", "wte"], "embed": ["embed", "token_embd", "wte"],
    "output": ["lm_head", "output.weight"], "lm_head": ["lm_head", "output.weight"],
    "norm": ["norm", "ln_"], "layernorm": ["norm", "ln_"],
}
STOP = set("a an and are as about at be by can do does for from how i in is it its know me model neuron neurons of on or "
           "show tell that the their them this to weight weights what where which who why with find search part parts "
           "related layer tensor tensors".split())
NEUTRAL = ("The meeting was moved to later in the week so that more people could attend. She put the book back on the shelf "
           "and made a cup of tea. It usually takes about an hour to get there by road. The report has three sections and a "
           "short summary at the end. Please check the list again before you send it. They walked along the path until the "
           "light began to fade. A new version of the schedule will be shared tomorrow morning. The table near the window "
           "was already taken, so we sat by the door. In 1998 the company had about forty staff, and by 2015 it had 300. "
           "\"Is this yours?\" he asked, holding up a blue umbrella. The recipe needs two eggs, some flour and a pinch of salt. "
           "Scientists measured the temperature every day for a month. def add(a, b): return a + b. Thank you for your email; "
           "I will reply as soon as I can. The children played in the garden while their parents talked.")
HELD_OUT = "He left his keys on the counter and had to go back for them. The weather stayed mild for most of the afternoon."


# ---- Reading the tensors --------------------------------------------------------------------------------------------

class Folder:
    """A safetensors folder, Hugging Face or MLX (including MLX-quantized), read one slice at a time."""

    def __init__(self, path):
        self.path = Path(path)
        cfg = self.path / "config.json"
        self.config = json.loads(cfg.read_text(encoding="utf-8")) if cfg.exists() else {}
        self.quant = self.config.get("quantization") or {}
        if (self.config.get("quantization_config") or {}).get("quant_method") not in (None, "") and not self.quant:
            fail("This model is quantized in a format search cannot read (only MLX quantization and GGUF are supported).")
        self.head = {}
        for f in sorted(self.path.glob("*.safetensors")):
            with open(f, "rb") as fh:
                n = struct.unpack("<Q", fh.read(8))[0]
                for name, info in json.loads(fh.read(n)).items():
                    if name != "__metadata__":
                        self.head[name] = (f, 8 + n + info["data_offsets"][0], info["dtype"], info["shape"])
        if not self.head:
            fail("No safetensors or GGUF weights were found here. PyTorch .bin and other formats are not supported.")
        self.names = [n for n in self.head if not (n.endswith((".scales", ".biases")) and n.rsplit(".", 1)[0] + ".scales" in self.head)]

    def files(self):
        return sorted({v[0] for v in self.head.values()})

    def _q(self, name):
        stem = name.removesuffix(".weight")
        if name == stem or stem + ".scales" not in self.head:
            return None
        q = self.quant.get(stem)
        q = q if isinstance(q, dict) else self.quant
        return stem, int(q.get("bits", 4)), int(q.get("group_size", 64))

    def dtype(self, name):
        q = self._q(name)
        return f"{q[1]}-bit" if q else self.head[name][2]

    def bits(self, name):
        q = self._q(name)
        return q[1] if q else {"F64": 64, "F32": 32, "F16": 16, "BF16": 16}.get(self.head[name][2], 8)

    def shape(self, name):
        s = list(self.head[name][3])
        q = self._q(name)
        if q:
            s[-1] = s[-1] * 32 // q[1]
        return s

    def _raw(self, name, lo, hi):
        f, off, dt, shape = self.head[name]
        if dt not in DTYPES:
            raise ValueError(f"{dt} weights cannot be read")
        a = np.memmap(f, dtype=DTYPES[dt], mode="r", offset=off, shape=tuple(shape or [1]))[lo:hi]
        return (np.array(a).astype(np.uint32) << 16).view(np.float32) if dt == "BF16" else np.array(a)

    def rows(self, name, lo=0, hi=None):
        q = self._q(name)
        if not q:
            if self.head[name][2] == "U32":
                raise ValueError("packed integers without their scales")
            return self._raw(name, lo, hi).astype(np.float32)
        stem, bits, group = q
        try:
            import mlx.core as mx
        except ImportError:
            fail("This model is MLX-quantized and MLX is not installed, so its weights cannot be read here.")

        part = lambda n: mx.array(self._raw(n, lo, hi))

        w = mx.dequantize(part(name), part(stem + ".scales"), part(stem + ".biases") if stem + ".biases" in self.head else None, group, bits)
        return np.array(w.astype(mx.float32))


class GGUFStore(GGUF):
    def __init__(self, path):
        super().__init__(path)
        self.path = Path(path)
        self.names = list(self.t)

    def files(self):
        return [self.path]

    def dtype(self, name):
        return self.t[name].tensor_type.name

    def bits(self, name):
        n = self.dtype(name)
        m = re.match(r"(?:I?Q|F|BF|I)(\d+)", n)
        return int(m.group(1)) if m else 0

    def rows(self, name, lo=0, hi=None):
        t = self.t[name]
        d = t.data if t.data.ndim > 1 else t.data.reshape(1, -1)
        if t.data.ndim == 1:
            return self.q.dequantize(np.asarray(t.data), t.tensor_type).astype(np.float32)[lo:hi]
        return self.q.dequantize(np.asarray(d[lo:hi]), t.tensor_type).astype(np.float32)


def layer_of(name):
    m = re.search(r"(?:^|\.)(?:layers|blk|h|blocks)\.(\d+)\.", name)
    return int(m.group(1)) if m else None


def scan_chunks(m, name):
    """(first flat index, values) pieces of one tensor."""
    shape = m.shape(name)
    per = int(np.prod(shape[1:])) if len(shape) > 1 else 1
    step = max(1, VALUES // per)
    for lo in range(0, shape[0] if shape else 1, step):
        yield lo * per, m.rows(name, lo, lo + step).reshape(-1)


def scan(m, name):
    n = total = sq = zeros = nan = inf = 0
    mx_, mn, big, at = -np.inf, np.inf, -1.0, 0
    for base, v in scan_chunks(m, name):
        fin = np.isfinite(v)
        nan += int(np.isnan(v).sum()); inf += int(np.isinf(v).sum())
        zeros += int((v == 0).sum()); n += v.size
        g = v[fin].astype(np.float64)
        if g.size:
            total += float(g.sum()); sq += float((g * g).sum())
            mx_, mn = max(mx_, float(g.max())), min(mn, float(g.min()))
            a = np.where(fin, np.abs(v), -1)
            i = int(a.argmax())
            if a[i] > big:
                big, at = float(a[i]), base + i
    good = max(1, n - nan - inf)
    mean = total / good
    std = max(0.0, sq / good - mean * mean) ** 0.5
    out = 0
    if std > 0:
        for _, v in scan_chunks(m, name):
            out += int((np.abs(v - mean) > 6 * std).sum())
    return {"n": n, "mean": mean, "std": std, "max": mx_ if mx_ > -np.inf else 0.0, "min": mn if mn < np.inf else 0.0,
            "absmax": max(big, 0.0), "at": at, "zeros": zeros / max(1, n), "nan": nan, "inf": inf, "outliers": out,
            "z": (big - abs(mean)) / std if std > 0 and big >= 0 else 0.0}


def cache_path(path):
    root = os.environ.get("QAI_CACHE")
    if not root:
        root = Path.home() / ("Library/Caches/QuantizeAI" if sys.platform == "darwin" else ".cache/quantize-ai") / "search"
    return Path(root) / (hashlib.sha1(str(Path(path).resolve()).encode()).hexdigest()[:20] + ".json")


def statistics(m, names):
    """Exact per-tensor statistics, remembered until a weight file changes."""
    sig = [[f.name, f.stat().st_mtime_ns, f.stat().st_size] for f in m.files()]
    p = cache_path(m.path)
    try:
        c = json.loads(p.read_text(encoding="utf-8"))
        have = c["stats"] if c["sig"] == sig else {}
    except (OSError, ValueError, KeyError):
        have = {}
    todo = [n for n in names if n not in have]
    for i, name in enumerate(todo):
        try:
            have[name] = scan(m, name)
        except ValueError as exc:
            have[name] = {"skipped": str(exc)}
        if i % 10 == 0:
            emit("progress", fraction=(i + 1) / len(todo), note=f"Measuring tensor {i + 1} of {len(todo)}")
    if todo:
        try:
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(json.dumps({"sig": sig, "stats": have}))
        except OSError:
            pass
    return {n: have[n] for n in names if "skipped" not in have[n]}


# ---- The query ------------------------------------------------------------------------------------------------------

def parse(query):
    q = {"layer": None, "name": [], "shape": None, "bits": None, "numeric": [], "words": [], "regex": None, "text": query.strip()}
    text = query.strip()
    m = re.fullmatch(r"/(.+)/", text)
    if m:
        q["regex"] = m.group(1)
        return q
    text = re.sub(r"\b(max|min|std|mean|zeros)\s*([<>])\s*(-?[\d.]+(?:e-?\d+)?)\s*%?",
                  lambda g: q["numeric"].append((g[1].lower(), g[2], float(g[3]))) or " ", text, flags=re.I)
    rest = []
    for w in text.split():
        low = w.lower()
        key, _, val = low.partition(":")
        if val and key == "layer" and val.isdigit():
            q["layer"] = int(val)
        elif val and key == "name":
            q["name"].append(val)
        elif val and key == "bits" and val.isdigit():
            q["bits"] = int(val)
        elif val and key == "shape" and re.fullmatch(r"\d+([x×,]\d+)*", val):
            q["shape"] = [int(x) for x in re.split(r"[x×,]", val)]
        elif val and key == "value":
            try:
                float(val)
            except ValueError:
                fail(f"value: needs a number, not “{val}”.")
            q["numeric"].append(("value", "=", val))
        elif low in ("nan", "outliers", "zeros", "inf"):
            q["numeric"].append(("nan" if low == "inf" else low, "", 0.0))
        else:
            rest.append(w)
    q["words"] = rest
    return q


def keeps(m, q, name):
    """Does a tensor pass the layer:/name:/shape:/bits: operators?"""
    if q["layer"] is not None and layer_of(name) != q["layer"]:
        return False
    if any(x not in name.lower() for x in q["name"]):
        return False
    if q["bits"] is not None and m.bits(name) != q["bits"]:
        return False
    if q["shape"] is not None:
        s = m.shape(name)
        if len(q["shape"]) == 1:
            return q["shape"][0] in s
        return s == q["shape"]
    return True


def hit(kind, title, snippet, score, tensor=None, layer=None, index=None, axis=None, **extra):
    return {"kind": kind, "title": title, "snippet": snippet, "score": round(float(score), 4), "tensor": tensor,
            "layer": layer_of(tensor) if layer is None and tensor else layer, "index": index, "axis": axis, **extra}


def section(kind, title, hits, note="", weak=False, total=None):
    return {"kind": kind, "title": title, "hits": hits, "note": note, "weak": weak, "total": len(hits) if total is None else total}


def shape_text(s):
    return " × ".join(map(str, s))


def find_tensors(m, q, limit):
    words = []
    text = " ".join(q["words"]).lower().replace("feed forward", "ffn").replace("feed-forward", "ffn").replace("output head", "output")
    for w in text.split():
        if w not in ("layer", "layers", "tensor", "tensors", "weight", "weights", "the", "block"):
            words.append((w, SYNONYMS.get(w, [w])))
    found = []
    for name in m.names:
        low = name.lower()
        if keeps(m, q, name) and all(any(a in low for a in alts) for _, alts in words):
            score = 1.0 if not words else sum(1.0 if w in low else 0.8 for w, _ in words) / len(words)
            found.append((score, layer_of(name) if layer_of(name) is not None else -1, name))
    found.sort(key=lambda f: (-f[0], f[1], f[2]))
    hits = [hit("tensor", name, f"{shape_text(m.shape(name))} · {m.dtype(name)}", s, tensor=name) for s, _, name in found[:limit]]
    note = ""
    if any(w in ("output", "lm_head") for w, _ in words) and not any("lm_head" in n or n == "output.weight" for n in m.names):
        note = "This model has no separate output matrix: the embedding is used for both input and output."
    return section("tensors", "Tensors", hits, note, total=len(found))


def coords(flat, shape):
    return [int(x) for x in np.unravel_index(flat, shape or [1])]


def find_numbers(m, q, limit):
    names = [n for n in m.names if keeps(m, q, n)]
    st = statistics(m, names)
    out, notes, weak = [], [], False
    for kind, op, arg in q["numeric"]:
        if kind == "value":
            x, typed = float(arg), arg.lower()
            digits = len(typed.split("e")[0].partition(".")[2])
            exp = int(typed.partition("e")[2] or 0)
            # A decimal means "anything that rounds to this"; a whole number means exactly it.
            tol = 0.5 * 10.0 ** (exp - digits) + abs(x) * 1e-7 if "." in typed or "e" in typed else 0.0
            total, got = 0, []
            for name, s in st.items():
                if not (s["min"] - tol <= x <= s["max"] + tol):
                    continue
                for base, v in scan_chunks(m, name):
                    idx = np.flatnonzero(np.abs(v.astype(np.float64) - x) <= tol)
                    total += int(idx.size)
                    got += [(abs(float(v[i]) - x), name, base + int(i), float(v[i])) for i in idx[:limit]]
                got = sorted(got)[:limit]
            for d, name, flat, val in got:
                at = coords(flat, m.shape(name))
                out.append(hit("number", f"{name} {at}", f"matches value:{arg} at {at} of {shape_text(m.shape(name))}",
                               1.0 if tol == 0 else 1 - d / tol, tensor=name, index=flat, axis="flat", at=at, detail=f"weight = {val:.8g}"))
            notes.append(f"{total} weight{'s' if total != 1 else ''} within ±{tol:g} of {arg}")
            continue
        rows = []
        for name, s in st.items():
            if kind == "nan":
                bad = s["nan"] + s["inf"]
                if bad:
                    rows.append((bad, name, f"{s['nan']} NaN and {s['inf']} infinite values"))
            elif kind == "outliers":
                if s["outliers"]:
                    rows.append((s["z"], name, f"{s['outliers']} values beyond 6σ; the largest is {s['z']:.1f}σ out"))
            else:
                key = {"max": "absmax", "min": "min", "std": "std", "mean": "mean", "zeros": "zeros"}[kind]
                v = s[key] * (100 if kind == "zeros" else 1)
                ok = v > 0 if not op else v > arg if op == ">" else v < arg
                if ok:
                    label = {"max": "largest absolute value", "min": "smallest value", "std": "spread (σ)", "mean": "mean", "zeros": "exact zeros"}[kind]
                    rows.append((v, name, f"{label} " + (f"{v:.3f}% ({round(s['zeros'] * s['n'])} of {s['n']})" if kind == "zeros" else f"{v:.5g}")))
        rows.sort(key=lambda r: r[0], reverse=op != "<")
        for v, name, text in rows[:limit]:
            extra = {}
            if kind in ("max", "outliers"):
                extra = {"index": st[name]["at"], "axis": "flat", "at": coords(st[name]["at"], m.shape(name))}
                text += f", at {extra['at']}"
            out.append(hit("number", name, shape_text(m.shape(name)) + " · " + m.dtype(name), v, tensor=name, detail=text, **extra))
        notes.append(f"{len(rows)} tensor{'s' if len(rows) != 1 else ''} match {kind}{op}" + (f"{arg:g}" + ("%" if kind == "zeros" else "") if op else ""))
    if not out:
        notes.append(f"Looked at every value of {len(st)} tensors.")
    return section("numbers", "Numbers", out[: limit * 2], "; ".join(notes), weak)


# ---- Words ----------------------------------------------------------------------------------------------------------

class Vocab:
    def __init__(self, m):
        self.m, self.tok = m, None
        if isinstance(m, GGUFStore):
            n = len(m._vocab.data)
            self.words = [m.word(i) for i in range(n)]
            return
        tj = m.path / "tokenizer.json"
        if tj.exists():
            from tokenizers import Tokenizer
            self.tok = Tokenizer.from_file(str(tj))
            n = self.tok.get_vocab_size(with_added_tokens=True)
            self.words = self.tok.decode_batch([[i] for i in range(n)], skip_special_tokens=False)
        else:
            try:
                from transformers import AutoTokenizer
                t = AutoTokenizer.from_pretrained(str(m.path))
            except Exception as exc:
                fail(f"This model's vocabulary could not be read ({type(exc).__name__}).")
            self.words = [t.decode([i]) for i in range(len(t))]
            self.hf = t

    def ids(self, words):
        """(token ids standing for these words, the words that are whole tokens). Falls back to word pieces."""
        if not hasattr(self, "table"):
            self.table = {}
            for i, w in enumerate(self.words):
                self.table.setdefault(w, []).append(i)
        ids, whole = [], []
        for w in words:
            got = [i for v in dict.fromkeys([w, " " + w, w.lower(), " " + w.lower(), w.capitalize(), " " + w.capitalize()]) for i in self.table.get(v, [])]
            if got:
                whole.append(w)
            elif self.tok is not None:
                got = self.tok.encode(" " + w, add_special_tokens=False).ids
            elif hasattr(self, "hf"):
                got = self.hf.encode(" " + w, add_special_tokens=False)
            ids += got
        return list(dict.fromkeys(i for i in ids if 0 <= i < len(self.words))), whole


def embedding_name(m):
    for n in m.names:
        if n == "token_embd.weight" or n.endswith(("embed_tokens.weight", "wte.weight", "word_embeddings.weight")):
            return n
    fail("This model's embedding matrix could not be found.")


def unembed_name(m):
    for n in ("lm_head.weight", "output.weight", "language_model.lm_head.weight"):
        if n in m.names:
            return n
    return embedding_name(m)


def matrix_chunks(m, name):
    for lo in range(0, m.shape(name)[0], CHUNK):
        yield lo, m.rows(name, lo, lo + CHUNK)


def mean_row(m, name):
    have = m.__dict__.setdefault("_means", {})   # a whole pass over the matrix, and one search asks several times
    if name not in have:
        total, n = 0, 0
        for _, w in matrix_chunks(m, name):
            total, n = total + w.sum(axis=0, dtype=np.float64), n + len(w)
        have[name] = (total / n).astype(np.float32)
    return have[name]


def unit(x, axis=0):
    return x / np.maximum(np.linalg.norm(x, axis=axis, keepdims=True), 1e-12)


def closest(m, name, directions, words, k, skip=()):
    """For each column of `directions`, the k tokens whose (mean-centred) rows point the same way, with cosine."""
    mean = mean_row(m, name)
    best = [[] for _ in range(directions.shape[1])]
    d = unit(directions)
    for lo, w in matrix_chunks(m, name):
        s = unit(w - mean, 1) @ d
        for j in range(d.shape[1]):
            top = np.argsort(-s[:, j])[: k * 3]
            best[j] += [(float(s[i, j]), lo + int(i)) for i in top]
    out = []
    for j, b in enumerate(best):
        seen, got = set(), []
        for s, i in sorted(b, reverse=True):
            w = words[i] if i < len(words) else ""
            if w.strip() and i not in skip and w.strip().lower() not in seen:
                seen.add(w.strip().lower()); got.append((w, s))
            if len(got) == k:
                break
        out.append(got)
    return out


def quoted(pairs):
    return " ".join(f"“{w.strip()}”" for w, _ in pairs) or "—"


def find_tokens(m, q, vocab, limit):
    if q["regex"]:
        try:
            rx = re.compile(q["regex"])
        except re.error as exc:
            fail(f"That regular expression could not be read: {exc}")
        found = [(1.0, len(w), i) for i, w in enumerate(vocab.words) if rx.search(w)]
    else:
        want = " ".join(q["words"]).lower()
        found = []
        for i, w in enumerate(vocab.words):
            s = w.strip().lower()
            if want and want in w.lower():
                found.append((1.0 if s == want else 0.7 if s.startswith(want) else 0.4, len(s), i))
    found.sort(key=lambda f: (-f[0], f[1], f[2]))
    top = found[:limit]
    hits = []
    if top:
        emb = embedding_name(m)
        rows = np.stack([m.rows(emb, i, i + 1)[0] for _, _, i in top]) - mean_row(m, emb)
        near = closest(m, emb, rows.T, vocab.words, 6, skip={i for _, _, i in top})
        for (s, _, i), n in zip(top, near):
            hits.append(hit("token", repr(vocab.words[i])[1:-1], f"token {i} · nearest in embedding space: {quoted(n)}", s,
                            tensor=emb, index=i, axis="row"))
    return section("tokens", "Tokens in the vocabulary", hits, f"{len(found)} of {len(vocab.words)} tokens match", total=len(found))


def mlp_layers(m, q):
    """[(layer, down matrix, gate matrix or None)] for plain (non mixture-of-experts) MLPs."""
    out, names = [], set(m.names)
    for n in m.names:
        g = re.search(r"(mlp\.down_proj|feed_forward\.down_proj|ffn_down)\.weight$", n)
        if not g or len(m.shape(n)) != 2 or (q["layer"] is not None and layer_of(n) != q["layer"]):
            continue
        gates = [n[: g.start()] + g[1].replace("down", x) + ".weight" for x in ("gate_proj", "up_proj", "gate", "up")]
        out.append((layer_of(n), n, next((x for x in gates if x in names), None)))
    return sorted(out)


def lookalikes(words, ids, rng, count):
    """Random stand-ins for the query's tokens: the same kind of token (word start, capital) and a nearby id, which in
    these vocabularies means about as common. Without that, neurons for ordinary words would match every query."""
    shape = lambda w: (w[:1] == " ", w.strip()[:1].isupper())
    pools = {}
    for i, w in enumerate(words):
        t = w.strip()
        if t.isalpha() and t.isascii():
            pools.setdefault(shape(w), []).append(i)
    pools = {k: np.array(v) for k, v in pools.items()}
    every = np.arange(len(words))

    def draw(i):
        pool = pools.get(shape(words[i]), every)
        at = int(np.searchsorted(pool, i))
        near = pool[max(0, at - 1000): at + 1000]
        near = near[~np.isin(near, ids)]
        return int(rng.choice(near if len(near) else every))

    return [[draw(i) for i in ids] for _ in range(count)]


def find_concept(m, q, vocab, limit):
    words = [w for w in re.findall(r"[^\W_]+(?:['-][^\W_]+)*", " ".join(q["words"])) if w.lower() not in STOP]
    title = "Neurons whose weights point toward these words"
    ids, whole = vocab.ids(words)
    if not ids:
        return section("concept", title, [], "No searchable words in the query.", True)
    layers = mlp_layers(m, q)
    if not layers:
        return section("concept", title, [], "This model's MLP layers are a kind search cannot read (mixture of experts or an unfamiliar layout).", True)
    U = unembed_name(m)
    rng = np.random.default_rng(7)
    n_vocab = min(m.shape(U)[0], len(vocab.words))
    controls = lookalikes(vocab.words[:n_vocab], ids, rng, 16)
    mean = mean_row(m, U)
    pick = lambda group: np.mean([m.rows(U, int(i), int(i) + 1)[0] for i in group], axis=0) - mean
    D = unit(np.stack([pick(ids)] + [pick(c) for c in controls], axis=1))
    best, noise = [], np.zeros(len(controls))
    for k, (layer, down, gate) in enumerate(layers):
        W = m.rows(down)                       # (hidden, neurons)
        cos = D.T @ unit(W)
        cos -= cos[1:].mean(axis=0)            # some neurons line up with any words at all; only the excess counts
        noise = np.maximum(noise, cos[1:].max(axis=1))
        best += [(float(cos[0, i]), layer, int(i), down, gate, W[:, i].copy()) for i in np.argsort(-cos[0])[:limit]]
        best = sorted(best, key=lambda b: -b[0])[:limit]
        emit("progress", fraction=(k + 1) / len(layers), note=f"Reading block {k + 1} of {len(layers)}")
    floor = float(noise.mean())
    toward = closest(m, U, np.stack([b[5] for b in best], axis=1), vocab.words, 6)
    E = embedding_name(m)
    gates = [m.rows(b[4], b[2], b[2] + 1)[0] for b in best if b[4]]
    off = iter(closest(m, E, np.stack(gates, axis=1), vocab.words, 5)) if gates else iter([])
    hits = []
    for (s, layer, i, down, gate, _), t in zip(best, toward):
        snippet = f"pushes toward: {quoted(t)}"
        if gate:
            snippet += f" · set off by: {quoted(next(off))}"
        weak = s < 1.15 * floor or not whole
        hits.append(hit("neuron", f"Block {layer}, neuron {i}", snippet, s, tensor=down, layer=layer, index=i, axis="column", weak=weak))
    weak = not hits or hits[0]["weak"]
    note = f"Score is how much better a neuron's output lines up with the words {', '.join(words[:8])} than with random words; chance reaches about {floor:.3f}."
    if not whole:
        note += " None of these words is in the vocabulary as a whole word, so treat every match as noise."
    elif weak:
        note += " Nothing here stands out from random words."
    note += " A match is a statistical association, not a stored fact."
    return section("concept", title, hits, note, weak)


def find_activations(m, q, vocab, limit):
    title = "Neurons that fire on this text"
    if isinstance(m, GGUFStore):
        return section("activations", title, [], "Running the model needs its MLX or Safetensors version; a GGUF can only be read here.", True)
    try:
        import mlx.core as mx
        import mlx.nn as nn
        from mlx_lm import load
    except ImportError:
        return section("activations", title, [], "Running the model needs MLX, which is not installed here.", True)
    emit("progress", fraction=0.05, note="Loading the model")
    try:
        model, tok = load(str(m.path), lazy=True)
    except Exception as exc:
        return section("activations", title, [], f"MLX could not run this model: {exc}"[:240], True)
    blocks = layers_of(model)
    want = [i for i, b in enumerate(blocks) if hasattr(getattr(b, "mlp", None), "down_proj") and (q["layer"] in (None, i))]
    if not want:
        return section("activations", title, [], "This model's neurons could not be tapped (mixture of experts or an unfamiliar layout).", True)
    sinks = {}

    class Tap(nn.Module):
        def __init__(self, inner, i):
            super().__init__()
            self.inner, self.i = inner, i

        def __call__(self, x):
            sinks[self.i] = x[0].astype(mx.float32)
            return self.inner(x)

    for i in want:
        blocks[i].mlp.down_proj = Tap(blocks[i].mlp.down_proj, i)

    def run(text):
        ids = tok.encode(text)[:512]
        sinks.clear()
        mx.eval(model(mx.array([ids])))
        got = {i: np.abs(np.array(v))[1:] if len(ids) > 1 else np.abs(np.array(v)) for i, v in sinks.items()}
        return ids[1:] if len(ids) > 1 else ids, got

    emit("progress", fraction=0.4, note="Running neutral text")
    _, base = run(NEUTRAL)
    _, held = run(HELD_OUT)
    emit("progress", fraction=0.7, note="Running your text")
    ids, got = run(q["text"])
    best, noise = [], []
    for i in want:
        top = base[i].max(axis=0)
        scale = top + max(float(np.percentile(top, 90)), 1e-6)
        score = (got[i].max(axis=0) - top) / scale
        noise += sorted(((held[i].max(axis=0) - top) / scale).tolist(), reverse=True)[:limit]
        for n in np.argsort(-score)[:limit]:
            at = int(got[i][:, n].argmax())
            best.append((float(score[n]), i, int(n), float(got[i][at, n]), float(top[n]), at))
    best = sorted(best, key=lambda b: -b[0])[:limit]
    names = {layer: d for layer, d, _ in mlp_layers(m, q)}
    hits = []
    floor = float(np.median(sorted(noise, reverse=True)[:limit]))    # what the top neurons reach on other neutral text
    words = [w for w in re.findall(r"[^\W_]+", q["text"]) if w.lower() not in STOP]
    real = bool(vocab.ids(words)[1]) if words else True
    for s, layer, n, now, usual, at in best:
        hits.append(hit("activation", f"Block {layer}, neuron {n}", f"fires most at “{tok.decode([ids[at]]).strip()}”", s,
                        tensor=names.get(layer), layer=layer, index=n, axis="column", weak=s <= floor or not real,
                        detail=f"activation {now:.3g}, at most {usual:.3g} on neutral text"))
    weak = not hits or hits[0]["weak"]
    note = f"Score is how far above its neutral-text maximum a neuron fired, in multiples of that maximum; the top neurons on other neutral text reach about {floor:.2f}."
    if not real:
        note += " None of these words is in the vocabulary as a whole word, so treat every match as noise."
    elif weak:
        note += " Nothing here stands out from ordinary text."
    return section("activations", title, hits, note, weak)


# ---- Putting it together --------------------------------------------------------------------------------------------

def structural(q):
    """Is this a query about tensors rather than about meaning?"""
    words = [w.lower() for w in q["words"]]
    return all(w in SYNONYMS or "." in w or "_" in w or w in ("layer", "layers", "block", "tensor", "tensors", "feed", "forward", "feed-forward", "head", "weight", "weights", "the") for w in words)


def cmd_search(a, m):
    q = parse(a.query)
    if not a.query.strip():
        fail("Type something to search for.")
    ops = q["layer"] is not None or q["name"] or q["shape"] is not None or q["bits"] is not None
    kind = a.kind
    if kind == "auto":
        if q["numeric"]:
            kinds = ["numbers"]
        elif q["regex"]:
            kinds = ["tokens"]
        elif structural(q):
            kinds = ["tensors"]
        else:
            n = len(q["words"])
            kinds = ["tensors"] + (["tokens"] if n <= 2 else []) + ["concept"] + (["activations"] if n >= 3 and not isinstance(m, GGUFStore) else [])
    else:
        kinds = [kind]
    if "numbers" in kinds and not q["numeric"]:
        fail("A numbers search looks like max>5, std<0.01, zeros>50%, nan, outliers or value:0.25.")
    if ops and not q["words"] and kinds == ["concept"]:
        fail("Add some words for a concept search.")
    sections, notes, vocab = [], [], None
    for k in kinds:
        if k in ("tokens", "concept", "activations") and vocab is None:
            emit("progress", fraction=0, note="Reading the vocabulary")
            vocab = Vocab(m)
        s = (find_tensors(m, q, a.limit) if k == "tensors" else find_numbers(m, q, a.limit) if k == "numbers" else
             find_tokens(m, q, vocab, a.limit) if k == "tokens" else find_concept(m, q, vocab, a.limit) if k == "concept" else
             find_activations(m, q, vocab, a.limit))
        if a.kind != "auto" or s["hits"] or k == "numbers" or (k in ("concept", "activations") and s["note"]):
            sections.append(s)
    # Strong sections first; within that the order above.
    sections.sort(key=lambda s: s["weak"])
    n = 0
    for s in sections:
        for h in s["hits"]:
            n += 1
            h["id"] = f"H{n}"
    if n == 0:
        notes.append("Nothing matched.")
    elif all(s["weak"] for s in sections):
        notes.append("No strong result: what is listed is no better than chance.")
    emit("result", query=a.query, kind=a.kind, sections=sections, notes=notes)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("cmd", choices=["search"])
    p.add_argument("--model", required=True)
    p.add_argument("--query", required=True)
    p.add_argument("--kind", default="auto", choices=KINDS)
    p.add_argument("--limit", type=int, default=10)
    a = p.parse_args()
    a.limit = max(1, min(50, a.limit))
    try:
        cmd_search(a, GGUFStore(a.model) if is_gguf(a.model) else Folder(a.model))
    except SystemExit:
        raise
    except Exception as exc:
        fail(f"{type(exc).__name__}: {exc}")


if __name__ == "__main__":
    main()
