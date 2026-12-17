#!/usr/bin/env python3
"""Quantize AI — weight-space programming sidecar (MLX models).

An AI reads what this prints about a model's weights and activations, then writes a "weight program":
a short list of direct edits to specific neurons, attention heads, rows, columns or values. No gradient
descent, no training data, no loss function.

  dossier  architecture, per-layer weight norms, and the MLP neurons / attention heads whose activity differs most
           between prompts that show a behaviour and control prompts (one forward pass each, nothing is trained)
  slice    the actual numbers in a small window of one weight matrix (dequantized)
  apply    run a weight program and save the edited model as a new folder

Lines on stdout that start with "QAI " carry one JSON object each.
"""
import argparse
import json
import sys
from pathlib import Path


def emit(event, **kw):
    print("QAI " + json.dumps({"event": event, **kw}), flush=True)


def fail(message):
    emit("error", message=message)
    sys.exit(2)


def layers_of(model):
    for holder in (getattr(model, "model", None), model, getattr(getattr(model, "language_model", None), "model", None)):
        if holder is not None and hasattr(holder, "layers"):
            return holder.layers
    fail("This model's layers could not be found (supported: Llama, Qwen, Mistral, Gemma and similar).")


def split(model, path):
    """'model.layers.3.mlp.down_proj' -> (the mlp module, 'down_proj')."""
    head, _, last = path.rpartition(".")
    return (resolve(model, head) if head else model), last


def resolve(model, path):
    """'model.layers.3.mlp.down_proj' -> the module."""
    obj = model
    for part in path.split("."):
        obj = obj[int(part)] if part.isdigit() else getattr(obj, part)
    return obj


def weight_of(module):
    import mlx.core as mx
    if hasattr(module, "scales"):  # QuantizedLinear / QuantizedEmbedding
        return mx.dequantize(module.weight, module.scales, getattr(module, "biases", None), module.group_size, module.bits)
    return module.weight


def set_weight(parent, name, w):
    """Stores an edited matrix. A quantized one becomes a 16-bit Linear: re-quantizing would smear a precise edit across
    its whole group of values (one changed weight can flatten its 63 neighbours). Everything else stays quantized."""
    import mlx.core as mx
    import mlx.nn as nn
    module = getattr(parent, name) if not name.isdigit() else parent[int(name)]
    if hasattr(module, "scales"):
        bias = getattr(module, "bias", None)
        lin = nn.Linear(w.shape[1], w.shape[0], bias=bias is not None)
        lin.weight = w.astype(mx.float16)
        if bias is not None:
            lin.bias = bias
        setattr(parent, name, lin)
    else:
        module.weight = w.astype(module.weight.dtype)


