"""Makes the stems model for Marquee DJ (DJ-10): Demucs htdemucs (MIT) as Core ML.

    python3.12 -m venv venv && venv/bin/pip install torch demucs coremltools soundfile
    venv/bin/python DJ/scripts/make-stems-model.py [--check file.flac]

Writes DJ/Models/HTDemucs.mlpackage, which the app bundles (git-ignored: it's made, not
written). Without it the app builds and runs, with stems unavailable.

Core ML has no complex numbers, so the model is htdemucs's network only: it takes one 7.8 s
segment of 44.1 kHz stereo (`mix`, 1×2×343980) and its spectrogram with the real and imaginary
parts as channels (`mag`, 1×4×2048×336), and returns the four stems' spectrograms (`spec`,
1×4×4×2048×336) and the time branch's output (`wave`, 1×4×2×343980). The app does the STFT, its
inverse and the overlapping segments itself (StemSeparator.swift), exactly as Demucs does.
Stems are in Demucs's order: drums, bass, other, vocals.

Weights are 16-bit (about 100 MB). 8-bit weights halve that but change the drums audibly
(they matched PyTorch to only 23 dB, against 57 dB at 16-bit), so they aren't used.
--check compares the model with PyTorch's htdemucs on a minute of a track, and writes a test
vector (DJ/Models/stems-check.bin) the engine's tests use to check the Swift side.
"""

import argparse
import sys
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
from coremltools.converters.mil import Builder as mb
from coremltools.converters.mil.frontend.torch import ops as ct_ops
from demucs.pretrained import get_model

# coremltools casts a traced shape value with int(x), which fails when the constant is a
# one-element array rather than a scalar; take the element.
_orig_cast = ct_ops._cast


def _cast(context, node, dtype, dtype_name):
    x = context[node.inputs[0]]
    if getattr(x, "val", None) is not None and np.ndim(x.val) > 0 and np.size(x.val) == 1:
        context.add(mb.const(val=dtype(np.asarray(x.val).reshape(())), name=node.name))
        return
    return _orig_cast(context, node, dtype, dtype_name)


ct_ops._cast = _cast


