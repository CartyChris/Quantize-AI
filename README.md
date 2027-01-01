# Quantize AI

A native macOS app (SwiftUI, Apple silicon, macOS 14+) for shrinking, testing, training and directly editing local language models. It is built around llama.cpp and Apple MLX, and any AI you connect (Claude Code, Codex, an API or a local model) can plan the work and operate the app.

<img width="1800" height="1100" alt="image" src="https://github.com/user-attachments/assets/07221fa6-0c49-4d61-a6b0-d423f8b4078c" />


## What it does

| Area | What you get |
|---|---|
| **Quantize** | Attach a GGUF file or an MLX/Safetensors folder. The app walks it down a ladder of sizes (Q8 → Q2, or MLX 8/6/4/3-bit), measures what each step keeps (KL divergence, same-top-token rate, perplexity, capability probes), and recommends the step that fits your Mac. Every result shows its margin of error, and a stopped or repeated run keeps the steps that are already finished. |
| **Chat & Compare** | Run any local model, with a local OpenAI-compatible endpoint. Replies have no length cap: they continue until the model finishes, and the context window slides instead of stopping. Optionally the Python in a reply is run in a sandbox and sent back to the model when it crashes. |
| **Train → Code Gym** | Verified coding practice. A teacher AI writes exercises with hidden tests, the student attempts them, and every attempt is executed. Correct answers, plus teacher answers that also pass the tests, become LoRA fine-tuning data. Optional ORPO/DPO preference training. A held-out exam decides whether each round is kept. |
| **Train → other methods** | Plain fine-tuning on golden traces (one that was stopped or cut off can continue from its last checkpoint), self-improving campaigns, and prompt coaching (works for GGUF too). |
| **Weight Lab** | 3D view of every tensor, statistics, and direct edits: scale, prune, clip, drop/duplicate/grow blocks, sparse-active (mixture-of-experts) conversion, and merging specialists. |
| **Weight Lab → Program the Weights** | Weight-space programming: from a plain-English goal, your AI writes behaviour tests, reads a dossier of the model's weights and contrasting activations, and writes direct edits to neurons, heads, rows or single values. No gradient descent and no training data. Each edit is measured, and kept only if the tests improve while control behaviour holds. |
| **Weight Lab → Ask About These Weights** | Ask any connected AI what a neuron, block or tensor does. It answers from measurements on the model (words a neuron pushes toward, text that excites it, what changes when it's switched off, all against random controls), and the app checks that each citation matches a real measurement. |
| **Weight Lab → Search** | One search box over a model's tensor names, weight values, vocabulary, topic-linked neurons and neurons that fire on a sentence. Your AI can run the searches and cite results; it is sent names, words and scores, never weights. Matches are statistical associations, and weak ones are labelled. |
| **NVIDIA** | For CUDA-only software a Mac can't run: PyTorch + bitsandbytes QLoRA, vLLM and TensorRT-LLM in Docker, on your own Linux GPU machine over SSH or as a saved kit. The training script can be rehearsed on the Mac first. **Not yet run on a real NVIDIA GPU**; see [the kit's README](Resources/nvidia/README.md). |
| **Brain, Discover, Agent** | A local knowledge and training-data store, Hugging Face search and download, and an agent (⌘K) with about 30 app tools plus any MCP tool servers you add. |
| **Looks** | Eight procedural Metal 3D backgrounds, themes, light and dark mode, an optional pet. |

## Measured results (and what did not work)

These numbers come from the logs in [`docs/evidence`](docs/evidence) and can be reproduced with the commands in [AUDIT.md](AUDIT.md). The student in every row is Qwen2.5-Coder-0.5B-Instruct (4-bit) on this Mac (Apple M4 Pro, 24 GB). The exam has 60 held-out problems: 36 built in, 24 written by Claude, never trained on.

| What | Problems solved | Hidden tests passed |
|---|---|---|
| Plain answers (greedy) | 4 / 60 (6.7%) | 27.0% |
| **Behaviour voting, 6 samples (no training)** | **5 / 60 (8.3%)** | **29.3%** |
| Code Gym, Claude's exercises, 3 rounds | 2–3 / 60 every round, all rejected by the gate | — |
| Code Gym, 374 MBPP problems, learning rate 2e-5 | 2–4 / 60, rejected | — |
| Code Gym, 374 MBPP problems, learning rate 1e-5 | 2 / 60, rejected | 27.5% |

- **Fine-tuning did not improve this 0.5B student** in any of five configurations. The gate kept the original model each time, so no worse model was ever saved. Larger students (1.5B and up) were not tested here. The first configuration's learning rate (1e-4) was too high and damaged the model; the default is now gentler.
- **Behaviour voting gave a modest real gain** with no training: one more problem solved and 2.3 more points of hidden tests passed. It's available in Chat as "Pick Code by What It Does".
- **Weight-space programming** (goal: "stop starting replies with filler like 'Certainly!'") went 70% → 80% in the first run and 60% → 70% in the second, with control tests unchanged both times (tests are rewritten each run). In run 2 the winning edit came from the new strength sweep: Claude's own strength changed nothing, and 1.5× of it worked.
- **More weight-programming runs (1.5.0)**, same goal, on a copy of the student with 22 of its 24 blocks: Claude went 30% → 60% (10 tests) and Codex 17% → 25% (12 tests, so one more test passed), with control tests unchanged.
- **Asking about weights:** asked about one neuron, Claude found it holds back the word "par": switching it off raised that word's chance from about 0.006% to 0.34% on one prompt, far beyond the random controls, and had almost no effect on most other prompts ([log](docs/evidence/ask-weights-claude.log)).
- **No cut-offs:** against a server capped at 40 tokens per reply, the API path kept continuing and returned 2,175 words.
- **Self-tests:** `qai selftest` checks the trace warnings (each with a positive and a negative case) and the partial-credit grader. `scripts/validate_exam.py` prints `VALID 36/36`.

<img width="1800" height="1100" alt="image" src="https://github.com/user-attachments/assets/add45ce5-949c-498c-bbbe-63702cc49d6f" />


## Requirements and build

- Apple silicon Mac, macOS 14 or later, Xcode command-line tools (Swift 5.10+, `xcrun metal`).
- Python with `mlx-lm` for MLX features. The app can install a private copy with the bundled `uv`.

```bash
scripts/build_engines.sh          # builds llama.cpp tools from source into Resources/bin, fetches uv
scripts/build_app.sh --dmg        # compiles shaders and the app, signs ad hoc, writes dist/Quantize-AI-1.7.0.dmg
```

The Windows and Linux app is in [`desktop/`](desktop) (an Electron window on the same engine, `swift build --product qai-server`); `.github/workflows/desktop.yml` shows the whole build.

The release DMG is ad-hoc signed, not notarized. On first launch, right-click the app and choose Open.

## Notes

- Training on another provider's output can be limited by that provider's terms. Check yours before publishing a model trained with a commercial teacher.
- The built-in exam is original. Imported datasets (MBPP, HumanEval…) are downloaded only when you import them, under their own licences. Training on HumanEval makes HumanEval scores meaningless.
- Weight-space programming in this app is an independent implementation inspired by published descriptions of the idea; it does not include anyone else's code or models.
- See [ACKNOWLEDGEMENTS](Resources/ACKNOWLEDGEMENTS.md) for third-party components (llama.cpp/gguf-py, MLX, uv).
