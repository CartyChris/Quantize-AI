# Changelog

## 1.7.0

Runs that survive being interrupted, faster steps, and results that say how sure they are. Nothing is removed, and models, chats, settings and training data open as before.

- **Stopped runs carry on.** Every finished step is remembered beside its file. Stop a run, crash, or quit halfway, and the next run keeps the steps that are done and makes only the rest. The start screen offers to pick up a run that was cut off. A step is kept only when the model, the recipe, the calibration text and the file itself are unchanged. "Start Over" makes everything again, and the whole behaviour can be switched off in Options.
- **Failed steps can be retried on their own,** and the reason is given in plain words (out of memory, disk full, incomplete download, unknown architecture) above the engine's own message.
- **When the GPU can't run a model,** measurements and probes move to the processor instead of being left out.
- **Less waiting when a run is repeated.** The same three-step ladder took 67 seconds the second time and now takes 0.2, because nothing has to be made again. An MLX step is also written and measured in one process instead of two, which saved 6 to 20% on a 0.5B model. The first GGUF run takes as long as before.
- **Results show their margin of error.** "Same top token" and KL divergence carry a ±, and the recommendation says when a smaller step is too close to call. Options → Detail measures on more text to narrow it.
- **Incomplete downloads are caught when you attach them:** a GGUF or Safetensors file that is cut short, or a model with a part missing.
- **The Mac stays awake while a task runs** (the display can still turn off). Settings has a switch.
- **Fine-tuning can continue.** A run that was stopped, failed or cut off by a crash offers "Continue from Iteration N" from its last checkpoint. Runs cut off by a crash are no longer shown as running for ever.
- **While a ladder runs** you see overall progress, the step number and a rough time left.
- **Fixed: a half-finished importance matrix or F16 conversion could be used.** Stopping a run while either was being written left a partial file that the next run took for a complete one. The importance matrix was also reused for a different model with the same name.
- **Fixed: code checks with Homebrew's or python.org's Python.** Every attempt failed there, because that Python starts a second program and the sandbox refuses it.
- **Fixed: GGUF on Macs older than the M4.** The engines were compiled for the M4 only, and on an M1 they stopped as soon as they ran a quantized model. They are now built for every Apple silicon Mac (this needs a new build of the engines: `scripts/build_engines.sh`).
- **Fixed: screens cut off in smaller windows.** The sidebar slid off one edge and the right side off the other, and settings in Train were squeezed to one letter per line.
- **Fixed: building from source.** The app builds with Xcode 16 as well as 26, `build_engines.sh` no longer stops at a llama.cpp commit that has disappeared, and `build_app.sh` no longer quits without a word when nothing needed compiling.
- **Command line:** `qai run` keeps finished steps too. `--fresh` makes them all again and `--chunks N` sets how much text is measured. `qai selftest` has more checks.
- **Every change is now built and checked on a Mac by GitHub** (`.github/workflows/ci.yml`).
- **The Windows and Linux app joins the main code.** The desktop app that lived on the `cross-platform` branch (all screens, chat, weight search, the 3D backgrounds, and llama.cpp bundled with Vulkan) is now in `desktop/` and `Sources/Server`, built and tested by GitHub on both systems (`.github/workflows/desktop.yml`). It offers what it had there; the new 1.7.0 screens are on the Mac first.

## 1.6.1

Three small fixes. Nothing is added or removed, and nothing about your models or settings changes.

- **A crashed model server no longer keeps a processor core busy.** Once the server's log closed, the app kept re-reading it: 2.96 CPU-seconds in 3 idle seconds before, 0.01 after.
- **Weight search** averages each large matrix once per search instead of several times. A word search on SmolLM2-135M went from about 0.47 s to 0.38 s, with the same results.
- **Deleting a chat** no longer re-reads every saved chat (checked for correctness, not timed).

## 1.6.0

Search a model's weights.

- **Weight Lab > Search.** One box over tensor names, numbers in the weights, the vocabulary, neurons linked to a topic, and neurons that fire on a sentence.
- **Ask my AI.** An AI of your choice turns a question into searches and answers by citing results. It is sent tensor names, token strings and scores, never weights, and citations of results that don't exist are removed.
- Also `qai search <model> <query>`.
- **Limits.** Weights hold statistical associations, not records, so topic searches are often weak and are labelled so. No activation search for GGUF files, and no neuron search for mixture-of-experts models.

## 1.5.2

Two chat fixes. Nothing about your models or settings changes.

- **Fixed: long chats stopped answering.** Once a chat outgrew the model's context window, every new message failed with "HTTP 400". With window sliding on, the oldest turns are now left out and the message is sent again.
- **Fixed: words shown after Stop could be lost.** A few words arriving as you pressed Stop could appear on screen without being saved.

## 1.5.1

Faster, and fixes a chat bug. Nothing about your models or settings changes.

- **Chat keeps up with fast models.** A streaming reply is redrawn about 25 times a second instead of once per token. In a test at 250 tokens a second, a 1,000-token reply took 4.2 s to show instead of 22.6 s (the stream itself takes 4.0 s), with a tenth of the processor time. The gain is smaller with slower models and shorter replies.
- **Fixed: stopping a reply and asking again.** The stopped reply could mark the new one as finished while it was still being written.
- **Saving chats:** finishing a reply updates that one chat instead of re-reading every saved chat. A crash mid-save can no longer leave half a file.
- **Mixture-of-experts conversion** frees the original model before loading the converted one. Peak memory on a 135M test model fell from 776 MB to 538 MB, with identical output files.
- **Viewing a slice of weights** reads only the tensor being shown instead of loading the whole model.
- **Tool output:** splitting output into lines no longer rescans what it has already seen. One 4 MB line went from 0.485 s to 0.006 s.
- **GGUF files:** reading a header skips vocabulary text it was going to throw away.

Chat was tested with a stand-in model server ([log](docs/evidence/chat-1.5.1.log)). The NVIDIA part has still not run on a real NVIDIA GPU.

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
