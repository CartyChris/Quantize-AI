# Quantize AI

A native macOS app (SwiftUI, Apple silicon, macOS 14+) for shrinking, testing, training and directly editing local language models. It is built around llama.cpp and Apple MLX, and any AI you connect (Claude Code, Codex, an API or a local model) can plan the work and operate the app.

## What it does

| Area | What you get |
|---|---|
| **Quantize** | Attach a GGUF file or an MLX/Safetensors folder. The app walks it down a ladder of sizes (Q8 → Q2, or MLX 8/6/4/3-bit), measures what each step keeps (KL divergence, same-top-token rate, perplexity, capability probes), and recommends the step that fits your Mac. |
| **Chat & Compare** | Run any local model, with a local OpenAI-compatible endpoint. Replies have no length cap: they continue until the model finishes, and the context window slides instead of stopping. Optionally the Python in a reply is run in a sandbox and sent back to the model when it crashes. |
| **Train → Code Gym** | Verified coding practice. A teacher AI writes exercises with hidden tests, the student attempts them, and every attempt is executed. Correct answers, plus teacher answers that also pass the tests, become LoRA fine-tuning data. Optional ORPO/DPO preference training. A held-out exam decides whether each round is kept. |
| **Train → other methods** | Plain fine-tuning on golden traces, self-improving campaigns, and prompt coaching (works for GGUF too). |
| **Weight Lab** | 3D view of every tensor, statistics, and direct edits: scale, prune, clip, drop/duplicate/grow blocks, sparse-active (mixture-of-experts) conversion, and merging specialists. |
| **Weight Lab → Program the Weights** | Weight-space programming: from a plain-English goal, your AI writes behaviour tests, reads a dossier of the model's weights and contrasting activations, and writes direct edits to neurons, heads, rows or single values. No gradient descent and no training data. Each edit is measured, and kept only if the tests improve while control behaviour holds. |
| **Brain, Discover, Agent** | A local knowledge and training-data store, Hugging Face search and download, and an agent (⌘K) with about 30 app tools plus any MCP tool servers you add. |
| **Looks** | Eight procedural Metal 3D backgrounds, themes, light and dark mode, an optional pet. |

## Measured results (and what did not work)

These numbers come from the logs in [`docs/evidence`](docs/evidence) and are reproducible with the commands in [AUDIT.md](AUDIT.md).

- **Code Gym on a 0.5B model (Qwen2.5-Coder-0.5B-Instruct, 4-bit), teacher Claude: no improvement.** Held-out exam (36 built-in + 24 teacher-written problems): 6.7% before. Five rounds in two runs used 45–374 verified answers each: teacher-written exercises, then 374 MBPP problems where the student solved 81 itself. Every round's exam scored between 0% and 6.7%, never above the starting point, so the exam gate kept the original model each time. The first configuration used a learning rate 10× too high for mlx-lm's LoRA scale and damaged the model (0/60). That was fixed: the default is now 2e-5 and training answers are compacted to one sentence plus code. Larger students (1.5B+) were not tested.
- **Weight-space programming on the same 0.5B model:** goal "stop starting replies with filler like 'Certainly!'". The goal tests went from 70% to 80% with control tests unchanged (50% → 50%). Of the 3 programs, 1 was kept: it scaled the output rows of the filler tokens to 0.2. This is a modest, real result on a small test set.
- **No cut-offs:** against a server capped at 40 tokens per reply, the API path kept continuing and returned 2,175 words. It stops if the model starts repeating itself.
- **Coding exam integrity:** `scripts/validate_exam.py` checks that every reference solution passes and an empty stub fails, and prints `VALID 36/36`.
- **Earlier versions** (see CHANGELOG): a 0.5B student went from 4/30 to 30/30 on unseen *synthetic* pipeline tasks (an easy, narrow distribution), the 3D scenes cost 0.4–4.4 ms of GPU per frame on an M4 Pro, and a 6-of-8 sparse conversion of a 135M model raised perplexity from 19.6 to 39.8.

## Requirements and build

- Apple silicon Mac, macOS 14 or later, Xcode command-line tools (Swift 5.10+, `xcrun metal`).
- Python with `mlx-lm` for MLX features. The app can install a private copy with the bundled `uv`.

```bash
scripts/build_engines.sh          # builds llama.cpp tools from source into Resources/bin, fetches uv
scripts/build_app.sh --dmg        # compiles shaders and the app, signs ad hoc, writes dist/Quantize-AI-1.3.0.dmg
```

The release DMG is ad-hoc signed, not notarized. On first launch, right-click the app and choose Open.

## Notes

- Training on another provider's output can be limited by that provider's terms. Check yours before publishing a model trained with a commercial teacher.
- The built-in exam is original. Imported datasets (MBPP, HumanEval…) are downloaded only when you import them, under their own licences. Training on HumanEval makes HumanEval scores meaningless.
- Weight-space programming in this app is an independent implementation inspired by published descriptions of the idea; it does not include anyone else's code or models.
- See [ACKNOWLEDGEMENTS](Resources/ACKNOWLEDGEMENTS.md) for third-party components (llama.cpp/gguf-py, MLX, uv).