class Core(torch.nn.Module):
    """htdemucs.forward between the STFT and its inverse (demucs 4.0 htdemucs.py)."""

    def __init__(self, m):
        super().__init__()
        self.m = m

    def forward(self, mix, mag):
        m = self.m
        x = mag
        B, C, Fq, T = x.shape
        mean = x.mean(dim=(1, 2, 3), keepdim=True)
        std = x.std(dim=(1, 2, 3), keepdim=True)
        x = (x - mean) / (1e-5 + std)
        xt = mix
        meant = xt.mean(dim=(1, 2), keepdim=True)
        stdt = xt.std(dim=(1, 2), keepdim=True)
        xt = (xt - meant) / (1e-5 + stdt)
        saved, saved_t, lengths, lengths_t = [], [], [], []
        for idx, encode in enumerate(m.encoder):
            lengths.append(x.shape[-1])
            inject = None
            if idx < len(m.tencoder):
                lengths_t.append(xt.shape[-1])
                tenc = m.tencoder[idx]
                xt = tenc(xt)
                if not tenc.empty:
                    saved_t.append(xt)
                else:
                    inject = xt
            x = encode(x, inject)
            if idx == 0 and m.freq_emb is not None:
                frs = torch.arange(x.shape[-2])
                emb = m.freq_emb(frs).t()[None, :, :, None].expand_as(x)
                x = x + m.freq_emb_scale * emb
            saved.append(x)
        if m.crosstransformer:
            if m.bottom_channels:
                b, c, f, t = x.shape
                x = m.channel_upsampler(x.reshape(b, c, f * t))
                x = x.reshape(b, x.shape[1], f, t)
                xt = m.channel_upsampler_t(xt)
            x, xt = m.crosstransformer(x, xt)
            if m.bottom_channels:
                b, c, f, t = x.shape
                x = m.channel_downsampler(x.reshape(b, c, f * t))
                x = x.reshape(b, x.shape[1], f, t)
                xt = m.channel_downsampler_t(xt)
        for idx, decode in enumerate(m.decoder):
            skip = saved.pop(-1)
            x, pre = decode(x, skip, lengths.pop(-1))
            offset = m.depth - len(m.tdecoder)
            if idx >= offset:
                tdec = m.tdecoder[idx - offset]
                length_t = lengths_t.pop(-1)
                if tdec.empty:
                    pre = pre[:, :, 0]
                    xt, _ = tdec(pre, None, length_t)
                else:
                    skip = saved_t.pop(-1)
                    xt, _ = tdec(xt, skip, length_t)
        S = len(m.sources)
        x = x.view(B, S, -1, Fq, T) * std[:, None] + mean[:, None]
        xt = xt.view(B, S, -1, mix.shape[-1]) * stdt[:, None] + meant[:, None]
        return x, xt


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=str(Path(__file__).resolve().parent.parent / "Models"))
    ap.add_argument("--check", help="an audio file to compare the model with PyTorch on")
    a = ap.parse_args()
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)

    bag = get_model("htdemucs")
    m = bag.models[0] if hasattr(bag, "models") else bag
    m.eval()
    length = int(m.segment * m.samplerate)
    mix = torch.randn(1, 2, length) * 0.1
    mag = m._magnitude(m._spec(mix))
    core = Core(m).eval()
    traced = torch.jit.trace(core, (mix, mag), check_trace=False)
    ml = ct.convert(traced, inputs=[ct.TensorType(name="mix", shape=mix.shape), ct.TensorType(name="mag", shape=mag.shape)],
                    outputs=[ct.TensorType(name="spec"), ct.TensorType(name="wave")],
                    convert_to="mlprogram", minimum_deployment_target=ct.target.macOS15,
                    compute_precision=ct.precision.FLOAT16)
    ml.short_description = "Demucs htdemucs (MIT, Meta Platforms): drums, bass, other, vocals. The network only; see make-stems-model.py."
    path = out / "HTDemucs.mlpackage"
    ml.save(str(path))
    print(f"wrote {path}")

    if a.check:
        import soundfile as sf
        audio, sr = sf.read(a.check, dtype="float32", always_2d=True, frames=length, start=60 * 44100)
        assert sr == 44100, "use a 44.1 kHz file"
        mix = torch.from_numpy(audio.T.copy())[None, :2]
        mag = m._magnitude(m._spec(mix))
        with torch.no_grad():
            ref = m(mix)
        r = ct.models.MLModel(str(path), compute_units=ct.ComputeUnit.CPU_AND_GPU).predict({"mix": mix.numpy(), "mag": mag.numpy()})
        got = torch.from_numpy(r["wave"]) + m._ispec(m._mask(None, torch.from_numpy(r["spec"])), length)
        for i, s in enumerate(m.sources):
            e = got[0, i] - ref[0, i]
            print(f"{s}: matches PyTorch to {10 * np.log10(float((ref[0, i] ** 2).sum()) / max(1e-12, float((e ** 2).sum()))):.1f} dB")
        # The segment separated as a whole track, as Demucs's own separate command does it
        # (normalised, overlapping segments), which StemSeparator.separate must match.
        from demucs.apply import apply_model
        ref_mono = mix[0].mean(0)
        mu, sd = ref_mono.mean(), ref_mono.std()
        with torch.no_grad():
            track = apply_model(m, ((mix - mu) / (sd + 1e-8)), shifts=0, split=True, overlap=0.25, device="cpu")
        track = track * (sd + 1e-8) + mu
        # The test vector: the segment, its spectrogram input, the model's outputs, the stems
        # PyTorch makes from them and the whole-track separation, as little-endian float32.
        with open(out / "stems-check.bin", "wb") as f:
            for t in (mix, mag, torch.from_numpy(r["spec"]), torch.from_numpy(r["wave"]), got, track):
                f.write(np.ascontiguousarray(t.numpy(), dtype="<f4").tobytes())
        print(f"wrote {out / 'stems-check.bin'}")


if __name__ == "__main__":
    sys.exit(main())
