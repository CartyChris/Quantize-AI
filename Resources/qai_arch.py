#!/usr/bin/env python3
"""Quantize AI — architecture lab sidecar (MLX).

  sparsify     turn a dense model into a mixture-of-experts that activates only k of E
               neuron groups per token (MoEfication: cluster neurons, fit a router,
               repair the output projections in closed form)
  specialists  merge several same-shape fine-tunes into one model whose router picks
               the right specialist per token (mergekit-moe style hidden-state gates)
  selftest     k = E must reproduce the dense model exactly

Output is a Hugging Face layout folder (Mixtral or Qwen3-MoE) that mlx-lm and the
llama.cpp converter both load. Lines starting with "QAI " are machine readable.
"""
import argparse
import gc
import json
import math
import shutil
import sys
import time
from pathlib import Path

import numpy as np

TARGET = {"llama": "mixtral", "mistral": "mixtral", "qwen3": "qwen3_moe"}
GATE_STD = 0.02  # tiny gate logits: ranking survives, softmax weights stay near-uniform


def emit(event, **kw):
    print("QAI " + json.dumps({"event": event, **kw}), flush=True)


def fail(m):
    emit("error", message=m)
    sys.exit(2)


def check_supported(cfg):
    mt = cfg.get("model_type")
    if mt not in TARGET:
        fail(f"“{mt}” models cannot be converted yet. Supported: Llama, Mistral and Qwen3 text models.")
    rs = cfg.get("rope_scaling") or {}
    rp = cfg.get("rope_parameters") or {}
    kind = rs.get("rope_type") or rs.get("type") or rp.get("rope_type") or "default"
    if TARGET[mt] == "mixtral" and kind not in ("default", None):
        fail(f"This model uses {kind} RoPE scaling, which the Mixtral runtime does not implement, so the result would be wrong.")
    if cfg.get("attention_bias") or cfg.get("mlp_bias"):
        fail("Models with bias terms in attention or MLP layers cannot be converted.")
    hd = cfg.get("head_dim")
    if TARGET[mt] == "mixtral" and hd and hd * cfg["num_attention_heads"] != cfg["hidden_size"]:
        fail("This model's attention head size does not match the Mixtral layout.")
    if TARGET[mt] == "mixtral" and cfg.get("sliding_window") and mt == "mistral":
        emit("log", message="Sliding-window attention becomes full attention in the converted model.")


def weight_of(m):
    import mlx.core as mx
    import mlx.nn as nn
    if isinstance(m, (nn.QuantizedLinear, nn.QuantizedEmbedding)):
        extra = {"mode": m.mode} if getattr(m, "mode", None) else {}
        return mx.dequantize(m.weight, m.scales, m.get("biases"), m.group_size, m.bits, **extra)
    return m.weight


def leaf_weights(module, prefix):
    """name -> full-precision array for every parameterised leaf under `module`."""
    import mlx.nn as nn
    out = {}
    for name, m in module.named_modules():
        path = ".".join(x for x in (prefix, name) if x)
        if isinstance(m, (nn.QuantizedLinear, nn.QuantizedEmbedding)):
            out[path + ".weight"] = weight_of(m)
        else:
            for k, v in m.items():
                if hasattr(v, "dtype") and hasattr(v, "shape"):
                    out[f"{path}.{k}" if path else k] = v
    return out


def token_chunks(tokenizer, text, length, limit):
    ids = tokenizer.encode(text)[:limit]
    n = len(ids) // length
    if n < 2:
        fail("Not enough calibration text.")
    return [ids[i * length:(i + 1) * length] for i in range(n)]


def measure(model, chunks, ref=None):
    """Held-out perplexity, and top-token agreement with a stored reference."""
    import mlx.core as mx
    nll, count, agree, tops = 0.0, 0, 0, []
    for i, c in enumerate(chunks):
        logits = model(mx.array([c]))[0, :-1].astype(mx.float32)
        lp = logits - mx.logsumexp(logits, axis=-1, keepdims=True)
        tgt = mx.array(c[1:])
        nll -= float(mx.take_along_axis(lp, tgt[:, None], axis=-1).sum())
        top = np.array(lp.argmax(-1))
        tops.append(top)
        count += len(c) - 1
        if ref is not None:
            agree += int((top == ref[i]).sum())
    return {"ppl": math.exp(nll / count), "top1": 100 * agree / count if ref is not None else None, "tops": tops}


