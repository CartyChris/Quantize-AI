# Acknowledgements

- llama.cpp / ggml and gguf-py (MIT): quantization, importance matrices, perplexity, serving, GGUF conversion. Built from the source tree shipped with Unsloth Studio (unslothai/llama.cpp b11541).
- mlx and mlx-lm by Apple (MIT): MLX quantization, LoRA training and serving. Installed on demand.
- uv by Astral (MIT / Apache-2.0): installs the optional private Python runtime.
- Methods: MoEfication (Zhang et al., 2022), LLaMA Pro block expansion (Wu et al., 2024), ShortGPT block influence (Men et al., 2024), hidden-state routing as in mergekit (clown-car mixtures), YaRN. Implementations here are original.
- Unsloth Studio was studied for feature parity. No Unsloth Studio code (AGPL-3.0) is included.
- Pip, the optional pet, is redrawn from the author's own distill-pets-ai-studio icon.

## Code Gym (verified coding training)

- The 36-problem coding exam in `coding_exam.json` was written for Quantize AI and is not taken from any benchmark.
- The training loop follows published methods, implemented from scratch: rejection-sampling fine-tuning and expert iteration (training on a model's own verified answers, as in STaR, Zelikman et al. 2022), ORPO (Hong et al. 2024) and DPO (Rafailov et al. 2023).
- Coding datasets such as MBPP and HumanEval are not bundled. They are downloaded from Hugging Face only when you import them, under their own licences.
