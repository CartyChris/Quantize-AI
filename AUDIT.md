# Auditing this repository

This code was written by an AI coding assistant (Claude, by Anthropic) under the owner's direction, with two helper agents. One wrote the coding exam, the other the preference trainer. The rest of this page lets an independent reviewer, human or AI, check that nothing was hidden, broken on purpose or overstated.

## 1. What is here, and what is not

- **Here:** all Swift sources (`Sources/`), the Python sidecars (`Resources/qai_*.py`), the NVIDIA kit (`Resources/nvidia`), the Metal shaders (`Resources/Scenes.metal`), the coding exam, build scripts, the vendored llama.cpp converter and gguf-py (`Resources/llama`, MIT, with its LICENSE), test logs (`docs/evidence`), and `MANIFEST.sha256` (the SHA-256 of every file in this commit).
- **Not here:** compiled binaries. `Resources/bin` (llama.cpp tools and uv) is rebuilt by `scripts/build_engines.sh`, and generated files (shader library, scene thumbnails, app icon) are made by `scripts/build_app.sh`. The release DMG contains them, with the hashes below.

| File in the 1.6.1 app (as signed) | SHA-256 | Origin |
|---|---|---|
| llama-quantize | 53397070772e308385ebab7e3cf0bacb86cdfcd1efb93deaa4287354f939beaf | llama.cpp build 11541, commit ce8c04021 (Unsloth's tree), Metal, static |
| llama-server | 1f0fdb0aad4b71f293a947a33e111a67f4f4c6bbdf34c98a55f3f3a876cadc80 | same |
| llama-imatrix | 73665f38dbe02c6493150999257af88cbaa16531a084ee58341803513fc6c01c | same |
| llama-perplexity | 6acd065ba564f4767c59d25760d9380bb1591dc56a214e98418a28f8aa5939cd | same |
| uv | d436bd5164aa13cd30ce892cfa7b9ec3e4bb0a6a40fb742f45856cf8ad5df734 | Astral uv 0.11.24, official release |

A rebuild from source will not be byte-identical, because builds embed paths and timestamps. Compare behaviour (`--version`, the tests below) rather than bytes.

## 2. Verify the release

```bash
shasum -a 256 Quantize-AI-1.6.1.dmg                       # compare with the release notes
hdiutil verify Quantize-AI-1.6.1.dmg
codesign --verify --deep --strict "/Volumes/Quantize AI/Quantize AI.app"
shasum -a 256 -c MANIFEST.sha256                           # every source file matches this commit
```

## 3. Re-run the evidence

| Claim | Command |
|---|---|
| Exam is valid (references pass, stubs fail) | `python3 scripts/validate_exam.py` → `VALID 36/36` |
| ORPO/DPO loss formulas | `python3 Resources/qai_prefs.py --self-test` → `SELF-TEST PASSED` |
| Code Gym before/after | `swift build -c release --product qai` then `.build/release/qai gym <mlx-model> --brain ./B --out ./O --teacher claudeCode --rounds 3 --tasks 32` |
| Exam only, with an adapter | `.build/release/qai gym <model> --exam-only [--adapter <dir>] --dump` |
| Memory plan for a model | `.build/release/qai trainplan <model> --budget 20` |
| Import coding tasks with tests | `.build/release/qai importcode google-research-datasets/mbpp --brain ./B --limit 50` |
| Weight-space programming | `.build/release/qai wsp <mlx-model> --ai claudeCode --rounds 3 --goal "..."` |
| Asking about weights | `.build/release/qai explain <model> "What does neuron 4159 in block 21 do?" --ai claudeCode` |
| Searching weights (1.6.0) | `.build/release/qai search <model> "layer:3 mlp"`, or add `--ai codex` to let an AI search and cite |
| NVIDIA training script, rehearsed on a Mac | `.build/release/qai nvidia rehearse --name t --base <owner/model> --data <folder with train.jsonl and valid.jsonl>` |
| Trace warnings, partial credit, resuming, incomplete files, error explanations | `.build/release/qai selftest` (every line PASS) |
| A stopped run keeps its finished steps (1.7.0) | `.build/release/qai run <model.gguf> --out ./o --steps Q8_0,Q5_K_M,Q4_K_M`, kill it after the first step, run it again: finished steps print `[kept]`. `--fresh` makes them all again |
| Behaviour voting on the exam | `.build/release/qai gym <model> --exam-only --vote 6` |
| MCP over HTTP | `.build/release/qai mcp https://…/mcp -- <tool> '{json args}'` |
| Scene flicker (steady motion scores low) | `.build/release/qai scenes ./out --only clouds --motion 40 [--rescale]` |
| Scene GPU cost | `.build/release/qai scenes ./out` (prints GPU ms per scene) |

The logs in `docs/evidence` are unedited apart from replacing local folder paths with `<project>` and `~`. Three files from 1.5.0 (`weight-program-run3-codex.log`, `weight-program-run4-claude.log`, `ask-weights-claude.log`) are excerpts of the console output, because the full logs were not kept. The negative results are kept on purpose: `code-gym-run1-lr1e-4.log` shows a configuration mistake (learning rate too high) and `code-gym-run2.log` and `code-gym-run3-mbpp.log` show no improvement. Run 3 also revealed duplicated answers in the training set, fixed in this commit, so its round 2 trained on 667 answers where 374 were distinct.

## 4. What to look at closely

- **Code execution:** `CodeCheck.run` in `Sources/QuantizeCore/Util.swift` runs model-written code under `sandbox-exec`, with no network, no writes outside a temporary folder, no reads from the home folder, and no spawning of other programs.
- **Outside programs:** MCP tool servers (`Sources/QuantizeCore/MCP.swift`) run with the user's permissions. Each tool call asks first by default. Their environment variables are stored in the Keychain.
- **SSH:** `NvidiaHost` in `Sources/QuantizeCore/NvidiaKit.swift` runs the system `ssh` and `scp` against a host you type in, in batch mode, so it never asks for or sees a password or key. The host, run name and model name are checked against strict patterns before they reach a command. `kit.sh` binds servers to 127.0.0.1 on that machine.
- **Weight search:** `Resources/qai_search.py` reads weight files and never runs model code. What an AI receives is built in `WeightSearch.line` (`Sources/QuantizeCore/WeightSearch.swift`): names, token strings and scores, with no score for numeric matches and no raw values.
- **Network:** the app contacts only the AI providers you configure, the NVIDIA machine you enter, Hugging Face (search, model and dataset downloads when you ask), and localhost model servers it starts. There is no telemetry.
- **What a repeated run keeps:** `Sources/QuantizeCore/RunCache.swift` decides. Beside the finished steps, `.quantize-cache.json` holds a key for each (model fingerprint, recipe, importance-matrix text, engine) and the size and time of its file. Any difference means the step is made again. The fingerprint reads 64 KB from the start, middle and end of each weight file plus its size and time, so an edit that changes none of those would be missed.
- **Data on disk:** settings in `UserDefaults` (`ai.quantize.app`), API keys in the Keychain, models and the Brain in `~/Quantize AI Models`, and the activity log and chats in `~/Library/Application Support/QuantizeAI`.
- **Training guard rails:** the exam is never trained on (`CodeGym.run`), teacher tasks too similar to the exam are dropped, and rounds are kept only if the exam improves. Weight programs are kept only if goal tests improve and control tests stay within 10 points.
- **Weight edits on 4-bit models:** an edited matrix is stored in 16-bit instead of being re-quantized (`qai_wsp.py` `set_weight`), because re-quantizing smeared single-value edits across their 64-value group.

## 5. Known limitations

- Code Gym did not improve a 0.5B student in any of three tested set-ups. Larger students were not tested on this Mac, and the memory planner's figures for 7B–27B models are estimates.
- The engines in the 1.6.1 download were compiled on an M4 and use instructions older chips lack. On GitHub's M1 Mac, `llama-perplexity` and `llama-server` stopped with an illegal instruction on every quantized GGUF. `build_engines.sh` now builds for every Apple silicon chip, so this goes away with the next release build.
<<<<<<< HEAD
=======
- On a 1024-point-wide screen, the right edge of Weight Lab, Compare and Discover still loses about 30 points. Wider windows are fine.
>>>>>>> claude/upgrade-1.7.0
- Carrying on a fine-tune (1.7.0) reloads the last saved LoRA weights, not the optimizer's state, so the first iterations after it can wobble. It covers plain fine-tuning, not Code Gym, campaigns or coaching.
- The ± beside a fidelity result counts sampling error only, on neighbouring tokens that are not fully independent. Treat it as a lower bound.
- Not notarized. Claude Code and Codex are reached through their own CLIs, and the Anthropic API path and many providers were not exercised in these tests.
- Weight-space programming was demonstrated on one goal with 10 to 12 tests per run.
- Nothing in the NVIDIA kit has run on a real NVIDIA GPU: not the Docker build, 4-bit loading, vLLM or TensorRT-LLM. Its script logic was tested on a Mac with stand-ins for SSH, Docker and the GPU, and the training script with a tiny model on the CPU or Apple GPU.
- Answers about weights are an AI's reading of real measurements. The app checks that citations point to real measurements, not that the interpretation is right.
- Weight search: topic results are often weak. In one test, switching off the top neuron for "Paris" raised the word instead of lowering it. GGUF files have no activation search, mixture-of-experts models have no neuron search, and large models are untested.
