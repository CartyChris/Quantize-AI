#!/usr/bin/env python3
"""Quantize AI — MLX sidecar.

Drives mlx-lm (MIT, Apple) for the app: quantize a model to one ladder step, and
measure how faithfully a quantized step reproduces the reference model.
Every machine-readable line on stdout starts with "QAI " followed by one JSON object.
"""
import argparse
import json
import sys
import time
from pathlib import Path


def emit(event, **kw):
    print("QAI " + json.dumps({"event": event, **kw}), flush=True)


def fail(message):
    emit("error", message=message)
    sys.exit(2)


def cmd_quantize(a):
    from mlx_lm.utils import compute_bits_per_weight, dequantize_model, load, quantize_model, save

    spec = json.loads(a.spec)
    bits = int(spec.get("bits") or 4)
    group = int(spec.get("group_size") or 64)
    recipe = spec.get("recipe")
    overrides = spec.get("overrides") or []
    mode = "affine"

    emit("progress", fraction=0.04, note="Loading weights")
    model, tokenizer, config = load(a.src, return_config=True, lazy=True)

    if "quantization" in config or "quantization_config" in config:
        emit("progress", fraction=0.10, note="Restoring full precision before re-quantizing")
        model = dequantize_model(model)
        config.pop("quantization", None)
        config.pop("quantization_config", None)

    base_pred = None
    if recipe:
        from mlx_lm.convert import mixed_quant_predicate_builder

        try:
            base_pred = mixed_quant_predicate_builder(recipe, model, group)
        except Exception as exc:  # architecture without the expected layer names
            emit("log", message=f"Mixed recipe {recipe} unavailable for this architecture ({exc}); using uniform {bits}-bit.")
            base_pred = None

    def predicate(path, module, *_):
        for o in overrides:
            if o.get("pattern") and o["pattern"] in path:
                b = int(float(o.get("bits", bits)))
                if b >= 16:
                    return False
                return {"group_size": group, "bits": b, "mode": mode}
        if base_pred is not None:
            try:
                return base_pred(path, module)
            except TypeError:
                return base_pred(path, module, config)
        return True

    emit("progress", fraction=0.16, note=f"Quantizing to {spec.get('label', str(bits) + '-bit')}")
    use_pred = predicate if (overrides or base_pred is not None) else None
    model, config = quantize_model(model, config, group, bits, mode=mode, quant_predicate=use_pred)
    bpw = float(compute_bits_per_weight(model))

    emit("progress", fraction=0.22, note="Writing quantized weights")
    save(a.dst, a.src, model, tokenizer, config)
    total = sum(f.stat().st_size for f in Path(a.dst).rglob("*") if f.is_file())
    emit("done", bpw=bpw, bytes=total)


def cmd_eval(a):
    import mlx.core as mx
    import numpy as np
    from mlx_lm.utils import load

    model, tokenizer = load(a.model)
    text = Path(a.calib).read_text(errors="ignore")
    ids = tokenizer.encode(text)
    L = a.seq_len
    n = min(a.seqs, len(ids) // L)
    if n < 1:
        fail("Calibration text is too short for evaluation.")
    data = np.array(ids[: n * L], dtype=np.int32).reshape(n, L)

    ref = np.load(a.ref_in) if a.ref_in else None
    if ref is not None and (ref.shape[0] < n or ref.shape[1] != L - 1):
        ref = None
    ref_out = []
    nll_sum, count, kld_sum, agree = 0.0, 0, 0.0, 0
    t0 = time.time()
    for i in range(n):
        x = mx.array(data[i : i + 1])
        logits = model(x)[:, :-1, :].astype(mx.float32)
        logp = logits - mx.logsumexp(logits, axis=-1, keepdims=True)
        lp = np.array(logp[0])
        tgt = data[i, 1:]
        nll_sum += float(-lp[np.arange(L - 1), tgt].sum())
        count += L - 1
        if ref is not None and ref.shape[2] == lp.shape[1]:
            r = ref[i].astype(np.float32)
            kld_sum += float((np.exp(r) * (r - lp)).sum())
            agree += int((r.argmax(-1) == lp.argmax(-1)).sum())
        if a.ref_out:
            ref_out.append(lp.astype(np.float16))
        emit("progress", fraction=(i + 1) / n, note=f"Evaluating chunk {i + 1}/{n}")
    elapsed = max(1e-6, time.time() - t0)
    if a.ref_out:
        np.save(a.ref_out, np.stack(ref_out))
    result = {"ppl": float(np.exp(nll_sum / count)), "tokens": count, "tokens_per_sec": count / elapsed}
    if ref is not None:
        result["kld"] = max(0.0, kld_sum / count)
        result["top1"] = 100.0 * agree / count
    emit("metrics", **result)


def cmd_check(_):
    import importlib.util as u

    import mlx_lm

    emit("runtime", mlx_lm=mlx_lm.__version__, torch=bool(u.find_spec("torch")), python=sys.version.split()[0])


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="cmd", required=True)
    q = sub.add_parser("quantize")
    q.add_argument("--src", required=True)
    q.add_argument("--dst", required=True)
    q.add_argument("--spec", required=True)
    q.set_defaults(fn=cmd_quantize)
    e = sub.add_parser("eval")
    e.add_argument("--model", required=True)
    e.add_argument("--calib", required=True)
    e.add_argument("--ref-in")
    e.add_argument("--ref-out")
    e.add_argument("--seqs", type=int, default=6)
    e.add_argument("--seq-len", type=int, default=128)
    e.set_defaults(fn=cmd_eval)
    c = sub.add_parser("check")
    c.set_defaults(fn=cmd_check)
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