def speed(model, tokenizer, n=48):
    """Decode speed, ignoring end-of-text so every model generates the same number of tokens."""
    import mlx.core as mx
    from mlx_lm.generate import generate_step
    ids = mx.array(tokenizer.encode("Write a short story about a lighthouse keeper."))
    t0, count = None, 0
    for _ in generate_step(ids, model, max_tokens=n):
        if t0 is None:
            t0 = time.perf_counter()
        else:
            count += 1
    return count / max(1e-6, time.perf_counter() - t0)


SEEDS = ["Explain how", "Write a Python function that", "The history of", "Once upon a time", "Question: What is", "def main():", "Dear team,",
         "To solve this problem, first", "The main difference between", "import numpy as np", "In 1969,", "Here is a list of", "A recipe for",
         "SELECT name FROM", "The scientist noticed", "<!DOCTYPE html>"]


def recover(src, out, text_chunks, steps, cfg, target, hold, ref):
    """Self-distillation: the dense model teaches its sparse copy to match its predictions."""
    import mlx.core as mx
    import mlx.nn as nn
    import mlx.optimizers as optim
    from mlx.utils import tree_flatten
    from mlx_lm.generate import generate_step
    from mlx_lm.sample_utils import make_sampler
    from mlx_lm.tuner.utils import linear_to_lora_layers
    from mlx_lm.utils import load

    teacher, tok = load(str(src))
    student, _ = load(str(out))
    L = 160
    data = [c[:L] for c in text_chunks]
    sampler = make_sampler(temp=1.0, top_p=0.95)
    want = min(320, max(32, steps))
    for i in range(want):  # data-free: the dense model writes its own lessons
        ids = tok.encode(SEEDS[i % len(SEEDS)])
        gen = [int(t) for t, _ in generate_step(mx.array(ids), teacher, max_tokens=L - len(ids), sampler=sampler)]
        data.append((ids + gen)[:L])
        if i % 8 == 0:
            emit("progress", fraction=0.9, note=f"The dense model is writing lessons ({i + 1}/{want})")
    data = [d for d in data if len(d) == L]
    n_params = sum(v.size for _, v in tree_flatten(student.parameters()))
    student.freeze()
    if n_params < 700_000_000:
        for layer in student.model.layers:
            # experts only: the router's logits are deliberately tiny, so an optimiser step would scramble it
            (layer.block_sparse_moe if target == "mixtral" else layer.mlp).switch_mlp.unfreeze()
        student.set_dtype(mx.float32, lambda d: d in (mx.float16, mx.bfloat16))
        lr = 1e-4
    else:
        linear_to_lora_layers(student, len(student.model.layers), {"rank": 16, "scale": 2.0, "dropout": 0.0})
        lr = 2e-4
    opt = optim.Adam(learning_rate=optim.cosine_decay(lr, steps, lr * 0.05))

    def loss_fn(m, x, tl):
        sl = m(x).astype(mx.float32)
        return (mx.exp(tl) * (tl - nn.log_softmax(sl, axis=-1))).sum(-1).mean()

    vg = nn.value_and_grad(student, loss_fn)
    rng = np.random.default_rng(3)
    first = last = None
    for st in range(steps):
        x = mx.array([data[i] for i in rng.choice(len(data), min(4, len(data)), replace=False)])
        tl = mx.stop_gradient(nn.log_softmax(teacher(x).astype(mx.float32), axis=-1))
        loss, grads = vg(student, x, tl)
        grads, _ = optim.clip_grad_norm(grads, 1.0)
        opt.update(student, grads)
        mx.eval(student.parameters(), opt.state, loss)
        last = float(loss)
        first = first if first is not None else last
        if st % 5 == 0:
            emit("progress", fraction=0.9 + 0.08 * st / steps, note=f"Recovering quality · step {st + 1}/{steps} · divergence {last:.3f}")
    for name, m in list(student.named_modules()):
        if hasattr(m, "fuse"):
            parent = student
            *path, leaf = name.split(".")
            for part in path:
                parent = parent[int(part)] if part.isdigit() else getattr(parent, part)
            setattr(parent, leaf, m.fuse())
    score = measure(student, hold, ref)
    flat = dict(tree_flatten(student.parameters()))
    return flat, score, first, last


