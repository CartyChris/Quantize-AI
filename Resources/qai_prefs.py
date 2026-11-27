#!/usr/bin/env python3
"""Quantize AI — preference fine-tuning (ORPO or DPO) of a local LLM with LoRA on Apple MLX.

Uses mlx-lm's own pieces (load, linear_to_lora_layers, save_config) so the adapter it writes
(adapters.safetensors + adapter_config.json) is read by `mlx_lm.load(model, adapter_path=...)`
and `mlx_lm.fuse` exactly like one written by `mlx_lm.lora`. Progress is reported as JSON lines
prefixed with "QAI " (same as qai_train.py), so the app never depends on console formatting.

Data: DIR/train.jsonl (and optional DIR/valid.jsonl), one {"prompt", "chosen", "rejected"} per line.

`--self-test` checks the loss formulas and the prompt-mask / truncation logic with pure Python
(no MLX import), so it runs anywhere.
"""
import argparse
import json
import math
import random
import sys
from pathlib import Path


def emit(event, **kw):
    print("\nQAI " + json.dumps({"event": event, **kw}), flush=True)


# ---------------------------------------------------------------------------
# Pure-Python reference formulas (used by --self-test; the MLX versions below mirror them).
# ---------------------------------------------------------------------------

LOGP_MAX = -1e-6  # a mean log-prob of exactly 0 would make log(1 - p) infinite


def log1mexp(x):
    """log(1 - exp(x)) for x < 0, stable at both ends (Maechler 2012)."""
    x = min(x, LOGP_MAX)
    if x > -math.log(2.0):
        return math.log(-math.expm1(x))
    return math.log1p(-math.exp(x))


def softplus(z):
    """log(1 + exp(z)) without overflow; -log(sigmoid(z)) == softplus(-z)."""
    return max(z, 0.0) + math.log1p(math.exp(-abs(z)))


def log_odds(mean_logp):
    x = min(mean_logp, LOGP_MAX)
    return x - log1mexp(x)


def orpo_loss_py(mean_lp_chosen, mean_lp_rejected, beta):
    """NLL(chosen, length-normalised) + beta * -log sigmoid(log_odds(chosen) - log_odds(rejected))."""
    ratio = log_odds(mean_lp_chosen) - log_odds(mean_lp_rejected)
    return -mean_lp_chosen + beta * softplus(-ratio), ratio


def dpo_loss_py(pc, rc, pr, rr, beta):
    """-log sigmoid(beta * ((pc - rc) - (pr - rr))) with summed response log-probs."""
    margin = beta * ((pc - rc) - (pr - rr))
    return softplus(-margin), margin


