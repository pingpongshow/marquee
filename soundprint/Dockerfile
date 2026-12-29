# Marquee Soundprint analysis sidecar (D56), for NVIDIA GPUs and the CPU.
# PyTorch's CUDA 13 build needs NVIDIA driver 580 or newer (with an older one it runs on the CPU).
# Not the pytorch/pytorch image: its Python is older than librosa needs. The wheel brings CUDA.
FROM python:3.13-slim-trixie
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg && rm -rf /var/lib/apt/lists/*
ARG CUDA=cu132
ARG TORCH=2.16.0
RUN pip install --no-cache-dir --index-url https://download.pytorch.org/whl/${CUDA} "torch==${TORCH}+${CUDA}"
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt \
 && python -c "import torch; assert torch.version.cuda, 'not a CUDA build of PyTorch'; print('torch', torch.__version__)"
COPY app.py device.py dj.py djpool.py idle.py speech.py traits.py ./
ENV HF_HOME=/models HF_HUB_DISABLE_TELEMETRY=1 PYTHONUNBUFFERED=1 NUMBA_CACHE_DIR=/tmp/numba MPLCONFIGDIR=/tmp/mpl
EXPOSE 32501
CMD ["uvicorn", "app:app", "--host", "127.0.0.1", "--port", "32501", "--workers", "1"]