def write_hf(flat, out, src, cfg, target, experts, dtype):
    """Save stacked-expert MLX weights back in the Hugging Face layout."""
    for f in Path(out).glob("model-*.safetensors"):
        f.unlink()
    w = Writer(out)
    groups = {}
    for k, v in flat.items():
        key = int(k.split(".")[2]) if k.startswith("model.layers.") else -1
        groups.setdefault(key, {})[k] = v
    proj = {"gate_proj": 0, "down_proj": 1, "up_proj": 2}
    for li, d in sorted(groups.items()):
        t = {}
        for k, v in d.items():
            if ".switch_mlp." in k:
                which = proj[k.split(".")[-2]]
                for e in range(experts):
                    t[expert_names(target, li, e)[1][which]] = v[e]
            else:
                t[k] = v
        w.shard(t, dtype)
    w.finish(src, cfg)
    return w.bytes


def balanced_clusters(feats, e, cap, iters=12, seed=7):
    """Balanced k-means: every cluster receives at most `cap` rows."""
    rng = np.random.default_rng(seed)
    n = feats.shape[0]
    cent = feats[rng.choice(n, e, replace=False)].copy()
    assign = np.zeros(n, dtype=np.int64)
    for _ in range(iters):
        sim = feats @ cent.T
        order = np.argsort(-(np.sort(sim, axis=1)[:, -1] - np.sort(sim, axis=1)[:, -2] if e > 1 else sim[:, 0]))
        room = np.full(e, cap)
        pref = np.argsort(-sim, axis=1)
        new = np.empty(n, dtype=np.int64)
        for i in order:
            for c in pref[i]:
                if room[c] > 0:
                    new[i] = c
                    room[c] -= 1
                    break
        if (new == assign).all():
            break
        assign = new
        for c in range(e):
            m = feats[assign == c]
            if len(m):
                v = m.mean(0)
                cent[c] = v / (np.linalg.norm(v) + 1e-9)
    return assign


class Writer:
    def __init__(self, out):
        self.out = Path(out)
        self.out.mkdir(parents=True, exist_ok=True)
        self.map, self.n, self.bytes = {}, 0, 0

    def shard(self, tensors, dtype):
        import mlx.core as mx
        name = f"model-{self.n:05d}.safetensors"
        self.n += 1
        fixed = {k: mx.contiguous(v.astype(dtype)) for k, v in tensors.items()}
        mx.eval(*fixed.values())
        mx.save_safetensors(str(self.out / name), fixed, metadata={"format": "pt"})
        for k, v in fixed.items():
            self.map[k] = name
            self.bytes += v.nbytes

    def finish(self, src, config):
        (self.out / "model.safetensors.index.json").write_text(json.dumps({"metadata": {"total_size": self.bytes}, "weight_map": self.map}))
        (self.out / "config.json").write_text(json.dumps(config, indent=2))
        for f in Path(src).iterdir():
            if f.is_file() and (f.name.startswith(("tokenizer", "special_tokens", "vocab", "merges", "chat_template", "added_tokens", "generation_config")) or f.suffix == ".model"):
                shutil.copy(f, self.out / f.name)


