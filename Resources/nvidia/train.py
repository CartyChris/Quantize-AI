#!/usr/bin/env python3
"""Quantize AI — LoRA / QLoRA fine-tuning with PyTorch.

The same file runs in two places:
  on an NVIDIA GPU   4-bit QLoRA through bitsandbytes, FlashAttention kernels through PyTorch's SDPA (or the flash-attn package)
  on a Mac           --rehearse: your real data, template, masking, training, saving and merging, on a tiny throwaway model,
                     so mistakes in the data or script show up before a GPU is rented. It says nothing about speed or quality.

Data: train.jsonl and valid.jsonl, one {"messages": [{"role": ..., "content": ...}, ...]} per line.
Lines on stdout that start with "QAI " carry one JSON object each.
"""
import argparse
import gc
import json
import math
import os
import sys
from pathlib import Path


def emit(event, **kw):
    print("QAI " + json.dumps({"event": event, **kw}), flush=True)


def fail(message):
    emit("error", message=message)
    sys.exit(2)


def env(name, default):
    return os.environ.get(name) or default


def load_rows(path):
    rows = []
    for n, line in enumerate(Path(path).read_text().splitlines(), 1):
        if not line.strip():
            continue
        try:
            m = json.loads(line)["messages"]
            assert m and m[-1]["role"] == "assistant" and all(isinstance(x["content"], str) for x in m)
        except Exception:
            fail(f"{Path(path).name} line {n} is not a chat example ending with an assistant message.")
        rows.append(m)
    return rows or fail(f"{Path(path).name} is empty.")


