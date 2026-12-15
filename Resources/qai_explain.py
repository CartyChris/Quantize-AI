#!/usr/bin/env python3
"""Quantize AI — read-only measurements of a model's weights, for an AI that is answering questions about them.

  neuron    which tokens one MLP neuron pushes the model toward and away from (its output weights read through the
            unembedding, "logit lens"), and the tokens its input weights line up with
  token     which MLP neurons push hardest toward saying a word
  window    the actual numbers in a small window of one matrix
  activity  the text that excites a neuron or attention head the most                    (MLX / Safetensors only)
  ablate    what changes in the next-token prediction when a part is switched off, next to switching off random parts
            of the same kind in the same block                                           (MLX / Safetensors only)
  trace     how much each block matters for one prompt                                   (MLX / Safetensors only)

Nothing here writes to the model. GGUF files are read with gguf-py, everything else with mlx-lm (lazily, so only the
tensors a question touches are loaded). Lines on stdout that start with "QAI " carry one JSON object each.
"""
import argparse
import sys
from pathlib import Path

import numpy as np

from qai_wsp import chat_ids, emit, fail, head_layout, layers_of, output_rows, parse_range, resolve, weight_of

CHUNK = 8192  # unembedding rows handled at a time, so a 150k-word vocabulary never sits in memory as floats


# ---- Weights, from either format ------------------------------------------------------------------------------------

class GGUF:
    forward = False
    mixed_streams = False

    def __init__(self, path):
        sys.path.insert(0, str(Path(__file__).parent / "llama" / "gguf-py"))
        import gguf
        self.q = gguf.quants
        r = gguf.GGUFReader(path)
        self.t = {t.name: t for t in r.tensors}
        f = r.fields.get("tokenizer.ggml.tokens")
        if f is None:
            fail("This GGUF has no vocabulary, so its weights cannot be read as words.")
        self._vocab = f
        self.byte = byte_decoder()
        self.unembed_name = "output.weight" if "output.weight" in self.t else "token_embd.weight"
        self.mixed_streams = any("hc_" in n for n in self.t)
        self.layers = 1 + max((int(n.split(".")[1]) for n in self.t if n.startswith("blk.")), default=-1)

    def rows(self, name, lo=0, hi=None, expert=None):
        t = self.t.get(name) or fail(f"There is no tensor named {name}.")
        d = t.data if expert is None or t.data.ndim < 3 else t.data[expert]
        return self.q.dequantize(d[lo:hi], t.tensor_type).astype(np.float32)

    def shape(self, name):
        t = self.t.get(name) or fail(f"There is no tensor named {name}.")
        return [int(x) for x in reversed(t.shape)]

    def mlp(self, layer, part, expert):
        base = {"down": "ffn_down", "in": "ffn_gate"}[part]
        for n in (f"blk.{layer}.{base}.weight", f"blk.{layer}.{base}_exps.weight"):
            if n in self.t:
                if n.endswith("_exps.weight") and expert is None:
                    fail("This block is a mixture of experts: say which expert (0, 1, 2, …) the neuron belongs to.")
                return self.rows(n, expert=expert)
        return None

    def unembed(self):
        n = self.shape(self.unembed_name)[0]
        for lo in range(0, n, CHUNK):
            yield lo, self.rows(self.unembed_name, lo, min(n, lo + CHUNK))

    def word(self, i):
        raw = bytes(self._vocab.parts[self._vocab.data[i]]).decode("utf-8", "replace")
        try:
            return bytes(self.byte[c] for c in raw).decode("utf-8", "replace")
        except KeyError:
            return raw.replace("▁", " ")

    def ids(self, word):
        want = {word, " " + word}
        return [i for i in range(len(self._vocab.data)) if self.word(i) in want]