def moe_config(cfg, experts, k, inner):
    c = {x: v for x, v in cfg.items() if x not in ("quantization", "quantization_config", "rope_parameters")}
    theta = (cfg.get("rope_parameters") or {}).get("rope_theta") or cfg.get("rope_theta") or 10000.0
    c["rope_theta"] = theta
    if TARGET[cfg["model_type"]] == "mixtral":
        c.update(model_type="mixtral", architectures=["MixtralForCausalLM"], num_local_experts=experts, num_experts_per_tok=k,
                 intermediate_size=inner, sliding_window=None, output_router_logits=False, router_aux_loss_coef=0.0,
                 num_key_value_heads=cfg.get("num_key_value_heads") or cfg["num_attention_heads"])
    else:
        c.update(model_type="qwen3_moe", architectures=["Qwen3MoeForCausalLM"], num_experts=experts, num_experts_per_tok=k,
                 moe_intermediate_size=inner, decoder_sparse_step=1, mlp_only_layers=[], norm_topk_prob=True,
                 head_dim=cfg.get("head_dim") or cfg["hidden_size"] // cfg["num_attention_heads"])
    c.setdefault("tie_word_embeddings", False)
    return c


def expert_names(target, layer, e):
    if target == "mixtral":
        p = f"model.layers.{layer}.block_sparse_moe"
        return f"{p}.gate.weight", [f"{p}.experts.{e}.{w}.weight" for w in ("w1", "w2", "w3")]
    p = f"model.layers.{layer}.mlp"
    return f"{p}.gate.weight", [f"{p}.experts.{e}.{w}.weight" for w in ("gate_proj", "down_proj", "up_proj")]


def run_sparsify(src, out, experts, k, text, max_tokens=3072, repair=True, quiet=False, do_speed=True, recover_steps=0):
    import mlx.core as mx
    import mlx.nn as nn
    from mlx_lm.models.base import create_attention_mask
    from mlx_lm.utils import load

    if not 1 <= k <= experts:
        fail("Active experts must be between 1 and the number of experts.")
    emit("progress", fraction=0.02, note="Loading the dense model")
    model, tokenizer, cfg = load(str(src), return_config=True, lazy=True)
    check_supported(cfg)
    target = TARGET[cfg["model_type"]]
    chunks = token_chunks(tokenizer, text, 192, max_tokens + 768)
    n_hold = max(1, min(4, len(chunks) // 4))
    hold, calib = chunks[-n_hold:], chunks[:-n_hold]
    emit("progress", fraction=0.05, note="Measuring the dense model")
    before = measure(model, hold)
    tps_before = speed(model, tokenizer) if do_speed else 0.0

    layers = model.model.layers
    L = len(layers)
    hidden = [model.model.embed_tokens(mx.array([c])) for c in calib]
    inner_total = weight_of(layers[0].mlp.gate_proj).shape[0]
    cap = math.ceil(inner_total / experts)
    dtype = weight_of(layers[0].self_attn.q_proj).dtype
    if dtype not in (mx.float16, mx.bfloat16):
        dtype = mx.bfloat16
    writer = Writer(out)
    top = {"model.embed_tokens.weight": weight_of(model.model.embed_tokens), "model.norm.weight": model.model.norm.weight}
    if hasattr(model, "lm_head") and not cfg.get("tie_word_embeddings"):
        top["lm_head.weight"] = weight_of(model.lm_head)
    total = sum(int(v.size) for v in top.values())
    writer.shard(top, dtype)
    active = total
    rng = np.random.default_rng(7)
    errs = []

    for li, layer in enumerate(layers):
        mlp = layer.mlp
        # Hidden states entering this block's MLP, following the already-sparse blocks before it.
        mask = create_attention_mask(hidden[0], None)
        post = []
        for h in hidden:
            r = layer.self_attn(layer.input_layernorm(h), mask, None)
            post.append(h + r)
        X = mx.concatenate([layer.post_attention_layernorm(h)[0] for h in post]).astype(mx.float32)
        wg, wu, wd = (weight_of(m).astype(mx.float32) for m in (mlp.gate_proj, mlp.up_proj, mlp.down_proj))
        G = nn.silu(X @ wg.T) * (X @ wu.T)           # tokens x neurons
        D = wd.T                                      # neurons x hidden
        Y = G @ D
        mx.eval(X, G, Y)

        strength = np.array(mx.abs(G) * mx.linalg.norm(D, axis=1)[None, :])
        proj = rng.standard_normal((strength.shape[0], min(64, strength.shape[0]))).astype(np.float32)
        feats = (strength / (strength.sum(0, keepdims=True) + 1e-9)).T @ proj
        feats -= feats.mean(0, keepdims=True)
        feats /= np.linalg.norm(feats, axis=1, keepdims=True) + 1e-9
        assign = balanced_clusters(feats, experts, cap)
        groups = [np.where(assign == e)[0] for e in range(experts)]

        if k < experts:
            S = np.stack([np.array(mx.linalg.norm(G[:, mx.array(g)] @ D[mx.array(g)], axis=1)) for g in groups], 1).astype(np.float64)
            S -= S.mean(1, keepdims=True)
            Xn = np.array(X).astype(np.float64)
            A = Xn.T @ Xn
            W = np.linalg.solve(A + np.eye(A.shape[0]) * (0.02 * np.trace(A) / A.shape[0]), Xn.T @ S)
            pred = Xn @ W
            W *= GATE_STD / (pred.std() + 1e-12)
        else:
            W = np.zeros((X.shape[1], experts))
        gate = mx.array(W.astype(np.float32))
        sel = np.argsort(-np.array(X @ gate), axis=1)[:, :k] if k < experts else None

        Dn = D
        if k < experts:
            keep = np.zeros((X.shape[0], experts), dtype=np.float32)
            np.put_along_axis(keep, sel, 1.0, axis=1)
            Gm = G * mx.array(keep[:, assign])
            R = Y - Gm @ D
            err0 = float(mx.linalg.norm(R) / mx.linalg.norm(Y))
            best = (err0, None)
            if repair:
                T = Gm.shape[0]
                cut = int(T * 0.8)
                K = np.array(Gm @ Gm.T).astype(np.float64)
                Rn = np.array(R).astype(np.float64)
                scale = np.trace(K) / T
                val0 = np.linalg.norm(Rn[cut:])
                pick = (val0, None)
                for alpha in (0.1, 0.3, 1.0, 3.0, 10.0):  # ridge strength chosen on unseen tokens
                    C = np.linalg.solve(K[:cut, :cut] + np.eye(cut) * alpha * scale, Rn[:cut])
                    v = np.linalg.norm(Rn[cut:] - K[cut:, :cut] @ C)
                    if v < pick[0]:
                        pick = (v, alpha)
                if pick[1] is not None:
                    C = np.linalg.solve(K + np.eye(T) * pick[1] * scale, Rn)
                    Dn = D + Gm.T @ mx.array(C.astype(np.float32))
                    best = (err0 * pick[0] / val0, pick[1])
            errs.append(best[0])
        # The runtime averages k experts with ~uniform weights, so scale by k to get their sum.
        Dk = Dn * k
        out_t = {f"model.layers.{li}.{n}": v for n, v in leaf_weights(layer, "").items() if not n.startswith("mlp.")}
        non_mlp = sum(int(v.size) for v in out_t.values())
        d = X.shape[1]
        for e, g in enumerate(groups):
            idx = mx.array(g)
            gate_name, (n1, n2, n3) = expert_names(target, li, e)

            def pad(a):  # rows -> cap
                return a if a.shape[0] == cap else mx.concatenate([a, mx.zeros((cap - a.shape[0], a.shape[1]), dtype=a.dtype)])

            out_t[n1] = pad(wg[idx])
            out_t[n3] = pad(wu[idx])
            out_t[n2] = pad(Dk[idx]).T
        out_t[gate_name] = gate.T
        writer.shard(out_t, dtype)
        total += non_mlp + experts * 3 * cap * d + experts * d
        active += non_mlp + k * 3 * cap * d + experts * d

        # Advance with the sparse block so later blocks see what they will see at run time.
        off = 0
        nxt = []
        for h in post:
            n = h.shape[1]
            Gi = G[off:off + n]
            if k < experts:
                Gi = Gi * mx.array(keep[off:off + n][:, assign])
            nxt.append((h.astype(mx.float32) + (Gi @ Dn)[None]).astype(h.dtype))
            off += n
        hidden = nxt
        mx.eval(*hidden)
        mx.clear_cache()
        emit("progress", fraction=0.08 + 0.8 * (li + 1) / L, note=f"Block {li + 1} of {L}" + (f" · {100 * errs[-1]:.0f}% of the MLP signal not reproduced" if errs else ""))

    writer.finish(src, moe_config(cfg, experts, k, cap))
    # Every name that still points at the dense model must go, or both models sit in memory at once.
    del model, hidden
    layers = layer = mlp = top = out_t = X = G = Y = D = Dn = Dk = wg = wu = wd = None
    gc.collect()
    mx.clear_cache()
    emit("progress", fraction=0.92, note="Measuring the sparse model")
    m2, tok2 = load(str(out))
    after = measure(m2, hold, before["tops"])
    tps_after = speed(m2, tok2) if do_speed else 0.0
    raw = {"ppl_raw": after["ppl"], "top1_raw": after["top1"]}
    if recover_steps > 0 and k < experts:
        del m2
        mx.clear_cache()
        flat, score, kl0, kl1 = recover(src, out, calib, recover_steps, cfg, target, hold, before["tops"])
        raw.update(kl_start=kl0, kl_end=kl1, recovered=bool(score["ppl"] < after["ppl"]))
        if score["ppl"] < after["ppl"]:  # keep the recovery only if held-out text agrees
            after = score
            writer.bytes = write_hf(flat, out, src, moe_config(cfg, experts, k, cap), target, experts, dtype)
    res = dict(**raw, total_params=total, active_params=active, ppl_before=before["ppl"], ppl_after=after["ppl"], top1=after["top1"],
               tps_before=tps_before, tps_after=tps_after, bytes=writer.bytes, experts=experts, active=k,
               mlp_error=float(np.mean(errs)) if errs else 0.0)
    if not quiet:
        emit("done", **res)
    return res


def cmd_sparsify(a):
    text = Path(a.calib).read_text(errors="ignore")
    run_sparsify(a.src, a.out, a.experts, a.active, text, max_tokens=a.tokens, recover_steps=a.recover)


def cmd_specialists(a):
    import mlx.core as mx
    from mlx_lm.models.base import create_attention_mask
    from mlx_lm.utils import load

    spec = json.loads(a.spec)  # [{"path":..., "prompts":[...]}]
    if len(spec) < 2:
        fail("Choose at least two models.")
    emit("progress", fraction=0.02, note="Loading the models")
    loaded = [load(s["path"], return_config=True, lazy=True) for s in spec]
    base, tokenizer, cfg = loaded[0]
    check_supported(cfg)
    target = TARGET[cfg["model_type"]]
    for (_, _, c), s in zip(loaded[1:], spec[1:]):
        for key in ("model_type", "hidden_size", "num_hidden_layers", "intermediate_size", "num_attention_heads", "vocab_size"):
            if c.get(key) != cfg.get(key):
                fail(f"“{Path(s['path']).name}” has a different {key}; every specialist must be a fine-tune of the same model.")
    N, L = len(spec), cfg["num_hidden_layers"]

    # One routing vector per specialist per block: mean MLP input over its example prompts.
    means = []
    for si, s in enumerate(spec):
        prompts = [p for p in s.get("prompts", []) if p.strip()][:16]
        if not prompts:
            fail(f"Give “{Path(s['path']).name}” at least one example prompt, so the router knows when to use it.")
        acc = [None] * L
        for p in prompts:
            try:
                ids = tokenizer.apply_chat_template([{"role": "user", "content": p}], add_generation_prompt=True)
            except Exception:
                ids = tokenizer.encode(p)
            h = base.model.embed_tokens(mx.array([ids[:256]]))
            mask = create_attention_mask(h, None)
            for li, layer in enumerate(base.model.layers):
                mid = h + layer.self_attn(layer.input_layernorm(h), mask, None)
                x = layer.post_attention_layernorm(mid)
                v = x[0].astype(mx.float32).mean(0)
                acc[li] = v if acc[li] is None else acc[li] + v
                h = mid + layer.mlp(x)
            mx.eval(acc)
        means.append([v / len(prompts) for v in acc])
        emit("progress", fraction=0.05 + 0.25 * (si + 1) / N, note=f"Learning when to use specialist {si + 1} of {N}")

    dtype = weight_of(base.model.layers[0].self_attn.q_proj).dtype
    if dtype not in (mx.float16, mx.bfloat16):
        dtype = mx.bfloat16
    writer = Writer(a.out)
    top = {"model.embed_tokens.weight": weight_of(base.model.embed_tokens), "model.norm.weight": base.model.norm.weight}
    if hasattr(base, "lm_head") and not cfg.get("tie_word_embeddings"):
        top["lm_head.weight"] = weight_of(base.lm_head)
    total = active = sum(int(v.size) for v in top.values())
    writer.shard(top, dtype)
    k = max(1, min(a.active, N))
    for li in range(L):
        out_t = {f"model.layers.{li}.{n}": v for n, v in leaf_weights(base.model.layers[li], "").items() if not n.startswith("mlp.")}
        n0 = sum(int(v.size) for v in out_t.values())
        g = mx.stack([m[li] for m in means])
        g = g - g.mean(0, keepdims=True)
        g = g / (mx.linalg.norm(g, axis=1, keepdims=True) + 1e-6)
        per = 0
        for e in range(N):
            mlp = loaded[e][0].model.layers[li].mlp
            gate_name, (n1, n2, n3) = expert_names(target, li, e)
            out_t[n1], out_t[n2], out_t[n3] = weight_of(mlp.gate_proj), weight_of(mlp.down_proj), weight_of(mlp.up_proj)
            per = sum(int(out_t[n].size) for n in (n1, n2, n3))
        out_t[gate_name] = g
        total += n0 + N * per + int(g.size)
        active += n0 + k * per + int(g.size)
        writer.shard(out_t, dtype)
        emit("progress", fraction=0.3 + 0.6 * (li + 1) / L, note=f"Assembling block {li + 1} of {L}")
    writer.finish(spec[0]["path"], moe_config(cfg, N, k, cfg["intermediate_size"]))
    del loaded, base
    mx.clear_cache()
    emit("progress", fraction=0.94, note="Checking the merged model")
    m2, t2 = load(str(a.out))
    tps = speed(m2, t2, 32)
    emit("done", total_params=total, active_params=active, bytes=writer.bytes, experts=N, active=k, tps_after=tps)


def cmd_selftest(a):
    import tempfile
    text = Path(a.calib).read_text(errors="ignore")
    with tempfile.TemporaryDirectory() as d:
        r = run_sparsify(a.src, Path(d) / "m", 4, 4, text, max_tokens=768, quiet=True, do_speed=False)
    ok = r["top1"] > 95 and abs(r["ppl_after"] - r["ppl_before"]) / r["ppl_before"] < 0.02
    emit("selftest", ok=ok, **r)
    sys.exit(0 if ok else 1)


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("sparsify")
    s.add_argument("--src", required=True); s.add_argument("--out", required=True); s.add_argument("--calib", required=True)
    s.add_argument("--experts", type=int, default=8); s.add_argument("--active", type=int, default=4)
    s.add_argument("--tokens", type=int, default=3072); s.add_argument("--recover", type=int, default=0); s.set_defaults(fn=cmd_sparsify)
    m = sub.add_parser("specialists")
    m.add_argument("--out", required=True); m.add_argument("--spec", required=True)
    m.add_argument("--active", type=int, default=1); m.set_defaults(fn=cmd_specialists)
    t = sub.add_parser("selftest"); t.add_argument("--src", required=True); t.add_argument("--calib", required=True); t.set_defaults(fn=cmd_selftest)
    a = p.parse_args()
    try:
        a.fn(a)
    except SystemExit:
        raise
    except Exception as exc:
        import traceback
        traceback.print_exc()
        fail(f"{type(exc).__name__}: {exc}")


if __name__ == "__main__":
    main()