def head_layout(model):
    args = getattr(model, "args", None)
    n_heads = getattr(args, "num_attention_heads", None) or getattr(args, "n_heads", None)
    hidden = getattr(args, "hidden_size", None)
    head_dim = getattr(args, "head_dim", None) or (hidden // n_heads if hidden and n_heads else None)
    return n_heads, head_dim


def chat_ids(tokenizer, prompt):
    if getattr(tokenizer, "chat_template", None):
        ids = tokenizer.apply_chat_template([{"role": "user", "content": prompt}], add_generation_prompt=True, tokenize=True)
        if isinstance(ids, dict) or hasattr(ids, "keys"):
            ids = ids["input_ids"]
        return list(ids)
    return tokenizer.encode(prompt)


def cmd_dossier(a):
    import mlx.core as mx
    import mlx.nn as nn
    from mlx_lm import load

    model, tokenizer = load(a.model)
    layers = layers_of(model)
    n_heads, head_dim = head_layout(model)
    pos = json.loads(Path(a.pos).read_text()) if a.pos else []
    neg = json.loads(Path(a.neg).read_text()) if a.neg else []

    # Weight geometry: the size of each projection in each block.
    norms = []
    for i, layer in enumerate(layers):
        row = {"layer": i}
        for name in ("self_attn.q_proj", "self_attn.k_proj", "self_attn.v_proj", "self_attn.o_proj", "mlp.gate_proj", "mlp.up_proj", "mlp.down_proj"):
            try:
                w = weight_of(resolve(layer, name)).astype(mx.float32)
                row[name.split(".")[-1]] = round(float(mx.sqrt(mx.sum(w * w)).item()), 2)
            except Exception:
                pass
        norms.append(row)
        emit("progress", fraction=(i + 1) / (2 * len(layers)), note=f"Reading the weights of block {i + 1} of {len(layers)}")

    contrast = []
    if pos and neg:
        sums = {}

        class Tap(nn.Module):
            """Passes input through unchanged and keeps the mean input per feature."""
            def __init__(self, inner, key):
                super().__init__()
                self.inner, self.key = inner, key

            def __call__(self, x):
                m = mx.mean(x.reshape(-1, x.shape[-1]).astype(mx.float32), axis=0)
                sums.setdefault(self.key, []).append(m)
                return self.inner(x)

        originals = []
        for i, layer in enumerate(layers):
            originals.append((layer.mlp.down_proj, layer.self_attn.o_proj))
            layer.mlp.down_proj = Tap(layer.mlp.down_proj, ("mlp", i))
            layer.self_attn.o_proj = Tap(layer.self_attn.o_proj, ("attn", i))

        def mean_activations(prompts):
            sums.clear()
            for p in prompts:
                model(mx.array([chat_ids(tokenizer, p)]))
            return {k: mx.mean(mx.stack(v), axis=0) for k, v in sums.items()}

        A = mean_activations(pos)
        B = mean_activations(neg)
        for i, layer in enumerate(layers):
            layer.mlp.down_proj, layer.self_attn.o_proj = originals[i]

        for i in range(len(layers)):
            d = A[("mlp", i)] - B[("mlp", i)]
            scale = float(mx.mean(mx.abs(B[("mlp", i)])).item()) or 1.0
            order = mx.argsort(-mx.abs(d))[: a.top].tolist()
            neurons = [{"neuron": int(n), "diff": round(float(d[n].item()), 4), "behaviour_mean": round(float(A[("mlp", i)][n].item()), 4),
                        "control_mean": round(float(B[("mlp", i)][n].item()), 4)} for n in order]
            entry = {"layer": i, "mlp_shift": round(float(mx.mean(mx.abs(d)).item()) / scale, 4), "top_neurons": neurons}
            if n_heads and head_dim:
                da = (A[("attn", i)] - B[("attn", i)]).reshape(n_heads, head_dim)
                hn = mx.sqrt(mx.sum(da * da, axis=1))
                entry["top_heads"] = [{"head": int(h), "shift": round(float(hn[h].item()), 4)} for h in mx.argsort(-hn)[:4].tolist()]
            contrast.append(entry)
            emit("progress", fraction=0.5 + (i + 1) / (2 * len(layers)), note=f"Comparing activity in block {i + 1} of {len(layers)}")

    args = getattr(model, "args", None)
    emit("dossier", layers=len(layers), heads=n_heads, head_dim=head_dim,
         hidden=getattr(args, "hidden_size", None), intermediate=getattr(args, "intermediate_size", None),
         tied_embeddings=bool(getattr(args, "tie_word_embeddings", False)), model_type=getattr(args, "model_type", ""),
         norms=norms, contrast=contrast)


def parse_range(text, limit):
    a, _, b = (text or "0:8").partition(":")
    lo = max(0, int(a or 0))
    hi = min(limit, int(b) if b else lo + 8)
    return lo, max(lo + 1, min(hi, lo + 32))


def cmd_slice(a):
    import mlx.core as mx
    from mlx_lm import load
    model, _ = load(a.model, lazy=True)   # read only the tensor being shown
    w = weight_of(resolve(model, a.tensor))
    r0, r1 = parse_range(a.rows, w.shape[0])
    c0, c1 = parse_range(a.cols, w.shape[1] if w.ndim > 1 else 1)
    window = (w[r0:r1, c0:c1] if w.ndim > 1 else w[r0:r1]).astype(mx.float32)
    emit("slice", tensor=a.tensor, shape=list(w.shape), rows=[r0, r1], cols=[c0, c1],
         values=[[round(float(v), 5) for v in row] for row in window.tolist()] if w.ndim > 1 else [round(float(v), 5) for v in window.tolist()])


def output_rows(model):
    """(parent, name) of the matrix that turns hidden states into token scores: lm_head, or the shared embedding."""
    if getattr(model, "lm_head", None) is not None:
        return model, "lm_head"
    inner = getattr(model, "model", model)
    return inner, "embed_tokens"


def token_ids(tokenizer, words):
    ids = set()
    for w in words:
        for v in {w, " " + w, w.capitalize(), " " + w.capitalize(), w.lower(), " " + w.lower()}:
            t = tokenizer.encode(v, add_special_tokens=False) if hasattr(tokenizer, "encode") else []
            if t:
                ids.add(int(t[0]))
    return sorted(ids)


def apply_op(model, layers, op, n_heads, head_dim, tokenizer=None):
    import mlx.core as mx
    import mlx.nn as nn
    kind = op.get("op")
    factor = float(op.get("factor", 0.0))
    if kind == "scale_neurons":
        # A neuron's contribution to the residual stream is one column of down_proj.
        mlp = layers[int(op["layer"])].mlp
        w = weight_of(mlp.down_proj).astype(mx.float32)
        idx = [int(n) for n in op["neurons"] if 0 <= int(n) < w.shape[1]]
        mask = mx.ones((w.shape[1],))
        mask[mx.array(idx)] = factor
        set_weight(mlp, "down_proj", w * mask[None, :])
        return f"layer {op['layer']}: scaled {len(idx)} MLP neurons by {factor}"
    if kind == "scale_heads":
        if not (n_heads and head_dim):
            raise ValueError("this model's attention heads could not be found")
        attn = layers[int(op["layer"])].self_attn
        w = weight_of(attn.o_proj).astype(mx.float32)
        mask = mx.ones((w.shape[1],))
        for h in op["heads"]:
            h = int(h)
            if 0 <= h < n_heads:
                mask[h * head_dim:(h + 1) * head_dim] = factor
        set_weight(attn, "o_proj", w * mask[None, :])
        return f"layer {op['layer']}: scaled heads {op['heads']} by {factor}"
    if kind in ("scale_rows", "scale_cols"):
        parent, name = split(model, op["tensor"])
        w = weight_of(resolve(model, op["tensor"])).astype(mx.float32)
        axis = 0 if kind == "scale_rows" else 1
        mask = mx.ones((w.shape[axis],))
        idx = [int(i) for i in op["index"] if 0 <= int(i) < w.shape[axis]]
        mask[mx.array(idx)] = factor
        set_weight(parent, name, w * (mask[:, None] if axis == 0 else mask[None, :]))
        return f"{op['tensor']}: scaled {len(idx)} {'rows' if axis == 0 else 'columns'} by {factor}"
    if kind == "set_values":
        parent, name = split(model, op["tensor"])
        w = weight_of(resolve(model, op["tensor"])).astype(mx.float32)
        for r, c, v in op["values"][:4096]:
            w[int(r), int(c)] = float(v)
        set_weight(parent, name, w)
        return f"{op['tensor']}: set {min(4096, len(op['values']))} values"
    if kind == "scale_token_rows":
        # The output row of a token decides how strongly the model is drawn to say it.
        parent, name = output_rows(model)
        mod = getattr(parent, name)
        w = weight_of(mod).astype(mx.float32)
        ids = token_ids(tokenizer, [str(x) for x in op.get("words", [])]) + [int(i) for i in op.get("tokens", [])]
        ids = [i for i in ids if 0 <= i < w.shape[0]]
        if not ids:
            raise ValueError("none of those words map to tokens")
        mask = mx.ones((w.shape[0],))
        mask[mx.array(ids)] = factor
        w = w * mask[:, None]
        if name == "embed_tokens":
            emb = nn.Embedding(w.shape[0], w.shape[1])
            emb.weight = w.astype(mx.float16)
            setattr(parent, name, emb)
        else:
            set_weight(parent, name, w)
        return f"output rows of {len(ids)} tokens ({', '.join(map(str, op.get('words', [])))}) scaled by {factor}" + (" (shared with the input embedding)" if name == "embed_tokens" else "")
    if kind == "scale_tensor":
        parent, name = split(model, op["tensor"])
        set_weight(parent, name, weight_of(resolve(model, op["tensor"])).astype(mx.float32) * factor)
        return f"{op['tensor']}: scaled by {factor}"
    raise ValueError(f"unknown operation {kind!r}")


def cmd_apply(a):
    import shutil
    from mlx_lm import load
    from mlx_lm.utils import save
    program = json.loads(Path(a.program).read_text())
    ops = program.get("ops", program) if isinstance(program, dict) else program
    model, tokenizer, config = load(a.model, return_config=True)
    layers = layers_of(model)
    n_heads, head_dim = head_layout(model)
    done = []
    for i, op in enumerate(ops[:64]):
        try:
            done.append(apply_op(model, layers, op, n_heads, head_dim, tokenizer))
        except Exception as exc:
            emit("skipped", index=i, op=op.get("op"), reason=str(exc)[:200])
        emit("progress", fraction=(i + 1) / max(1, len(ops)), note=f"Edit {i + 1} of {len(ops)}")
    if not done:
        fail("None of the edits could be applied.")
    out = Path(a.out)
    if out.exists():
        shutil.rmtree(out)
    save(out, a.model, model, tokenizer, config)
    (out / "weight_program.json").write_text(json.dumps({"source": a.model, "ops": ops, "applied": done}, indent=2))
    emit("done", path=str(out), applied=done)


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    d = sub.add_parser("dossier"); d.add_argument("--model", required=True); d.add_argument("--pos"); d.add_argument("--neg"); d.add_argument("--top", type=int, default=8)
    s = sub.add_parser("slice"); s.add_argument("--model", required=True); s.add_argument("--tensor", required=True); s.add_argument("--rows"); s.add_argument("--cols")
    x = sub.add_parser("apply"); x.add_argument("--model", required=True); x.add_argument("--program", required=True); x.add_argument("--out", required=True)
    a = p.parse_args()
    try:
        {"dossier": cmd_dossier, "slice": cmd_slice, "apply": cmd_apply}[a.cmd](a)
    except SystemExit:
        raise
    except Exception as exc:
        fail(f"{type(exc).__name__}: {exc}")


if __name__ == "__main__":
    main()