class MLX:
    forward = True
    mixed_streams = False

    def __init__(self, path):
        from mlx_lm import load
        self.model, self.tok = load(path, lazy=True)
        self.blocks = layers_of(self.model)
        self.layers = len(self.blocks)

    @staticmethod
    def np(x):
        import mlx.core as mx
        return np.array(x.astype(mx.float32))

    def rows(self, name, lo=0, hi=None, expert=None):
        w = weight_of(resolve(self.model, name.removesuffix(".weight")))
        return self.np((w if expert is None or w.ndim < 3 else w[expert])[lo:hi])

    def shape(self, name):
        return list(weight_of(resolve(self.model, name.removesuffix(".weight"))).shape)

    def mlp(self, layer, part, expert):
        mlp = self.blocks[layer].mlp
        name = {"down": "down_proj", "in": "gate_proj"}[part]
        for holder in (mlp, getattr(mlp, "switch_mlp", None)):
            if holder is not None and hasattr(holder, name):
                w = weight_of(getattr(holder, name))
                if w.ndim == 3:
                    if expert is None:
                        fail("This block is a mixture of experts: say which expert (0, 1, 2, …) the neuron belongs to.")
                    w = w[expert]
                return self.np(w)
        return None

    def unembed(self):
        parent, name = output_rows(self.model)
        w = weight_of(getattr(parent, name))
        for lo in range(0, w.shape[0], CHUNK):
            yield lo, self.np(w[lo:lo + CHUNK])

    def word(self, i):
        return self.tok.decode([int(i)])

    def ids(self, word):
        out = []
        for v in (word, " " + word):
            t = self.tok.encode(v, add_special_tokens=False)
            if len(t) == 1:
                out.append(int(t[0]))
        return sorted(set(out))


def byte_decoder():
    """GPT-2 style vocabularies store bytes as printable characters; this is the way back."""
    bs = list(range(33, 127)) + list(range(161, 173)) + list(range(174, 256))
    cs, n = bs[:], 0
    for b in range(256):
        if b not in bs:
            bs.append(b); cs.append(256 + n); n += 1
    return {chr(c): b for b, c in zip(bs, cs)}


def open_model(path):
    return GGUF(path) if path.lower().endswith(".gguf") else MLX(path)


def check(m, layer):
    if not 0 <= layer < m.layers:
        fail(f"This model has blocks 0 to {m.layers - 1}; there is no block {layer}.")


def down_of(m, layer, expert):
    w = m.mlp(layer, "down", expert)
    return w if w is not None else fail(f"Block {layer} has no MLP output matrix this tool understands.")


def project(m, direction, k=12):
    """The tokens a direction in the residual stream raises and lowers most, as z-scores over the vocabulary, and the
    largest z a random direction reaches in this same vocabulary (anything near that is noise)."""
    noise = np.random.default_rng(7).standard_normal((len(direction), 8)).astype(np.float32)
    both = np.concatenate([direction[:, None], noise], axis=1)
    s = np.concatenate([rows @ both for _, rows in m.unembed()])
    s = (s - s.mean(axis=0)) / np.maximum(s.std(axis=0), 1e-12)
    z = s[:, 0]
    o = np.argsort(z)
    show = lambda ids: [{"token": m.word(int(i)), "z": round(float(z[i]), 2)} for i in ids]
    return show(o[::-1][:k]), show(o[:k]), round(float(np.abs(s[:, 1:]).max(axis=0).mean()), 2)


# ---- Reading the weights --------------------------------------------------------------------------------------------

def cmd_neuron(a, m):
    check(m, a.layer)
    down = down_of(m, a.layer, a.expert)
    if not 0 <= a.index < down.shape[1]:
        fail(f"Block {a.layer} has neurons 0 to {down.shape[1] - 1}.")
    out = down[:, a.index]
    norms = np.linalg.norm(down, axis=0)
    up, dn, noise = project(m, out)
    r = dict(layer=a.layer, neuron=a.index, output_norm=round(float(norms[a.index]), 4),
             output_size_percentile_within_block=round(float((norms < norms[a.index]).mean() * 100), 1), pushes_toward=up, pushes_away=dn,
             random_direction_top_z=noise,
             reading="the word list stands out from noise" if max(abs(up[0]["z"]), abs(dn[0]["z"])) > 1.25 * noise else "the word list is no stronger than a random direction gives, so it does not name this neuron's job")
    gate = m.mlp(a.layer, "in", a.expert)
    if gate is not None and gate.shape[1] == out.shape[0]:
        r["input_lines_up_with"] = project(m, gate[a.index])[0][:8]
    if m.mixed_streams:
        r["caution"] = "this architecture carries several residual streams side by side, so reading weights as words is approximate here"
    emit("result", **r)


