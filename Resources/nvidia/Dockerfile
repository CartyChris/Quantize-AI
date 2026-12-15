# Training image. CUDA 12.6 runs on older data-centre drivers too; versions match the ones the script was rehearsed with.
# FlashAttention kernels are already inside PyTorch (SDPA). FLASH_ATTN=1 also compiles the separate flash-attn package, which is slow
# and needs the -devel base image; kit.sh picks it for you.
ARG BASE_IMAGE=pytorch/pytorch:2.10.0-cuda12.6-cudnn9-runtime
FROM ${BASE_IMAGE}
ARG FLASH_ATTN=0
RUN pip install --no-cache-dir transformers==5.5.4 peft==0.18.1 accelerate==1.14.0 bitsandbytes==0.50.1 safetensors==0.8.0 sentencepiece
RUN if [ "$FLASH_ATTN" = "1" ]; then pip install --no-cache-dir ninja packaging && pip install --no-cache-dir --no-build-isolation flash-attn==2.8.3.post2; fi
COPY train.py /kit/train.py
WORKDIR /kit
ENTRYPOINT ["python", "/kit/train.py"]