def fit_to_length(ids, offset, max_seq):
    """Truncate a token sequence to max_seq, keeping at least one response token.

    `offset` is the index of the first response token. Returns (ids, offset).
    """
    if len(ids) <= max_seq:
        return ids, offset
    if offset < max_seq - 1:
        return ids[:max_seq], offset
    # Prompt alone fills the window: keep the tail of the prompt and the head of the response.
    keep_prompt = max(1, max_seq // 2)
    prompt = ids[:offset][-keep_prompt:]
    resp = ids[offset:][: max_seq - len(prompt)]
    return prompt + resp, len(prompt)


def response_mask(offset, length, width):
    """Mask over the width-1 next-token targets: target t predicts ids[t+1], a response token when t+1 >= offset."""
    return [1 if (t + 1 >= offset and t + 1 < length) else 0 for t in range(width - 1)]


def self_test():
    ok = True

    def check(name, got, want, tol=1e-6):
        nonlocal ok
        good = math.isfinite(got) and abs(got - want) <= tol
        ok = ok and good
        print(f"{'PASS' if good else 'FAIL'} {name}: got {got:.8f} want {want:.8f}")

    # ORPO on hand-made numbers, checked against the naive formula.
    lc, lr, beta = -0.5, -1.5, 0.1
    naive_lo = lambda x: x - math.log(1.0 - math.exp(x))
    naive_ratio = naive_lo(lc) - naive_lo(lr)
    naive = -lc + beta * -math.log(1.0 / (1.0 + math.exp(-naive_ratio)))
    loss, ratio = orpo_loss_py(lc, lr, beta)
    check("orpo log_odds(-0.5)", log_odds(-0.5), 0.4327521, 1e-6)
    check("orpo ratio", ratio, naive_ratio)
    check("orpo loss vs naive", loss, naive)
    check("orpo loss hand value", loss, 0.5170859, 1e-6)
    # Numerically safe at the edges: p -> 1 (logp -> 0) and p -> 0.
    for x in (0.0, -1e-12, -1e-7, -50.0, -800.0):
        v, _ = orpo_loss_py(x, -1.0, beta)
        w, _ = orpo_loss_py(-1.0, x, beta)
        good = math.isfinite(v) and math.isfinite(w)
        ok = ok and good
        print(f"{'PASS' if good else 'FAIL'} orpo finite at logp={x}: {v:.4f} {w:.4f}")
    check("log1mexp small", log1mexp(-1e-3), math.log(1 - math.exp(-1e-3)), 1e-9)
    check("log1mexp large", log1mexp(-30.0), math.log1p(-math.exp(-30.0)), 1e-15)

    # DPO on hand-made numbers.
    loss, margin = dpo_loss_py(-10.0, -12.0, -15.0, -14.0, 0.1)
    check("dpo margin", margin, 0.3)
    check("dpo loss", loss, math.log(1.0 + math.exp(-0.3)))
    loss, margin = dpo_loss_py(-7.0, -7.0, -9.0, -9.0, 0.5)
    check("dpo loss at policy==ref is log 2", loss, math.log(2.0))
    check("softplus overflow-safe", softplus(1000.0), 1000.0)
    check("softplus underflow", softplus(-1000.0), 0.0)

    # Prompt mask and truncation.
    m = response_mask(offset=3, length=6, width=8)  # ids[3..5] are response, 6..7 padding
    good = m == [0, 0, 1, 1, 1, 0, 0]
    ok = ok and good
    print(f"{'PASS' if good else 'FAIL'} response_mask {m}")
    ids, off = fit_to_length(list(range(10)), 4, 6)
    good = ids == [0, 1, 2, 3, 4, 5] and off == 4
    ok = ok and good
    print(f"{'PASS' if good else 'FAIL'} truncate keeps prompt {ids} {off}")
    ids, off = fit_to_length(list(range(20)), 15, 8)
    good = len(ids) == 8 and off == 4 and ids[off:] == [15, 16, 17, 18] and ids[:off] == [11, 12, 13, 14]
    ok = ok and good
    print(f"{'PASS' if good else 'FAIL'} truncate long prompt {ids} {off}")

    print("SELF-TEST " + ("PASSED" if ok else "FAILED"))
    return 0 if ok else 1


# ---------------------------------------------------------------------------
# Data
# ---------------------------------------------------------------------------


def read_pairs(path):
    pairs = []
    with open(path, "r", encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            line = line.strip()
            if not line:
                continue
            row = json.loads(line)
            for k in ("prompt", "chosen", "rejected"):
                if not isinstance(row.get(k), str):
                    raise ValueError(f"{path}:{n}: missing string field '{k}'")
            pairs.append(row)
    return pairs


def _ids(out):
    if isinstance(out, dict) or hasattr(out, "keys"):
        out = out["input_ids"]
    out = list(out)
    if out and isinstance(out[0], (list, tuple)):
        out = list(out[0])
    return [int(t) for t in out]


def encode(tokenizer, prompt, response, max_seq, system=None):
    """Token ids for prompt+response through the chat template, and the index of the first response token."""
    if getattr(tokenizer, "chat_template", None):
        user = ([{"role": "system", "content": system}] if system else []) + [{"role": "user", "content": prompt}]
        head = _ids(tokenizer.apply_chat_template(user, add_generation_prompt=True, tokenize=True))
        full = _ids(tokenizer.apply_chat_template(user + [{"role": "assistant", "content": response}], tokenize=True))
    else:
        head = _ids(tokenizer.encode(prompt))
        full = _ids(tokenizer.encode(prompt + response))
        eos = getattr(tokenizer, "eos_token_id", None)
        if eos is not None and (not full or full[-1] != eos):
            full.append(int(eos))
    offset = len(head)
    if full[:offset] != head:  # template renders the prompt differently in context: use the common prefix
        offset = next((i for i, (a, b) in enumerate(zip(full, head)) if a != b), min(len(full), len(head)))
    if offset >= len(full):
        raise ValueError("a response encodes to zero tokens")
    return fit_to_length(full, offset, max_seq)


def encode_pairs(tokenizer, pairs, max_seq):
    out = []
    for p in pairs:
        c = encode(tokenizer, p["prompt"], p["chosen"], max_seq, p.get("system"))
        r = encode(tokenizer, p["prompt"], p["rejected"], max_seq, p.get("system"))
        out.append((c, r))
    return out


# ---------------------------------------------------------------------------
# Training (MLX imported lazily so --self-test needs nothing)
# ---------------------------------------------------------------------------


def run(args):
    import mlx.core as mx
    import mlx.nn as nn
    import mlx.optimizers as optim
    from mlx.utils import tree_flatten
    from mlx_lm import load
    from mlx_lm.tuner.utils import linear_to_lora_layers
    from mlx_lm.utils import save_config

    random.seed(args.seed)
    mx.random.seed(args.seed)

    data = Path(args.data)
    train_pairs = read_pairs(data / "train.jsonl")
    if not train_pairs:
        raise ValueError(f"{data / 'train.jsonl'} has no pairs")
    valid_pairs = read_pairs(data / "valid.jsonl") if (data / "valid.jsonl").exists() else []

    loaded = load(args.model)
    model, tokenizer = loaded[0], loaded[1]
    train = encode_pairs(tokenizer, train_pairs, args.max_seq)
    valid = encode_pairs(tokenizer, valid_pairs, args.max_seq)
    emit("data", train=len(train), valid=len(valid))

    def make_batch(items):
        """items: list of ((ids, off), (ids, off)). Rows 0..B-1 chosen, B..2B-1 rejected."""
        seqs = [c for c, _ in items] + [r for _, r in items]
        width = max(2, max(len(ids) for ids, _ in seqs))
        toks = [ids + [0] * (width - len(ids)) for ids, _ in seqs]
        mask = [response_mask(off, len(ids), width) for ids, off in seqs]
        return mx.array(toks), mx.array(mask, dtype=mx.float32)

    def seq_logps(model, toks, mask):
        """Summed and counted response-token log-probs per row."""
        inputs, targets = toks[:, :-1], toks[:, 1:]
        logits = model(inputs)
        tok_lp = -nn.losses.cross_entropy(logits, targets).astype(mx.float32)
        total = (tok_lp * mask).sum(axis=1)
        count = mx.maximum(mask.sum(axis=1), 1.0)
        return total, count

    def mx_softplus(z):
        return mx.logaddexp(mx.zeros_like(z), z)

    def mx_log1mexp(x):
        x = mx.minimum(x, LOGP_MAX)
        near = mx.log(-mx.expm1(mx.maximum(x, -math.log(2.0)))) if hasattr(mx, "expm1") else mx.log(-(mx.exp(mx.maximum(x, -math.log(2.0))) - 1.0))
        far = mx.log1p(-mx.exp(mx.minimum(x, -math.log(2.0))))
        return mx.where(x > -math.log(2.0), near, far)

    # DPO reference log-probs: the same model before LoRA is added, computed once.
    ref_train = ref_valid = None
    # LoRA: freeze the base, convert the last num_layers blocks; only lora_a/lora_b stay trainable.
    if args.num_layers > len(model.layers):
        raise ValueError(f"Requested to train {args.num_layers} layers but the model only has {len(model.layers)} layers.")
    lora_parameters = {"rank": args.rank, "dropout": 0.0, "scale": args.scale}
    model.freeze()
    linear_to_lora_layers(model, args.num_layers, lora_parameters)
    if args.resume_adapter_file:
        model.load_weights(args.resume_adapter_file, strict=False)
    # The reference is the starting policy: the base model, or the fine-tune being resumed (standard DPO uses the SFT model).
    if args.method == "dpo":
        def ref_all(encoded):
            out = []
            for c, r in encoded:
                toks, mask = make_batch([(c, r)])
                total, _ = seq_logps(model, toks, mask)
                mx.eval(total)
                v = total.tolist()
                out.append((float(v[0]), float(v[1])))
            return out

        model.eval()
        ref_train = ref_all(train)
        ref_valid = ref_all(valid)
        emit("reference", pairs=len(ref_train) + len(ref_valid))

    n_train = sum(v.size for _, v in tree_flatten(model.trainable_parameters()))
    if n_train == 0:
        raise ValueError("no trainable LoRA parameters (check --num-layers)")

    adapter_path = Path(args.adapter_path)
    adapter_path.mkdir(parents=True, exist_ok=True)
    adapter_file = adapter_path / "adapters.safetensors"
    config = {
        "model": args.model,
        "data": args.data,
        "adapter_path": str(adapter_path),
        "fine_tune_type": "lora",
        "num_layers": args.num_layers,
        "lora_parameters": lora_parameters,
        "batch_size": args.batch_size,
        "iters": args.iters,
        "learning_rate": args.learning_rate,
        "max_seq_length": args.max_seq,
        "seed": args.seed,
        "resume_adapter_file": args.resume_adapter_file,
        "train": True,
        "preference_method": args.method,
        "beta": args.beta,
    }
    save_config(dict(config), adapter_path / "adapter_config.json")
    emit("start", method=args.method, trainable=int(n_train), layers=len(model.layers))

    def loss_fn(model, toks, mask, ref):
        total, count = seq_logps(model, toks, mask)
        b = toks.shape[0] // 2
        if args.method == "orpo":
            mean = mx.minimum(total / count, LOGP_MAX)
            lo = mean - mx_log1mexp(mean)
            ratio = lo[:b] - lo[b:]
            nll = -mean[:b]
            loss = (nll + args.beta * mx_softplus(-ratio)).mean()
            margin = ratio
        else:
            margin = args.beta * ((total[:b] - ref[:b]) - (total[b:] - ref[b:]))
            loss = mx_softplus(-margin).mean()
        acc = (margin > 0).astype(mx.float32).mean()
        return loss, acc, margin.mean()

    loss_and_grad = nn.value_and_grad(model, loss_fn)
    optimizer = optim.AdamW(learning_rate=args.learning_rate)

    def batch_of(encoded, refs, idx):
        toks, mask = make_batch([encoded[i] for i in idx])
        if refs is None:
            ref = mx.zeros((toks.shape[0],), dtype=mx.float32)
        else:
            ref = mx.array([refs[i][0] for i in idx] + [refs[i][1] for i in idx], dtype=mx.float32)
        return toks, mask, ref

    def evaluate():
        model.eval()
        losses, accs, n = 0.0, 0.0, 0
        order = list(range(len(valid)))
        for s in range(0, min(len(order), 25 * args.batch_size), args.batch_size):
            idx = order[s : s + args.batch_size]
            loss, acc, _ = loss_fn(model, *batch_of(valid, ref_valid, idx))
            mx.eval(loss, acc)
            losses += loss.item() * len(idx)
            accs += acc.item() * len(idx)
            n += len(idx)
        model.train()
        return losses / max(n, 1), accs / max(n, 1)

    def save():
        mx.save_safetensors(str(adapter_file), dict(tree_flatten(model.trainable_parameters())))

    model.train()
    order, pos = [], 0
    run_loss = run_acc = run_margin = 0.0
    run_n = 0
    for it in range(1, args.iters + 1):
        if pos + args.batch_size > len(order):
            order = list(range(len(train)))
            random.shuffle(order)
            while len(order) < args.batch_size:
                order += order
            pos = 0
        idx = order[pos : pos + args.batch_size]
        pos += args.batch_size

        (loss, acc, margin), grad = loss_and_grad(model, *batch_of(train, ref_train, idx))
        optimizer.update(model, grad)
        mx.eval(model.parameters(), optimizer.state, loss, acc, margin)

        lv = loss.item()
        if not math.isfinite(lv):
            raise FloatingPointError(f"loss became {lv} at iteration {it}")
        run_loss += lv
        run_acc += acc.item()
        run_margin += margin.item()
        run_n += 1

        if it % 10 == 0 or it == args.iters:
            emit("loss", iter=it, loss=run_loss / run_n, reward_acc=run_acc / run_n, margin=run_margin / run_n,
                 peak=float(mx.get_peak_memory() / 1e9) if hasattr(mx, "get_peak_memory") else 0.0)
            run_loss = run_acc = run_margin = 0.0
            run_n = 0
        if valid and (it % 50 == 0 or it == args.iters):
            vl, va = evaluate()
            emit("val", iter=it, loss=vl, reward_acc=va)
        if it % 100 == 0:
            save()
            emit("checkpoint", iter=it, adapter=str(adapter_file))

    save()
    save_config(dict(config), adapter_path / "adapter_config.json")
    emit("done", adapter=str(adapter_path))


def parse_args(argv):
    p = argparse.ArgumentParser(description="ORPO / DPO preference fine-tuning with LoRA on MLX")
    p.add_argument("--self-test", action="store_true", help="check the loss formulas (no MLX needed) and exit")
    p.add_argument("--model")
    p.add_argument("--data", help="directory with train.jsonl and optional valid.jsonl")
    p.add_argument("--adapter-path")
    p.add_argument("--method", choices=["orpo", "dpo"], default="orpo")
    p.add_argument("--iters", type=int, default=200)
    p.add_argument("--learning-rate", type=float, default=1e-5)
    p.add_argument("--beta", type=float, default=0.1)
    p.add_argument("--num-layers", type=int, default=8)
    p.add_argument("--rank", type=int, default=8)
    p.add_argument("--scale", type=float, default=20.0, help="LoRA scale (mlx-lm default 20.0)")
    p.add_argument("--max-seq", type=int, default=1024)
    p.add_argument("--batch-size", type=int, default=1)
    p.add_argument("--resume-adapter-file")
    p.add_argument("--seed", type=int, default=0)
    args = p.parse_args(argv)
    if not args.self_test:
        missing = [f for f in ("model", "data", "adapter_path") if not getattr(args, f)]
        if missing:
            p.error("missing required: " + ", ".join("--" + m.replace("_", "-") for m in missing))
        if args.iters < 1 or args.batch_size < 1 or args.max_seq < 4 or args.rank < 1:
            p.error("--iters, --batch-size, --rank must be >= 1 and --max-seq >= 4")
    return args


def main(argv=None):
    args = parse_args(sys.argv[1:] if argv is None else argv)
    if args.self_test:
        return self_test()
    try:
        run(args)
        return 0
    except Exception as e:  # report every failure in the app's format
        emit("error", message=f"{type(e).__name__}: {e}")
        return 1


if __name__ == "__main__":
    sys.exit(main())