def cmd_token(a, m):
    ids = m.ids(a.word)
    if not ids:
        fail(f"“{a.word}” is not a single token in this model's vocabulary. Try a shorter or more common word.")
    rows = {}
    mean, n = 0, 0
    for lo, w in m.unembed():
        mean, n = mean + w.sum(axis=0), n + len(w)
        rows.update({i: w[i - lo].copy() for i in ids if lo <= i < lo + len(w)})
    target = np.mean(list(rows.values()), axis=0) - mean / n
    moe = [i for i in range(m.layers) if is_moe(m, i)]
    if len(moe) == m.layers and a.layer is None:
        fail(f"Every block of this model is a mixture of {experts_of(m, moe[0])} experts, too many to search at once. Name one block (0 to {m.layers - 1}).")
    found, skipped = [], 0
    for layer in range(m.layers) if a.layer is None else [a.layer]:
        check(m, layer)
        if layer in moe and a.layer is None:
            skipped += 1
            continue
        for e in (range(experts_of(m, layer)) if a.expert is None else [a.expert]) if layer in moe else [None]:
            s = target @ down_of(m, layer, e)
            found += [(abs(float(s[i])), layer, e, int(i), float(s[i])) for i in np.argsort(-np.abs(s))[:6]]
        emit("progress", fraction=(layer + 1) / m.layers, note=f"Searching block {layer + 1} of {m.layers}")
    found.sort(key=lambda f: -f[0])
    emit("result", word=a.word, tokens=[m.word(i) for i in ids], blocks_skipped_as_mixture_of_experts=skipped,
         neurons=[{"layer": l, **({} if e is None else {"expert": e}), "neuron": i, "push": round(s, 4)} for _, l, e, i, s in found[:14]],
         note="push is per unit of activation; positive raises the word, negative lowers it. It says nothing about how often the neuron is active")


def is_moe(m, layer):
    if isinstance(m, GGUF):
        return f"blk.{layer}.ffn_down_exps.weight" in m.t
    return hasattr(getattr(m.blocks[layer], "mlp", None), "switch_mlp")


def experts_of(m, layer):
    if isinstance(m, GGUF):
        return m.shape(f"blk.{layer}.ffn_down_exps.weight")[0]
    return weight_of(m.blocks[layer].mlp.switch_mlp.down_proj).shape[0]


def cmd_window(a, m):
    shape = m.shape(a.tensor)
    if len(shape) == 3 and a.expert is None:
        fail(f"{a.tensor} holds {shape[0]} experts: say which expert.")
    r0, r1 = parse_range(a.rows, shape[-2] if len(shape) > 1 else shape[0])
    w = m.rows(a.tensor, r0, r1, a.expert)
    if w.ndim == 1:
        return emit("result", tensor=a.tensor, shape=shape, rows=[r0, r1], values=[round(float(v), 5) for v in w[: r1 - r0]])
    c0, c1 = parse_range(a.cols, shape[-1])
    emit("result", tensor=a.tensor, shape=shape, rows=[r0, r1], cols=[c0, c1], values=[[round(float(v), 4) for v in row] for row in w[:, c0:c1]])


# ---- Running the model ----------------------------------------------------------------------------------------------

def parts(m):
    import mlx.core as mx
    import mlx.nn as nn

    class Scaled(nn.Module):
        """Feeds the wrapped projection with some of its inputs switched off; can also record them."""
        def __init__(self, inner, lo=0, hi=0, sink=None):
            super().__init__()
            self.inner, self.lo, self.hi, self.sink = inner, lo, hi, sink

        def __call__(self, x):
            if self.sink is not None:
                self.sink.append(x[0, :, self.lo:self.hi].astype(mx.float32))
                return self.inner(x)
            keep = mx.ones((x.shape[-1],), dtype=x.dtype)
            keep[self.lo:self.hi] = 0
            return self.inner(x * keep)

    class Off(nn.Module):
        def __call__(self, x, *args, **kw):
            return mx.zeros_like(x)

    return mx, Scaled, Off


def site(m, kind, layer, index):
    """Where a neuron or head lives: (module that owns the projection, projection name, first input, last input)."""
    block = m.blocks[layer]
    if kind == "neuron":
        if not hasattr(block.mlp, "down_proj"):
            fail(f"Block {layer} is a mixture of experts; single neurons can be read with `neuron`, but only whole parts can be switched off.")
        width = m.shape_of(block.mlp.down_proj)[1]
        if not 0 <= index < width:
            fail(f"Block {layer} has neurons 0 to {width - 1}.")
        return block.mlp, "down_proj", index, index + 1
    n, size = head_layout(m.model)
    if not n or not hasattr(block.self_attn, "o_proj"):
        fail("This model's attention heads could not be found.")
    if not 0 <= index < n:
        fail(f"This model has heads 0 to {n - 1}.")
    return block.self_attn, "o_proj", index * size, (index + 1) * size


MLX.shape_of = staticmethod(lambda module: weight_of(module).shape)


