# Changelog

## Unreleased

In the source, not yet in a downloadable build.

- **Chat:** a streaming reply is redrawn about 25 times a second instead of once per token. Each redraw re-reads the whole reply, so long answers used to get slower as they grew.
- **Chat history:** finishing a reply updates that one chat instead of re-reading every saved chat from disk. Chats are now saved atomically, so a crash mid-save cannot leave half a file.
- **Tool output:** splitting output into lines no longer rescans what it has already seen. One 4 MB line went from 0.485 s to 0.006 s, and 60,000 log lines from 0.053 s to 0.007 s, with identical results on 3,000 random inputs.
- **GGUF files:** reading a header skips vocabulary text it was going to throw away.

The chat changes compile and were reviewed, but have not been timed or watched in the running app.

## 1.5.0
- **Ask about a model's weights** (Weight Lab → Ask About These Weights): pick any connected AI and ask what a neuron, block or tensor does. It answers by measuring: reading neurons as words against a random-direction baseline, finding what text excites them, and switching parts off next to random controls. Every claim cites a measurement, and the app checks the citations itself. GGUF models support the weight readings only; switching parts off needs an MLX or Safetensors model.
- **Findings carry over:** what was measured while asking is passed on when you then program the weights, and you can choose the AI for each.
- **NVIDIA screen:** prepares CUDA work on the Mac and runs it on your own Linux GPU machine over SSH: QLoRA with PyTorch and bitsandbytes (FlashAttention kernels through PyTorch, the flash-attn package optional), then serving with vLLM or TensorRT-LLM in Docker. You can also save the kit as a folder. "Rehearse Here" runs the real training script on the Mac with a tiny stand-in model. **Not yet run on a real NVIDIA GPU.**
- **Claude Code fix:** the app no longer loads all of your Claude plugins, skills and tool servers into every request, which could fail with "Prompt is too long".
- **Command line:** `qai explain` and `qai nvidia`. `qai selftest` now also checks citation checking and the NVIDIA input checks (18 checks).

## 1.4.2
- **Models only Ollama can run:** when a GGUF is also stored in Ollama and the built-in engine can't load it (for example one part of a split model under a single-file name), Chat, Compare and the local AI use Ollama's server on this Mac instead. The file is matched to Ollama's copy by its blob, so nothing is copied. If Ollama isn't running, the app says so.
- **Memory comes back at once:** unloading such a model asks Ollama to free it right away, instead of after its idle timeout.
- **Qwen4 thinking levels:** Qwen4 models served this way get a low thinking level by default, or none when thinking is off, so replies don't take minutes.
- **Self-test:** `qai selftest` checks how a file is matched to its Ollama name.

## 1.4.1
- **Cloud Sea, no more choppy clouds:** distant clouds no longer show comb-like stripes. Ray samples now grow with distance, detail finer than the sampling fades out, the sampling noise changes every frame, and frames are averaged over time while following the camera and the clouds' drift.
- **Cloud Sea horizon:** removed the hard line and the blocky glow under the sun.
- **No pop on quality changes:** when the app changes its drawing resolution, Cloud Sea, Aurora Fjord and Event Horizon carry their picture over instead of jumping.
- **Other scenes:** removed grey smudges in the galaxy (bad pixels spread by the glow), the hard edge at the city's horizon, sharp glassy peaks in the fjord, and speckle around the black hole.
- **`scripts/update_app.sh`** updates the copy in Applications from a local build, keeping a backup and any local additions to its engine folder.
- **AUDIT.md:** the engine hashes now match the signed files inside the app. The earlier table listed them before signing.

## 1.4.0
- **Brain tab fix:** the Knowledge and Notes tabs no longer blank the whole window. Their intro text was forced to its full height, and SwiftUI measures minimum sizes at near-zero width, so the text claimed thousands of points and pushed everything off screen.
- **Finer coding scores:** the exam now also reports the share of individual hidden tests passed, using `ast` to run each top-level assert on its own. The round gate accepts more problems solved, or an equal count plus at least 3 more points of hidden tests passed. It never accepts fewer problems solved.
- **Behaviour voting ("Pick Code by What It Does"):** several samples run on the same example inputs, and the answer whose behaviour most samples share wins. It's available in Chat (Best of 4 or 8) and on the exam (`qai gym --exam-only --vote 6`).
- **Training data stays in the student's own voice:** when the student solved anything itself, teacher and reference answers are capped at a set share of the training set (default 50%).
- **Weight-space programming strength sweep:** the AI chooses what to edit, and the harness also tries the edit at half and 1.5× strength and keeps the best.
- **Tracing:** every AI, local-model and tool call is a span. Activity → Traces shows a tree per run, with local warnings for circular steps, empty answers, lost context, error cascades and runaway depth. `qai selftest` checks each warning with a positive and a negative case.
- **MCP over HTTP:** handles the streamable transport with session IDs and SSE replies, alongside local stdio servers.

## 1.3.0
- **Code Gym**, a verified coding training loop:
  - The teacher writes exercises with hidden tests, and they are validated: the reference must pass and an empty stub must fail.
  - The student tries each exercise several times, and every attempt is executed.
  - Correct answers and verified teacher answers become LoRA training data, with optional ORPO/DPO preference training.
  - A held-out exam of 36 original problems, plus problems the teacher writes once, gates every round.
  - Difficulty adapts to the student's pass rate.
  - Coding datasets with tests (MBPP, HumanEval-style) can be imported without a teacher.
  - A memory planner shrinks batch size and length to fit, and makes a 4-bit (QLoRA) training copy when a model is too large.
- **Weight-space programming** in the Weight Lab: from a plain-English goal, the AI writes tests, reads a weight and activation dossier and small weight windows, then writes direct edits to neurons, heads, rows, columns, single values or token output rows. Every edit is measured and kept only if it helps.
- **No cut-offs:** chat continues without a limit by default, and the context slides when full. Context presets go up to 1M tokens. API replies hit by a length limit are resumed (OpenAI-compatible and Anthropic), and Claude Code's output cap is raised to 64K.
- **Chat code check:** optionally runs the Python in a reply and sends crashes back to the model to fix, at most twice.
- **Fixes:** the default LoRA learning rate for coding training is now 2e-5 (1e-4 damaged a small model); Windows line endings in imported data are normalized; exercises the student keeps missing no longer pile up duplicate answers in the training set; and an empty API reply now falls back to the reasoning text.

## 1.2.0
- Eight procedural Metal 3D scenes with a GPU-time governor, centred empty states, MCP tool servers for the agent, a persistent activity log, and a 38% idle CPU drain fixed.

## 1.1.0
- Teacher training, the Brain, evaluations, sparse-active models, growing models, a larger chat context, and the agent with activity box.
