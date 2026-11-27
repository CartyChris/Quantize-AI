#!/usr/bin/env python3
"""Quantize AI — Weight Lab sidecar.

Reads and rewrites model weights for the app:
  stats      per-tensor statistics (sampled) for a GGUF file or a safetensors folder
  grid       a down-sampled |weight| grid of one tensor, for the 3D surface view
  edit       apply weight / structure operations and write a new model
  setmeta    change a fixed-size metadata value of a GGUF file in place
  layerscan  measure how much each transformer block changes the residual stream (MLX)

GGUF support uses llama.cpp's gguf-py (MIT); MLX support uses mlx-lm (MIT).
Machine-readable lines on stdout start with "QAI " followed by one JSON object.
"""
import argparse
import copy
import json
import os
import re
import struct
import sys
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
if (HERE / "llama" / "gguf-py").exists():
    sys.path.insert(0, str(HERE / "llama" / "gguf-py"))

VALUE_OPS = {"scale", "noise", "prune", "clip"}


def emit(event, **kw):
    print("QAI " + json.dumps({"event": event, **kw}), flush=True)


def fail(message):
    emit("error", message=message)
    sys.exit(2)


def is_gguf(path):
    p = Path(path)
    if not p.is_file():
        return False
    with open(p, "rb") as f:
        return f.read(4) == b"GGUF"


def summarize(x):
    x = np.asarray(x, dtype=np.float32).reshape(-1)
    if x.size == 0:
        return None
    return {
        "mean": float(x.mean()), "std": float(x.std()), "absmax": float(np.abs(x).max()),
        "absmean": float(np.abs(x).mean()), "sparsity": float((np.abs(x) < 1e-6).mean()),
    }


# ---------------------------------------------------------------- safetensors (numpy, no deps)

ST_DTYPES = {"F32": np.float32, "F16": np.float16, "BF16": np.uint16, "F64": np.float64,
             "U32": np.uint32, "I32": np.int32, "U8": np.uint8, "I64": np.int64}


def st_tensors(folder):
    """Yield (name, dtype_str, shape, loader) for every tensor in a safetensors folder."""
    for f in sorted(Path(folder).glob("*.safetensors")):
        with open(f, "rb") as fh:
            n = struct.unpack("<Q", fh.read(8))[0]
            header = json.loads(fh.read(n))
        base = 8 + n
        for name, info in header.items():
            if name == "__metadata__":
                continue
            dt, shape, (a, b) = info["dtype"], info["shape"], info["data_offsets"]

            def load(f=f, dt=dt, shape=shape, a=a, b=b, base=base):
                arr = np.memmap(f, dtype=ST_DTYPES.get(dt, np.uint8), mode="r", offset=base + a, shape=tuple(shape) if dt in ST_DTYPES else (b - a,))
                if dt == "BF16":
                    return (arr.astype(np.uint32) << 16).view(np.float32)
                return arr

            yield name, dt, shape, load


def sample_rows(n_rows, k):
    if n_rows <= k:
        return np.arange(n_rows)
    return np.linspace(0, n_rows - 1, k).astype(np.int64)


# ---------------------------------------------------------------- stats / grid

def gguf_sample(t, rows=24):
    import gguf
    data = t.data
    if data.ndim < 2:
        return gguf.quants.dequantize(np.asarray(data), t.tensor_type)
    idx = sample_rows(data.shape[0], rows)
    return gguf.quants.dequantize(np.asarray(data[idx]), t.tensor_type)