class Without:
    """Switches one part off for the duration of a `with` block."""
    def __init__(self, m, kind, layer, index=0):
        _, Scaled, Off = parts(m)
        b = m.blocks[layer]
        if kind in ("neuron", "head"):
            owner, name, lo, hi = site(m, kind, layer, index)
            self.swaps = [(owner, name, Scaled(getattr(owner, name), lo, hi))]
        else:
            names = {"mlp": ["mlp"], "attention": ["self_attn"], "block": ["mlp", "self_attn"]}.get(kind) or fail(f"Unknown part “{kind}”: use neuron, head, mlp, attention or block.")
            self.swaps = [(b, n, Off()) for n in names]

    def __enter__(self):
        self.saved = [(o, n, getattr(o, n)) for o, n, _ in self.swaps]
        for o, n, new in self.swaps:
            setattr(o, n, new)

    def __exit__(self, *_):
        for o, n, old in self.saved:
            setattr(o, n, old)


def next_probs(m, ids):
    import mlx.core as mx
    return m.np(mx.softmax(m.model(mx.array([ids]))[0, -1].astype(mx.float32)))


def need_forward(m):
    if not m.forward:
        fail("Running parts of the model on and off needs its MLX or Safetensors version. For this GGUF, only the stored weights can be read.")


def kl(p, q):
    return float(np.sum(p * (np.log(p + 1e-12) - np.log(q + 1e-12))))


def levels(m, kind, layer, index, prompts):
    """How active a neuron or head is where the prediction is made, as a percentile among its neighbours in the block."""
    import mlx.core as mx
    _, Scaled, _ = parts(m)
    owner, name, lo, hi = site(m, kind, layer, index)
    inner, sink, out = getattr(owner, name), [], []
    setattr(owner, name, Scaled(inner, 0, None, sink))
    for ids in prompts:
        sink.clear()
        mx.eval(m.model(mx.array([ids])))
        last = m.np(sink[0])[-1]
        size = np.abs(last) if kind == "neuron" else np.linalg.norm(last.reshape(-1, hi - lo), axis=1)
        out.append((round(float(last[lo]) if kind == "neuron" else float(size[index]), 3), round(float((size < size[index]).mean() * 100), 1)))
    setattr(owner, name, inner)
    return out


def cmd_ablate(a, m):
    need_forward(m); check(m, a.layer)
    prompts = [chat_ids(m.tok, p) for p in a.prompt[:6]] or fail("Give at least one prompt to test on.")
    watch = m.ids(a.word) if a.word else []
    if a.word and not watch:
        fail(f"“{a.word}” is not a single token in this model's vocabulary.")
    base = [next_probs(m, p) for p in prompts]

    def off(index):
        with Without(m, a.kind, a.layer, index):
            return [next_probs(m, p) for p in prompts]

    got = off(a.index)
    controls = []
    if a.kind in ("neuron", "head"):
        owner, name, _, _ = site(m, a.kind, a.layer, a.index)
        count = m.shape_of(getattr(owner, name))[1] if a.kind == "neuron" else head_layout(m.model)[0]
        others = [i for i in np.random.default_rng(7).permutation(count) if i != a.index][:5]
        for i in others:
            controls.append(np.mean([kl(b, q) for b, q in zip(base, off(int(i)))]))
    active = levels(m, a.kind, a.layer, a.index, prompts) if controls else [None] * len(prompts)
    rows = []
    for text, b, q, act in zip(a.prompt, base, got, active):
        t, u = int(b.argmax()), int(q.argmax())
        row = {"prompt": text[:80], "next_token_normally": m.word(t), "its_p_normally": round(float(b[t]), 4), "its_p_when_switched_off": round(float(q[t]), 4), "next_token_when_switched_off": m.word(u), "kl": round(kl(b, q), 5)}
        if act:
            row["activation_here"], row["activation_percentile_in_block"] = act
        if watch:
            p0, p1 = float(b[watch].sum()), float(q[watch].sum())
            row["watched_word"] = {"p_normally": round(p0, 6), "p_when_switched_off": round(p1, 6),
                                   "so_this_part": "HOLDS THE WORD BACK here" if p1 > 1.2 * p0 and p1 - p0 > 1e-3 else "HELPS THE WORD here" if p0 > 1.2 * p1 and p0 - p1 > 1e-3 else "makes little difference to the word here"}
        rows.append(row)
    effect = float(np.mean([r["kl"] for r in rows]))
    r = dict(part=f"{a.kind} {a.index} of block {a.layer}" if a.kind in ("neuron", "head") else f"{a.kind} of block {a.layer}", mean_kl=round(effect, 5), prompts=rows)
    if controls:
        r.update(random_same_kind_mean_kl=round(float(np.mean(controls)), 5), random_same_kind_max_kl=round(float(max(controls)), 5),
                 verdict=verdict(effect, max(controls), [x[1] for x in active], a.kind))
    emit("result", **r)


