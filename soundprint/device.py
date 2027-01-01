"""Which processor the models run on: an NVIDIA GPU (PyTorch's CUDA build, Dockerfile), an AMD GPU
(its ROCm build, Dockerfile.rocm, which drives the GPU through torch.cuda too), an Intel GPU (its
XPU build, Dockerfile.intel), or the CPU.
"""

import logging
import time

log = logging.getLogger("soundprint")


def pick(torch, check=None):
    """The device to put models on ("cuda", "xpu:0", "cpu") and its name for the log."""
    if torch.cuda.is_available():
        return "cuda", f"GPU (ROCm {torch.version.hip})" if torch.version.hip else "GPU (CUDA)"
    xpu = getattr(torch, "xpu", None)
    if xpu is not None and xpu.is_available():
        # The largest first: a machine with an Arc card often has the CPU's own graphics as well.
        found = sorted(((xpu.get_device_properties(i), i) for i in range(xpu.device_count())),
                       key=lambda d: (-d[0].gpu_eu_count, d[1]))
        for props, i in found:
            try:
                (check or usable)(torch, f"xpu:{i}")
                return f"xpu:{i}", f"GPU (Intel {props.name})"
            except Exception as e:  # noqa: BLE001 — whatever is wrong with it, the CPU still works
                log.warning("not using %s: %s", props.name, str(e)[:300])
    return "cpu", "CPU"


def usable(torch, device):
    works(torch, device)
    faster(torch, device)


def works(torch, device):
    """Raises unless the device calculates what the CPU does. PyTorch lists Intel graphics it
    isn't made for (older than Arc) as available; they can fail, or answer wrongly, once used."""
    with torch.inference_mode():
        g = torch.Generator().manual_seed(1)
        x, k = torch.randn(2, 3, 32, 32, generator=g), torch.randn(8, 3, 3, 3, generator=g)
        w = torch.randn(64, 64, generator=g)

        def run(x, k, w):
            # Each step is compared: the norm hides a wrong scale in those before it.
            a = torch.nn.functional.conv2d(x, k, padding=1)
            b = a.reshape(2, -1, 64) @ w
            c = torch.nn.functional.gelu(torch.nn.functional.layer_norm(b, (64,)))
            return a, b, c, torch.nn.functional.scaled_dot_product_attention(c, c, c)

        want = run(x, k, w)
        got = run(*(t.to(device).half() for t in (x, k, w)))
        off = [float((g.float().cpu() - v).abs().max() / v.abs().max()) for g, v in zip(got, want)]
        if not all(o < 0.02 for o in off):  # NaN fails too
            raise RuntimeError(f"its results are wrong (off by {', '.join(f'{o:.1%}' for o in off)})")


def faster(torch, device, timed=None):
    """Raises unless the device beats the CPU at the models' main work. Intel's math library has no
    fast code for graphics older than Arc: a UHD 770 is right, but over 100 times slower than the
    processor it's part of."""
    timed = timed or matmul_seconds
    gpu, cpu = timed(torch, device), timed(torch, "cpu")
    if gpu >= cpu:
        raise RuntimeError(f"it's slower than the CPU ({gpu * 1000:.1f} ms for what takes the CPU {cpu * 1000:.1f} ms)")


def matmul_seconds(torch, device):
    """The best of three matrix products, in the precision the models use there."""
    with torch.inference_mode():
        x = torch.randn(1024, 1024, generator=torch.Generator().manual_seed(1)).to(device)
        if device != "cpu":
            x = x.half()
        best = float("inf")
        for i in range(4):
            start = time.perf_counter()
            (x @ x)[0, 0].item()  # reading a number waits for the GPU to finish
            if i:  # the first also compiles the GPU's code
                best = min(best, time.perf_counter() - start)
        return best