def cmd_stats(a):
    out = []
    if is_gguf(a.model):
        import gguf
        reader = gguf.GGUFReader(a.model, "r")
        total = len(reader.tensors)
        for i, t in enumerate(reader.tensors):
            row = {"name": t.name, "shape": [int(d) for d in t.shape], "type": t.tensor_type.name, "params": int(t.n_elements)}
            try:
                row.update(summarize(gguf_sample(t)) or {})
            except Exception as exc:  # exotic quant type without a numpy decoder
                row["note"] = str(exc)[:80]
            out.append(row)
            if i % 25 == 0:
                emit("progress", fraction=(i + 1) / total, note=f"Reading tensor {i + 1} of {total}")
    else:
        tensors = list(st_tensors(a.model))
        for i, (name, dt, shape, load) in enumerate(tensors):
            row = {"name": name, "shape": shape, "type": dt, "params": int(np.prod(shape)) if shape else 1}
            if dt in ("F32", "F16", "BF16", "F64"):
                arr = load()
                flat = arr.reshape(-1)
                step = max(1, flat.size // 200_000)
                row.update(summarize(flat[::step]) or {})
            out.append(row)
            if i % 25 == 0:
                emit("progress", fraction=(i + 1) / len(tensors), note=f"Reading tensor {i + 1} of {len(tensors)}")
    emit("stats", tensors=out)


def cmd_grid(a):
    size = a.size
    arr = None
    if is_gguf(a.model):
        import gguf
        reader = gguf.GGUFReader(a.model, "r")
        t = next((t for t in reader.tensors if t.name == a.tensor), None)
        if t is None:
            fail(f"No tensor named {a.tensor}.")
        arr = gguf_sample(t, rows=size)
    else:
        for name, dt, shape, load in st_tensors(a.model):
            if name == a.tensor:
                if dt not in ("F32", "F16", "BF16", "F64"):
                    fail("This tensor is stored quantized; its values cannot be shown directly.")
                full = load()
                full = full.reshape(full.shape[0], -1) if full.ndim >= 2 else full.reshape(1, -1)
                arr = np.asarray(full[sample_rows(full.shape[0], size)], dtype=np.float32)
                break
        if arr is None:
            fail(f"No tensor named {a.tensor}.")
    arr = np.abs(np.asarray(arr, dtype=np.float32))
    arr = arr.reshape(arr.shape[0], -1) if arr.ndim >= 2 else arr.reshape(1, -1)
    cols = (arr.shape[1] // size) * size
    if cols >= size:
        arr = arr[:, :cols].reshape(arr.shape[0], size, -1).mean(axis=2)
    peak = float(arr.max()) or 1.0
    emit("grid", rows=int(arr.shape[0]), cols=int(arr.shape[1]), peak=peak, values=[[round(float(v) / peak, 4) for v in r] for r in arr])


# ---------------------------------------------------------------- edit: shared op logic

def matches(op, name):
    p = op.get("pattern") or ""
    return p == "" or p == "*" or p in name


def apply_np(w, op, rng):
    kind = op["op"]
    if kind == "scale":
        return w * float(op.get("factor", 1.0))
    if kind == "noise":
        return w + rng.standard_normal(w.shape).astype(np.float32) * float(op.get("std", 0.01)) * float(w.std())
    if kind == "prune":
        s = min(0.99, max(0.0, float(op.get("sparsity", 0.1))))
        thr = np.quantile(np.abs(w).reshape(-1)[:: max(1, w.size // 2_000_000)], s)
        return np.where(np.abs(w) >= thr, w, 0).astype(np.float32)
    if kind == "clip":
        k = float(op.get("sigma", 4.0))
        mu, sd = float(w.mean()), float(w.std())
        return np.clip(w, mu - k * sd, mu + k * sd)
    return w


# Projections that write into the residual stream; zeroing them makes a block a no-op.
WRITERS = ("o_proj", "down_proj", "out_proj", "c_proj", "dense_4h_to_h", "wo", "w2", "attn_output", "ffn_down")


class Grown(int):
    """A source index whose copy is identity-initialised (its output projections are zeroed)."""


def layer_plan(n_layers, ops):
    """Returns the new layer order as a list of source indices (drop, duplicate and grow applied)."""
    order = list(range(n_layers))
    for op in ops:
        if op["op"] == "drop_layers":
            drop = {int(i) for i in op.get("layers", [])}
            order = [i for i in order if i not in drop]
        elif op["op"] == "dup_layers":
            dup = {int(i) for i in op.get("layers", [])}
            nxt = []
            for i in order:
                nxt.append(i)
                if i in dup:
                    nxt.append(i)
            order = nxt
        elif op["op"] == "grow_layers":
            grow = {int(i) for i in op.get("layers", [])}
            nxt = []
            for i in order:
                nxt.append(i)
                if int(i) in grow and not isinstance(i, Grown):
                    nxt.append(Grown(i))
            order = nxt
    if not order:
        fail("At least one layer must remain.")
    return order


# ---------------------------------------------------------------- edit: GGUF

def edit_gguf(a, ops):
    import gguf
    reader = gguf.GGUFReader(a.model, "r")
    arch = reader.get_field(gguf.Keys.General.ARCHITECTURE).contents()
    bc_key = f"{arch}.block_count"
    n_layers = int(reader.get_field(bc_key).contents()) if reader.get_field(bc_key) else 0
    order = layer_plan(n_layers, ops) if n_layers else []
    structure_changed = order != list(range(n_layers))
    meta = {op["key"]: op["value"] for op in ops if op["op"] == "set_meta"}
    value_ops = [op for op in ops if op["op"] in VALUE_OPS]
    rng = np.random.default_rng(int(a.seed))

    writer = gguf.GGUFWriter(a.out, arch=arch, endianess=reader.endianess)
    align = reader.get_field(gguf.Keys.General.ALIGNMENT)
    if align is not None:
        writer.data_alignment = int(align.contents())
    for field in reader.fields.values():
        if field.name == gguf.Keys.General.ARCHITECTURE or field.name.startswith("GGUF."):
            continue
        vt = field.types[0]
        sub = field.types[-1] if vt == gguf.GGUFValueType.ARRAY else None
        val = field.contents()
        if field.name == bc_key and structure_changed:
            val = len(order)
        if field.name in meta:
            raw = meta.pop(field.name)
            val = type(val)(raw) if not isinstance(val, (list, str)) else raw
        writer.add_key_value(field.name, val, vt, sub_type=sub)
    for key, raw in meta.items():  # new keys: infer a type
        if isinstance(raw, bool):
            writer.add_bool(key, raw)
        elif isinstance(raw, int):
            writer.add_uint32(key, raw)
        elif isinstance(raw, float):
            writer.add_float32(key, raw)
        else:
            writer.add_string(key, str(raw))

    blk = re.compile(r"^blk\.(\d+)\.(.*)$")
    by_layer, plain = {}, []
    for t in reader.tensors:
        m = blk.match(t.name)
        if m:
            by_layer.setdefault(int(m.group(1)), []).append((m.group(2), t))
        else:
            plain.append(t)
    plan = [(t.name, t) for t in plain]
    zero = set()
    for new_i, src_i in enumerate(order if n_layers else []):
        for suffix, t in by_layer.get(int(src_i), []):
            name = f"blk.{new_i}.{suffix}"
            plan.append((name, t))
            if isinstance(src_i, Grown) and any(suffix.startswith(w + ".") for w in WRITERS):
                zero.add(name)

    def materialize(name, t):
        touched = [op for op in value_ops if matches(op, name)] if len(t.shape) >= 2 else []
        if not touched:
            return np.asarray(t.data), t.tensor_type, t.data.shape
        w = np.asarray(gguf.quants.dequantize(np.asarray(t.data), t.tensor_type), dtype=np.float32)
        for op in touched:
            w = apply_np(w, op, rng)
        w = w.astype(np.float16)
        return w, gguf.GGMLQuantizationType.F16, w.shape

    edited = 0
    cache = {}
    for name, t in plan:  # pass 1: tensor directory
        touched = len(t.shape) >= 2 and any(matches(op, name) for op in value_ops)
        if touched:
            data, qt, shape = materialize(name, t)
            cache[name] = data
            edited += 1
            writer.add_tensor_info(name, shape, data.dtype, data.nbytes, qt)
        else:
            writer.add_tensor_info(name, t.data.shape, t.data.dtype, t.data.nbytes, t.tensor_type)
    writer.write_header_to_file()
    writer.write_kv_data_to_file()
    writer.write_ti_data_to_file()
    for i, (name, t) in enumerate(plan):  # pass 2: data
        data = cache.pop(name) if name in cache else np.asarray(t.data)
        if name in zero:  # every ggml block format decodes all-zero bytes to 0.0
            data = np.zeros_like(data)
        writer.write_tensor_data(data, tensor_endianess=reader.endianess)
        if i % 20 == 0:
            emit("progress", fraction=0.1 + 0.9 * (i + 1) / len(plan), note=f"Writing tensor {i + 1} of {len(plan)}")
    writer.close()
    emit("done", edited=edited, layers=len(order) if n_layers else 0, bytes=os.path.getsize(a.out), widened=edited > 0)


# ---------------------------------------------------------------- edit: MLX

def layer_holder(model):
    for obj in (getattr(model, "model", None), getattr(model, "language_model", None), model):
        if obj is not None and isinstance(getattr(obj, "layers", None), list):
            return obj
    fail("This architecture does not expose its layer list.")


def zero_writers(layer):
    import mlx.core as mx
    hit = 0
    for name, m in layer.named_modules():
        if name.split(".")[-1] in WRITERS and "weight" in m:
            for key in ("scales", "biases", "bias") if "scales" in m else ("weight", "bias"):
                if key in m and m[key] is not None:
                    m[key] = mx.zeros_like(m[key])
            hit += 1
    if hit < 2:
        fail("This architecture's output projections were not recognised, so a neutral block cannot be added.")


def edit_mlx(a, ops):
    import mlx.core as mx
    from mlx.utils import tree_flatten, tree_unflatten
    from mlx_lm.utils import dequantize_model, load, quantize_model, save

    emit("progress", fraction=0.05, note="Loading weights")
    model, tokenizer, config = load(a.model, return_config=True, lazy=True)
    qcfg = config.get("quantization")
    value_ops = [op for op in ops if op["op"] in VALUE_OPS]
    if qcfg and value_ops:
        emit("progress", fraction=0.12, note="Restoring full precision to edit values")
        model = dequantize_model(model)
        config.pop("quantization", None)
        config.pop("quantization_config", None)

    holder = layer_holder(model)
    order = layer_plan(len(holder.layers), ops)
    if order != list(range(len(holder.layers))):
        seen, new_layers = set(), []
        for i in order:
            layer = holder.layers[i]
            layer = copy.deepcopy(layer) if i in seen else layer
            if isinstance(i, Grown):
                zero_writers(layer)
            new_layers.append(layer)
            seen.add(int(i))
        holder.layers = new_layers
        for key in ("num_hidden_layers", "n_layer", "num_layers"):
            if key in config:
                config[key] = len(new_layers)
        if isinstance(config.get("text_config"), dict) and "num_hidden_layers" in config["text_config"]:
            config["text_config"]["num_hidden_layers"] = len(new_layers)

    edited = 0
    if value_ops:
        mx.random.seed(int(a.seed))
        params = tree_flatten(model.parameters())
        updates = []
        for i, (name, w) in enumerate(params):
            touched = [op for op in value_ops if matches(op, name)] if w.ndim >= 2 else []
            if not touched:
                continue
            dtype = w.dtype
            x = w.astype(mx.float32)
            for op in touched:
                kind = op["op"]
                if kind == "scale":
                    x = x * float(op.get("factor", 1.0))
                elif kind == "noise":
                    x = x + mx.random.normal(x.shape) * float(op.get("std", 0.01)) * mx.sqrt(mx.var(x))
                elif kind == "prune":
                    s = min(0.99, max(0.0, float(op.get("sparsity", 0.1))))
                    flat = mx.sort(mx.abs(x).reshape(-1))
                    x = mx.where(mx.abs(x) >= flat[int(s * (flat.size - 1))], x, 0)
                elif kind == "clip":
                    k = float(op.get("sigma", 4.0))
                    mu, sd = mx.mean(x), mx.sqrt(mx.var(x))
                    x = mx.clip(x, mu - k * sd, mu + k * sd)
            updates.append((name, x.astype(dtype)))
            edited += 1
            if i % 20 == 0:
                emit("progress", fraction=0.15 + 0.4 * (i + 1) / len(params), note=f"Editing {name}")
        model.update(tree_unflatten(updates))

    if qcfg and value_ops:
        emit("progress", fraction=0.6, note=f"Re-quantizing to {qcfg.get('bits', 4)}-bit")
        model, config = quantize_model(model, config, qcfg.get("group_size", 64), qcfg.get("bits", 4))
    for op in ops:
        if op["op"] == "set_meta":
            config[op["key"]] = op["value"]
    emit("progress", fraction=0.7, note="Writing model")
    save(a.out, a.model, model, tokenizer, config)
    total = sum(f.stat().st_size for f in Path(a.out).rglob("*") if f.is_file())
    emit("done", edited=edited, layers=len(order), bytes=total, widened=False)


def cmd_edit(a):
    ops = json.loads(a.ops)
    if not isinstance(ops, list) or not ops:
        fail("No operations given.")
    for op in ops:
        if op.get("op") not in VALUE_OPS | {"drop_layers", "dup_layers", "grow_layers", "set_meta"}:
            fail(f"Unknown operation: {op.get('op')}")
    if is_gguf(a.model):
        edit_gguf(a, ops)
    else:
        edit_mlx(a, ops)


def cmd_setmeta(a):
    import gguf
    reader = gguf.GGUFReader(a.model, "r+")
    field = reader.get_field(a.key)
    if field is None:
        fail(f"{a.key} is not present in this file.")
    if field.types[0] in (gguf.GGUFValueType.STRING, gguf.GGUFValueType.ARRAY):
        fail("Only numeric and boolean values can be changed in place.")
    old = field.contents()
    part = field.parts[field.data[0]]
    part[0] = type(old)(float(a.value)) if not isinstance(old, bool) else a.value.lower() in ("1", "true", "yes")
    emit("done", key=a.key, old=str(old), new=str(part[0]))


def cmd_layerscan(a):
    import mlx.core as mx
    from mlx_lm.models.base import create_attention_mask
    from mlx_lm.utils import load

    model, tokenizer = load(a.model)
    ids = tokenizer.encode(Path(a.calib).read_text(errors="ignore"))[: a.tokens]
    holder = layer_holder(model)
    h = holder.embed_tokens(mx.array([ids]))
    mask = create_attention_mask(h, None)
    scores = []
    for i, layer in enumerate(holder.layers):
        try:
            out = layer(h, mask, cache=None)
        except TypeError:
            out = layer(h, mask)
        out = out[0] if isinstance(out, tuple) else out
        a32, b32 = h.astype(mx.float32), out.astype(mx.float32)
        cos = (a32 * b32).sum(-1) / (mx.sqrt((a32 * a32).sum(-1)) * mx.sqrt((b32 * b32).sum(-1)) + 1e-6)
        scores.append(round(float(1 - cos.mean()), 5))
        h = out
        emit("progress", fraction=(i + 1) / len(holder.layers), note=f"Scanning block {i + 1} of {len(holder.layers)}")
    emit("layerscan", importance=scores)


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("stats"); s.add_argument("--model", required=True); s.set_defaults(fn=cmd_stats)
    g = sub.add_parser("grid"); g.add_argument("--model", required=True); g.add_argument("--tensor", required=True)
    g.add_argument("--size", type=int, default=40); g.set_defaults(fn=cmd_grid)
    e = sub.add_parser("edit"); e.add_argument("--model", required=True); e.add_argument("--out", required=True)
    e.add_argument("--ops", required=True); e.add_argument("--seed", default="7"); e.set_defaults(fn=cmd_edit)
    m = sub.add_parser("setmeta"); m.add_argument("--model", required=True); m.add_argument("--key", required=True)
    m.add_argument("--value", required=True); m.set_defaults(fn=cmd_setmeta)
    l = sub.add_parser("layerscan"); l.add_argument("--model", required=True); l.add_argument("--calib", required=True)
    l.add_argument("--tokens", type=int, default=192); l.set_defaults(fn=cmd_layerscan)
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