def verdict(effect, control, percentiles, kind):
    if effect > 2 * control and effect > 1e-3:
        return "stands out from 5 random parts"
    if kind == "neuron" and max(percentiles) < 99:
        return "INCONCLUSIVE: the neuron was not among the most active on any of these prompts, so switching it off could not show much. Retry with prompts that excite it, e.g. ones that contain the words from `neuron` and ask for them"
    return "no larger than switching off random parts of the same kind, although it was active" if kind == "neuron" else "no larger than switching off random parts of the same kind, on these prompts"


def cmd_trace(a, m):
    need_forward(m)
    ids = chat_ids(m.tok, a.prompt[0] if a.prompt else fail("Give a prompt."))
    base = next_probs(m, ids)
    t = int(base.argmax())
    rows = []
    for i in range(m.layers):
        row = {"block": i}
        for kind in ("attention", "mlp"):
            with Without(m, kind, i):
                q = next_probs(m, ids)
            row[kind] = [round(kl(base, q), 3), round(float(q[t]), 3)]
        rows.append(row)
        emit("progress", fraction=(i + 1) / m.layers, note=f"Switching off block {i + 1} of {m.layers}")
    emit("result", prompt=a.prompt[0][:200], next_token=m.word(t), p=round(float(base[t]), 4), blocks=rows,
         note="for each part: [KL divergence when it is switched off, probability left on the original next token]")


def cmd_activity(a, m):
    need_forward(m); check(m, a.layer)
    import mlx.core as mx
    _, Scaled, _ = parts(m)
    owner, name, lo, hi = site(m, a.kind, a.layer, a.index)
    text = Path(a.calib).read_text()
    ids = m.tok.encode(text)[: a.tokens]
    chunks = [ids[i:i + 256] for i in range(0, len(ids), 256)] + [chat_ids(m.tok, p) for p in a.prompt]
    sink, hits, values = [], [], []
    inner = getattr(owner, name)
    setattr(owner, name, Scaled(inner, lo, hi, sink))
    for n, c in enumerate(chunks):
        sink.clear()
        mx.eval(m.model(mx.array([c])))
        v = m.np(sink[0])
        v = v[:, 0] if a.kind == "neuron" else np.linalg.norm(v, axis=1)
        v[0] = 0  # the first position is an outlier in most models, whatever the text
        values.append(v)
        for p in np.argsort(-np.abs(v))[:3]:
            p = int(p)
            before, after = m.tok.decode(c[max(0, p - 8):p]), m.tok.decode(c[p + 1:p + 4])
            hits.append((abs(float(v[p])), round(float(v[p]), 3), f"{before}[[{m.word(c[p])}]]{after}".replace("\n", "⏎")))
        emit("progress", fraction=(n + 1) / len(chunks), note="Running sample text")
    setattr(owner, name, inner)
    allv = np.concatenate(values)
    hits.sort(reverse=True)
    emit("result", part=f"{a.kind} {a.index} of block {a.layer}", tokens_seen=len(allv), mean=round(float(allv.mean()), 4), std=round(float(allv.std()), 4),
         strongest=[{"value": v, "text": t} for _, v, t in hits[:10]], note="the token in [[ ]] is where it was strongest; sample text is small, so absence proves nothing")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("cmd", choices=["neuron", "token", "window", "activity", "ablate", "trace"])
    p.add_argument("--model", required=True)
    p.add_argument("--layer", type=int)
    p.add_argument("--index", type=int, default=0)
    p.add_argument("--expert", type=int)
    p.add_argument("--kind", default="neuron")
    p.add_argument("--word", default="")
    p.add_argument("--tensor", default="")
    p.add_argument("--rows"); p.add_argument("--cols")
    p.add_argument("--prompt", action="append", default=[])
    p.add_argument("--calib")
    p.add_argument("--tokens", type=int, default=6000)
    a = p.parse_args()
    a.word = a.word.strip()
    if a.cmd in ("neuron", "ablate", "activity") and a.layer is None:
        fail("Say which block.")
    try:
        globals()["cmd_" + a.cmd](a, open_model(a.model))
    except SystemExit:
        raise
    except Exception as exc:
        fail(f"{type(exc).__name__}: {exc}")


if __name__ == "__main__":
    main()
