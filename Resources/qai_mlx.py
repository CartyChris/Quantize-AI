#!/usr/bin/env python3
"""Quantize AI — MLX sidecar.

Drives mlx-lm (MIT, Apple) for the app: quantize a model to one ladder step, and
measure how faithfully a quantized step reproduces the reference model.
Every machine-readable line on stdout starts with "QAI " followed by one JSON object.
"""
import argparse
import json
import os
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
    if a.done_note:  # the files are complete from here on: a stop while measuring must not cost them
        note = Path(a.done_note)
        tmp = note.with_name(note.name + ".tmp")
        tmp.write_text(json.dumps({"key": a.done_key, "bpw": bpw}))
        os.replace(tmp, note)
    emit("done", bpw=bpw, bytes=total)

    if a.calib and a.ref_in:
        # Measured here because Python and MLX are already running. The finished files are read back from disk, so what is
        # measured is what was saved. A failure here costs only the measurement: the app then measures on its own.
        import gc

        import mlx.core as mx

        del model
        gc.collect()
        mx.clear_cache()
        try:
            t0 = time.time()
            r = evaluate(a.dst, a.calib, a.seqs, a.seq_len, a.ref_in, None, lambda f: emit("checking", fraction=f))
            emit("metrics", seconds=time.time() - t0, **r)
        except Exception as exc:
            emit("log", message=f"Could not measure this step while writing it ({type(exc).__name__}: {exc}).")


def evaluate(model_path, calib, seqs, seq_len, ref_in, ref_out, progress):
    """Next-token predictions on the calibration text, compared with saved reference predictions when there are any."""
    import mlx.core as mx
    import numpy as np
    from mlx_lm.utils import load

    model, tokenizer = load(model_path)
    text = Path(calib).read_text(errors="ignore")
    ids = tokenizer.encode(text)
    L = seq_len
    n = min(seqs, len(ids) // L)
    if n < 1:
        raise ValueError("Calibration text is too short for evaluation.")
    data = np.array(ids[: n * L], dtype=np.int32).reshape(n, L)

    # Mapped, not loaded: for a 150,000-word vocabulary these predictions are hundreds of megabytes.
    ref = np.load(ref_in, mmap_mode="r") if ref_in else None
    if ref is not None and (ref.shape[0] < n or ref.shape[1] != L - 1):
        ref = None
    out = None
    nll_sum, count, agree = 0.0, 0, 0
    klds = []
    t0 = time.time()
    for i in range(n):
        x = mx.array(data[i : i + 1])
        logits = model(x)[:, :-1, :].astype(mx.float32)
        logp = logits - mx.logsumexp(logits, axis=-1, keepdims=True)
        lp = logp[0]
        tgt = mx.array(data[i, 1:])[:, None]
        nll = -mx.take_along_axis(lp, tgt, axis=-1).sum()
        # The comparison runs where the model runs. Copying every prediction out and comparing it in NumPy took longer than making it.
        if ref is not None and ref.shape[2] == lp.shape[1]:
            r = mx.array(np.asarray(ref[i])).astype(mx.float32)
            kl = (mx.exp(r) * (r - lp)).sum(axis=-1)
            same = (mx.argmax(r, axis=-1) == mx.argmax(lp, axis=-1)).sum()
            mx.eval(nll, kl, same)
            klds.append(np.array(kl))
            agree += int(same.item())
        nll_sum += float(nll.item())
        count += L - 1
        if ref_out:
            half = np.array(lp.astype(mx.float16))
            if out is None:
                out = np.lib.format.open_memmap(ref_out, mode="w+", dtype=np.float16, shape=(n, *half.shape))
            out[i] = half
        progress((i + 1) / n)
    elapsed = max(1e-6, time.time() - t0)
    if out is not None:
        out.flush()
    result = {"ppl": float(np.exp(nll_sum / count)), "tokens": count, "tokens_per_sec": count / elapsed}
    if klds:
        k = np.concatenate(klds).astype(np.float64)
        p = agree / count
        result["kld"] = max(0.0, float(k.mean()))
        result["kld_margin"] = float(k.std() / np.sqrt(len(k)))
        result["top1"] = 100.0 * p
        result["top1_margin"] = float(100.0 * np.sqrt(p * (1 - p) / count))
    return result


def cmd_eval(a):
    emit("metrics", **evaluate(a.model, a.calib, a.seqs, a.seq_len, a.ref_in, a.ref_out, lambda f: emit("progress", fraction=f, note="Measuring fidelity")))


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
    q.add_argument("--calib", help="with --ref-in: also measure the result, in this process")
    q.add_argument("--ref-in")
    q.add_argument("--done-note", help="file written once the quantized folder is complete")
    q.add_argument("--done-key", default="", help="what --done-note says the folder is for")
    q.add_argument("--seqs", type=int, default=6)
    q.add_argument("--seq-len", type=int, default=128)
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