def encode(tok, messages, limit):
    """Token ids plus labels that only score the final answer."""
    def ids(msgs, gen):
        if tok.chat_template:
            out = tok.apply_chat_template(msgs, add_generation_prompt=gen, tokenize=True)
            return list(out["input_ids"] if hasattr(out, "keys") else out)
        text = "\n\n".join(f"{m['role']}: {m['content']}" for m in msgs) + ("\n\nassistant: " if gen else tok.eos_token or "")
        return tok(text)["input_ids"]
    prompt, full = ids(messages[:-1], True), ids(messages, False)
    cut = 0
    while cut < min(len(prompt), len(full)) and prompt[cut] == full[cut]:
        cut += 1
    labels = [-100] * cut + full[cut:]
    return {"input_ids": full[:limit], "labels": labels[:limit]}


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--data", default="/kit/data")
    p.add_argument("--out", default="/kit/out")
    p.add_argument("--base", default=env("BASE_MODEL", ""))
    p.add_argument("--max-seq", type=int, default=int(env("MAX_SEQ", "2048")))
    p.add_argument("--rehearse", action="store_true")
    a = p.parse_args()

    try:
        import torch
        from peft import LoraConfig, PeftModel, get_peft_model, prepare_model_for_kbit_training
        from transformers import AutoModelForCausalLM, AutoTokenizer, Trainer, TrainerCallback, TrainingArguments
    except ImportError as exc:
        fail(f"This Python is missing {exc.name}. The script needs torch, transformers, peft and accelerate.")

    cuda = torch.cuda.is_available()
    if not cuda and not a.rehearse:
        fail("PyTorch cannot see an NVIDIA GPU here. Run this in the kit's container on a machine with one, or use --rehearse.")
    emit("log", message=f"torch {torch.__version__}, " + (f"CUDA {torch.version.cuda}, {torch.cuda.device_count()}x {torch.cuda.get_device_name(0)}" if cuda else "no CUDA: rehearsing"))

    import shutil
    Path(a.out).mkdir(parents=True, exist_ok=True)
    free = shutil.disk_usage(a.out).free / 1e9
    if free < (0.5 if a.rehearse else 20):
        fail(f"Only {free:.1f} GB of disk is free. " + ("The rehearsal needs about 0.5 GB." if a.rehearse else "Training keeps the model, the adapter and a merged copy, so free at least 20 GB (more for models above 7B)."))
    limit = a.max_seq
    tok = AutoTokenizer.from_pretrained(a.base)
    if tok.pad_token_id is None:
        tok.pad_token = tok.eos_token
    train = [encode(tok, m, limit) for m in load_rows(Path(a.data) / "train.jsonl")]
    valid = [encode(tok, m, limit) for m in load_rows(Path(a.data) / "valid.jsonl")]
    cut = sum(len(r["input_ids"]) >= limit for r in train)
    kept = [r for r in train if any(x != -100 for x in r["labels"])]
    valid = [r for r in valid if any(x != -100 for x in r["labels"])]
    if not kept or not valid:
        fail(f"No example leaves room for its answer within {limit} tokens. Raise the sequence length.")
    emit("log", message=f"{len(kept)} training and {len(valid)} held-out examples; {cut} reach the {limit}-token limit, {len(train) - len(kept)} dropped because the answer would not fit")

    four_bit = cuda and env("LOAD_4BIT", "1") == "1"
    dtype = (torch.bfloat16 if torch.cuda.is_bf16_supported() else torch.float16) if cuda else torch.float32
    attention = "flash_attention_2" if cuda and env("FLASH_ATTN", "0") == "1" else "sdpa"
    base = a.base
    if a.rehearse:
        from transformers import Qwen2Config, Qwen2ForCausalLM
        torch.manual_seed(0)
        base = str(Path(a.out) / "tiny-base")
        tiny = Qwen2ForCausalLM(Qwen2Config(vocab_size=len(tok), hidden_size=64, intermediate_size=128, num_hidden_layers=2, num_attention_heads=4, num_key_value_heads=2))
        tiny.save_pretrained(base)
        tok.save_pretrained(base)

    def load(**kw):
        return AutoModelForCausalLM.from_pretrained(base, dtype=dtype, **kw)

    if four_bit:
        from transformers import BitsAndBytesConfig
        model = load(attn_implementation=attention, device_map={"": int(env("LOCAL_RANK", "0"))}, quantization_config=BitsAndBytesConfig(
            load_in_4bit=True, bnb_4bit_quant_type="nf4", bnb_4bit_use_double_quant=True, bnb_4bit_compute_dtype=dtype))
        model = prepare_model_for_kbit_training(model)
    else:
        model = load(attn_implementation=attention)
        model.enable_input_require_grads()
    model.config.use_cache = False
    model = get_peft_model(model, LoraConfig(r=int(env("LORA_RANK", "16")), lora_alpha=2 * int(env("LORA_RANK", "16")), lora_dropout=0.05, target_modules="all-linear", task_type="CAUSAL_LM"))

    def collate(batch):
        n = max(len(b["input_ids"]) for b in batch)
        pad = lambda xs, v: torch.tensor([x + [v] * (n - len(x)) for x in xs])
        ids = [b["input_ids"] for b in batch]
        return {"input_ids": pad(ids, tok.pad_token_id), "attention_mask": pad([[1] * len(x) for x in ids], 0), "labels": pad([b["labels"] for b in batch], -100)}

    class Report(TrainerCallback):
        def on_log(self, args, state, control, logs=None, **kw):
            if logs and "loss" in logs:
                emit("train", step=state.global_step, of=state.max_steps, loss=round(float(logs["loss"]), 4))

    out = Path(a.out)
    trainer = Trainer(
        model=model, train_dataset=kept, eval_dataset=valid, data_collator=collate, callbacks=[Report()],
        args=TrainingArguments(
            output_dir=str(out / "checkpoints"), num_train_epochs=float(env("EPOCHS", "3")), max_steps=6 if a.rehearse else -1,
            per_device_train_batch_size=int(env("BATCH", "2")), per_device_eval_batch_size=1, gradient_accumulation_steps=1 if a.rehearse else int(env("GRAD_ACCUM", "4")),
            learning_rate=float(env("LR", "1e-4")), lr_scheduler_type="cosine", warmup_steps=0 if a.rehearse else 5, logging_steps=1 if a.rehearse else 5,
            save_strategy="no", report_to=[], gradient_checkpointing=cuda, gradient_checkpointing_kwargs={"use_reentrant": False},
            bf16=dtype == torch.bfloat16, fp16=dtype == torch.float16, remove_unused_columns=False, label_names=["labels"], seed=7))
    before = trainer.evaluate()["eval_loss"]
    emit("val", when="before", loss=round(before, 4))
    trainer.train()
    after = trainer.evaluate()["eval_loss"]
    emit("val", when="after", loss=round(after, 4))
    if not math.isfinite(after):
        fail("Training diverged (the held-out loss is not a number). Lower the learning rate.")
    adapter = out / "adapter"
    trainer.model.save_pretrained(adapter)
    tok.save_pretrained(adapter)

    # Serving engines want plain weights, so fold the adapter into a full-precision copy of the base.
    emit("log", message="Merging the adapter into the base model")
    del trainer, model
    gc.collect()
    if cuda:
        torch.cuda.empty_cache()
    merged = PeftModel.from_pretrained(load(device_map="cpu"), adapter).merge_and_unload()
    merged.save_pretrained(out / "merged")
    tok.save_pretrained(out / "merged")
    emit("done", rehearsal=a.rehearse, loss_before=round(before, 4), loss_after=round(after, 4), better=after < before, adapter=str(adapter), merged=str(out / "merged"))


if __name__ == "__main__":
    main()
