"""Marquee Soundprint analysis service (MUSIC-1, D56).

Runs next to the Marquee server on the same host and is only reachable from it
(127.0.0.1). It reads audio files (read-only mounts) and returns:

- a CLAP embedding (LAION larger_clap_general, 512-d, unit length) that captures how a
  track sounds; text prompts embed into the same space, which powers Muse. A second,
  music-trained CLAP (larger_clap_music) can be asked for instead, so the server can try it
  on the library before switching (MUSIC-1);
- tempo (BPM), musical key, and an energy estimate (librosa);
- traits: how happy, sad, tender, exciting, angry, danceable, sung, electronic, acoustic and
  ambient a track sounds, from AudioSet's classes (MIT/ast-finetuned-audioset, see traits.py);
- text embeddings of movie and show descriptions (BAAI/bge-base-en-v1.5, 768-d, unit
  length) for Muse for movies, recommendations and related items (USER-15, USER-16);
- the language a film's or episode's audio track is spoken in, for tracks whose file doesn't
  say (openai/whisper-base's language identification, see speech.py) (PLAY-19).

Nothing leaves the machine except the one-time model download from Hugging Face.

The models load on first use and unload after IDLE_UNLOAD_MINUTES (default 5) without
requests, so the GPU is free while nothing is being analysed. /health never loads them.
"""

import base64
import logging
import os
import subprocess
import threading
from concurrent.futures import ThreadPoolExecutor

import librosa
import numpy as np
import torch
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel
from transformers import (ASTFeatureExtractor, ASTForAudioClassification, AutoModel, AutoTokenizer,
                          ClapConfig, ClapModel, ClapProcessor, WhisperForConditionalGeneration, WhisperProcessor)

import dj as dj_analysis
from djpool import Retry, Workers
import speech
import traits as trait_classes
from idle import IdleModel, start_reaper


def env(name: str, default: str) -> str:
    """Reads SOUNDPRINT_<name>, falling back to the older SONIC_<name>."""
    return os.environ.get(f"SOUNDPRINT_{name}") or os.environ.get(f"SONIC_{name}") or default


MODEL_ID = env("MODEL", "laion/larger_clap_general")
MUSIC_MODEL_ID = env("MUSIC_MODEL", "laion/larger_clap_music")
# The sound models the server can ask for, by the name it uses.
MODELS = {"general": MODEL_ID, "music": MUSIC_MODEL_ID}
# Reported to the server as the analysis version: bumping the suffix re-analyses the library.
ANALYSIS_IDS = {k: f"{m}#2" for k, m in MODELS.items()}
ANALYSIS_ID = ANALYSIS_IDS["general"]
TRAITS_MODEL_ID = env("TRAITS_MODEL", "MIT/ast-finetuned-audioset-10-10-0.4593")
TRAITS_ID = f"{TRAITS_MODEL_ID}#1"
TRAITS_SR = 16_000  # AST's sample rate
SR = 48_000          # CLAP's sample rate
WINDOW = 10.0        # seconds per CLAP window
FFMPEG = os.environ.get("FFMPEG", "ffmpeg")
DOC_MODEL_ID = env("DOC_MODEL", "BAAI/bge-base-en-v1.5")
# A multilingual Whisper (not a ".en" one): base tells languages apart well, small better.
SPEECH_MODEL_ID = env("SPEECH_MODEL", "openai/whisper-base")
SPEECH_ID = f"{SPEECH_MODEL_ID}#4"  # 4: eight stretches, a majority vote
# The DJ analysis (DJ-2): dj.py's version plus the model that hears vocals.
DJ_ID = f"{dj_analysis.VERSION}+{TRAITS_MODEL_ID}"
DJ_VOCAL_WINDOWS = 36  # at most this many 10 s windows are heard for vocals (spread over the track)
# bge wants this instruction on short queries (not on the documents they search).
DOC_QUERY_PREFIX = "Represent this sentence for searching relevant passages: "

log = logging.getLogger("soundprint")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

# PyTorch's ROCm build (Dockerfile.rocm) drives AMD GPUs through torch.cuda too.
device = "cuda" if torch.cuda.is_available() else "cpu"
log.info("analysing on the %s", "CPU" if device == "cpu" else f"GPU (ROCm {torch.version.hip})" if torch.version.hip else "GPU (CUDA)")
IDLE_SECONDS = float(os.environ.get("IDLE_UNLOAD_MINUTES", "5")) * 60
# A processor (tokenizer and audio features) runs on the CPU and stays once loaded; the
# config gives the embedding size without loading the model.
processors = {"general": ClapProcessor.from_pretrained(MODEL_ID)}
processors_mu = threading.Lock()
CLAP_DIMS = int(ClapConfig.from_pretrained(MODEL_ID).projection_dim)
gpu_lock = threading.Lock()


def processor_for(name: str) -> ClapProcessor:
    with processors_mu:
        if name not in processors:
            processors[name] = ClapProcessor.from_pretrained(MODELS[name])
        return processors[name]


def clap_loader(model_id: str):
    def load():
        m = ClapModel.from_pretrained(model_id).to(device).eval()
        return m.half() if device == "cuda" else m
    return load


claps = {k: IdleModel(f"{m} on {device}", clap_loader(m), IDLE_SECONDS) for k, m in MODELS.items()}
clap = claps["general"]


def model_name(name) -> str:
    """The sound model a request asks for ("general" when it doesn't say)."""
    name = name or "general"
    if name not in MODELS:
        raise HTTPException(400, f"model must be one of {', '.join(MODELS)}")
    return name
decoders = ThreadPoolExecutor(max_workers=int(env("DECODERS", "8")))

app = FastAPI(title="Marquee Soundprint analysis")

# Krumhansl–Schmuckler key profiles.
MAJOR = np.array([6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88])
MINOR = np.array([6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17])
NOTES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]


def decode(path: str, start: float, seconds: float, sr: int) -> np.ndarray:
    """Decodes a mono float32 excerpt with FFmpeg (fast seek)."""
    cmd = [FFMPEG, "-v", "error", "-ss", f"{max(start, 0):.2f}", "-t", f"{seconds:.2f}", "-i", path,
           "-vn", "-ac", "1", "-ar", str(sr), "-f", "f32le", "pipe:1"]
    out = subprocess.run(cmd, capture_output=True, timeout=60)
    if out.returncode != 0:
        raise RuntimeError(out.stderr.decode(errors="replace").strip()[:300])
    return np.frombuffer(out.stdout, dtype=np.float32)


def duration(path: str) -> float:
    out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path],
                         capture_output=True, timeout=30)
    try:
        return float(out.stdout.decode().strip())
    except ValueError:
        return 0.0


def excerpts(path: str):
    """Three 10 s windows across the track (or the whole track when short)."""
    d = duration(path)
    if d <= 0:
        raise RuntimeError("unreadable file")
    if d <= WINDOW * 3:
        whole = decode(path, 0, d, SR)
        n = int(WINDOW * SR)
        return d, [whole[i:i + n] for i in range(0, max(len(whole) - n // 2, 1), n)][:3] or [whole]
    return d, [decode(path, d * f - WINDOW / 2, WINDOW, SR) for f in (0.25, 0.5, 0.75)]


def features(path: str, d: float):
    """Tempo, key and energy from a 30 s excerpt around the middle."""
    y = decode(path, max(d / 2 - 15, 0), min(30, d), 22_050)
    if len(y) < 22_050 * 3:
        return None, None, None, None
    tempo, _ = librosa.beat.beat_track(y=y, sr=22_050)
    bpm = float(np.atleast_1d(tempo)[0])
    chroma = librosa.feature.chroma_cqt(y=y, sr=22_050).mean(axis=1)
    best = (-2.0, 0, "major")
    for i in range(12):
        for mode, prof in (("major", MAJOR), ("minor", MINOR)):
            c = np.corrcoef(chroma, np.roll(prof, i))[0, 1]
            if c > best[0]:
                best = (c, i, mode)
    return round(bpm, 1), NOTES[best[1]], best[2], energy(y, 22_050)


def energy(y: np.ndarray, sr: int) -> float:
    """0–1: how intense a track feels. Loudness alone barely varies across mastered music,
    so it's blended with rhythmic drive (onset strength) and brightness (spectral centroid)."""
    loud = np.clip((20 * np.log10(np.sqrt(np.mean(y ** 2)) + 1e-9) + 30) / 20, 0, 1)  # -30 dBFS → 0, -10 → 1
    drive = np.clip(librosa.onset.onset_strength(y=y, sr=sr).mean() / 1.8, 0, 1)
    bright = np.clip((librosa.feature.spectral_centroid(y=y, sr=sr).mean() - 800) / 2700, 0, 1)
    return round(float(0.35 * loud + 0.45 * drive + 0.2 * bright), 3)


def embed_audio(clips, name="general"):
    processor = processor_for(name)
    with gpu_lock, torch.inference_mode():
        model = claps[name].get()
        inputs = processor(audio=clips, sampling_rate=SR, return_tensors="pt")
        inputs = {k: v.to(device) for k, v in inputs.items()}
        if device == "cuda":
            inputs = {k: v.half() if v.dtype == torch.float32 else v for k, v in inputs.items()}
        e = model.get_audio_features(**inputs).pooler_output.float()
        e = torch.nn.functional.normalize(e, dim=-1)
    return e.cpu().numpy()


class AnalyzeRequest(BaseModel):
    paths: list[str]
    model: str | None = None  # "general" (default) or "music"
    features: bool = True     # tempo, key and energy too (a model being tried only needs embeddings)


class TextRequest(BaseModel):
    texts: list[str]
    model: str | None = None


class TraitsRequest(BaseModel):
    paths: list[str]


def analyze_one(path: str, with_features: bool = True):
    d, clips = excerpts(path)
    clips = [c for c in clips if len(c) >= SR]  # empty or sub-second decodes break the CLAP processor
    if not clips:
        raise RuntimeError("no decodable audio")
    return d, clips, features(path, d) if with_features else (None, None, None, None)


@app.get("/health")
def health():
    return {"model": ANALYSIS_ID, "models": ANALYSIS_IDS, "traits": TRAITS_ID, "speech": SPEECH_ID, "dj": DJ_ID, "device": device,
            "djWorkers": DJ_WORKERS, "dims": CLAP_DIMS, "loaded": {"clap": clap.loaded, "music": claps["music"].loaded, "traits": ast.loaded,
                                          "docs": docs.loaded, "speech": whisper.loaded}}


@app.post("/analyze")
def analyze(req: AnalyzeRequest):
    if len(req.paths) > 64:
        raise HTTPException(400, "at most 64 paths per request")
    name = model_name(req.model)
    jobs = {p: decoders.submit(analyze_one, p, req.features) for p in req.paths}
    results, clips, owners = {}, [], []
    for p, job in jobs.items():
        try:
            d, cs, (bpm, key, mode, energy) = job.result()
            results[p] = {"path": p, "duration": d, "bpm": bpm, "key": key, "mode": mode, "energy": energy}
            clips += cs
            owners += [p] * len(cs)
        except Exception as e:  # noqa: BLE001 — report per file, keep the batch going
            results[p] = {"path": p, "error": str(e)}
    if clips:
        try:
            emb = embed_audio(clips, name)
        except Exception:  # noqa: BLE001 — find the bad file instead of failing the whole batch
            log.exception("batch embedding failed; retrying per file")
            emb = np.zeros((len(clips), CLAP_DIMS), dtype=np.float32)
            for p in set(owners):
                idx = [i for i, o in enumerate(owners) if o == p]
                try:
                    emb[idx] = embed_audio([clips[i] for i in idx], name)
                except Exception as e:  # noqa: BLE001
                    results[p] = {"path": p, "error": f"embedding failed: {e}"[:300]}
                    owners = [o if o != p else None for o in owners]
        for p in set(o for o in owners if o):
            idx = [i for i, o in enumerate(owners) if o == p]
            v = emb[idx].mean(axis=0)
            v /= np.linalg.norm(v) + 1e-9
            results[p]["embedding"] = [round(float(x), 6) for x in v]
    return {"model": ANALYSIS_IDS[name], "results": [results[p] for p in req.paths]}


@app.post("/embed_text")
def embed_text(req: TextRequest):
    if not req.texts or len(req.texts) > 32:
        raise HTTPException(400, "1–32 texts")
    name = model_name(req.model)
    processor = processor_for(name)
    with gpu_lock, torch.inference_mode():
        model = claps[name].get()
        inputs = processor(text=req.texts, return_tensors="pt", padding=True)
        inputs = {k: v.to(device) for k, v in inputs.items()}
        e = torch.nn.functional.normalize(model.get_text_features(**inputs).pooler_output.float(), dim=-1)
    return {"model": ANALYSIS_IDS[name], "embeddings": [[round(float(x), 6) for x in v] for v in e.cpu().numpy()]}


def load_ast():
    extractor = ASTFeatureExtractor.from_pretrained(TRAITS_MODEL_ID)
    m = ASTForAudioClassification.from_pretrained(TRAITS_MODEL_ID).to(device).eval()
    return (m.half() if device == "cuda" else m), extractor, trait_classes.label_index(m.config.id2label)


ast = IdleModel(f"{TRAITS_MODEL_ID} on {device}", load_ast, IDLE_SECONDS)


def trait_clips(path: str):
    """Three 10 s windows at AST's rate (the whole track when short)."""
    d = duration(path)
    if d <= 0:
        raise RuntimeError("unreadable file")
    if d <= WINDOW * 3:
        return [decode(path, 0, min(d, WINDOW), TRAITS_SR)]
    return [decode(path, d * f - WINDOW / 2, WINDOW, TRAITS_SR) for f in (0.25, 0.5, 0.75)]


@app.post("/traits")
def traits(req: TraitsRequest):
    """Traits of up to 64 files (see traits.py), averaged over three excerpts each."""
    if len(req.paths) > 64:
        raise HTTPException(400, "at most 64 paths per request")
    jobs = {p: decoders.submit(trait_clips, p) for p in req.paths}
    results = {}
    for p, job in jobs.items():
        try:
            clips = [c for c in job.result() if len(c) >= TRAITS_SR]
            if not clips:
                raise RuntimeError("no decodable audio")
            with gpu_lock, torch.inference_mode():
                m, extractor, index = ast.get()
                inputs = extractor(clips, sampling_rate=TRAITS_SR, return_tensors="pt")
                inputs = {k: v.to(device) for k, v in inputs.items()}
                if device == "cuda":
                    inputs = {k: v.half() if v.dtype == torch.float32 else v for k, v in inputs.items()}
                probs = torch.sigmoid(m(**inputs).logits.float()).mean(dim=0).cpu().numpy()
            results[p] = {"path": p, "traits": trait_classes.group(probs, index)}
        except Exception as e:  # noqa: BLE001 — report per file, keep the batch going
            results[p] = {"path": p, "error": str(e)[:300]}
    return {"model": TRAITS_ID, "results": [results[p] for p in req.paths]}


class DocsRequest(BaseModel):
    texts: list[str]
    kind: str = "doc"  # "query" (a Muse prompt) or "doc" (a movie's or show's description)


def load_doc_model():
    """Loads the text model on first use, so a music-only server (or one using Ollama for
    movies) never pays for it."""
    tok = AutoTokenizer.from_pretrained(DOC_MODEL_ID)
    m = AutoModel.from_pretrained(DOC_MODEL_ID).to(device).eval()
    return (m.half() if device == "cuda" else m), tok


docs = IdleModel(f"{DOC_MODEL_ID} on {device}", load_doc_model, IDLE_SECONDS)


@app.post("/embed_docs")
def embed_docs(req: DocsRequest):
    """Embeds descriptions or queries with bge (CLS pooling, unit length). An empty list
    just reports the model id, which the server stores so a model change re-embeds."""
    if len(req.texts) > 64:
        raise HTTPException(400, "at most 64 texts per request")
    if req.kind not in ("query", "doc"):
        raise HTTPException(400, 'kind must be "query" or "doc"')
    if not req.texts:
        return {"model": DOC_MODEL_ID, "embeddings": []}
    texts = [DOC_QUERY_PREFIX + t if req.kind == "query" else t for t in req.texts]
    with gpu_lock, torch.inference_mode():
        m, tok = docs.get()
        inputs = tok(texts, padding=True, truncation=True, max_length=512, return_tensors="pt")
        inputs = {k: v.to(device) for k, v in inputs.items()}
        e = m(**inputs).last_hidden_state[:, 0].float()
        e = torch.nn.functional.normalize(e, dim=-1)
    return {"model": DOC_MODEL_ID, "embeddings": [[round(float(x), 6) for x in v] for v in e.cpu().numpy()]}


# ---------- spoken language (PLAY-19) ----------

def load_whisper():
    proc = WhisperProcessor.from_pretrained(SPEECH_MODEL_ID)
    m = WhisperForConditionalGeneration.from_pretrained(SPEECH_MODEL_ID).to(device).eval()
    if device == "cuda":
        m = m.half()
    # Whisper's language tokens, "<|en|>" → its id, as "en" → id; and its no-speech token.
    langs = {tok.strip("<|>"): i for tok, i in m.generation_config.lang_to_id.items()}
    no_speech = proc.tokenizer.convert_tokens_to_ids("<|nocaptions|>")
    return m, proc, langs, no_speech


whisper = IdleModel(f"{SPEECH_MODEL_ID} on {device}", load_whisper, IDLE_SECONDS)
# Every model, Whisper too: started here, once they all exist, so none is left on the GPU.
start_reaper([*claps.values(), ast, docs, whisper], gpu_lock)


class SpeechItem(BaseModel):
    path: str
    stream: int  # the audio stream's index in the file (as ffprobe numbers them)


class SpeechRequest(BaseModel):
    items: list[SpeechItem]


def decode_stream(path: str, stream: int, start: float, seconds: float) -> np.ndarray:
    """One audio stream's excerpt, mono at Whisper's rate."""
    cmd = [FFMPEG, "-v", "error", "-ss", f"{max(start, 0):.2f}", "-t", f"{seconds:.2f}", "-i", path,
           "-map", f"0:{stream}", "-vn", "-ac", "1", "-ar", str(speech.SR), "-f", "f32le", "pipe:1"]
    out = subprocess.run(cmd, capture_output=True, timeout=90)
    if out.returncode != 0:
        raise RuntimeError(out.stderr.decode(errors="replace").strip()[:300])
    return np.frombuffer(out.stdout, dtype=np.float32)


def speech_clips(path: str, stream: int):
    d = duration(path)
    if d <= 0:
        raise RuntimeError("unreadable file")
    clips = [decode_stream(path, stream, t, speech.CLIP) for t in speech.spots(d)]
    return [c for c in clips if speech.loud_enough(c)]


def hear(clips):
    """Whisper's verdict on a track's stretches (mono float32 at speech.SR): (language, share,
    stretches heard, stretches agreeing). Quiet stretches and those without speech are left out."""
    clips = [c for c in clips if speech.loud_enough(c)]
    odds = []
    if clips:
        with gpu_lock, torch.inference_mode():
            m, proc, langs, no_speech = whisper.get()
            feats = proc.feature_extractor(clips, sampling_rate=speech.SR, return_tensors="pt").input_features.to(device)
            if device == "cuda":
                feats = feats.half()
            start = torch.full((feats.shape[0], 1), m.generation_config.decoder_start_token_id, device=device)
            logits = m(input_features=feats, decoder_input_ids=start).logits[:, -1, :].float()
            silent = torch.softmax(logits, dim=-1)[:, no_speech].cpu().numpy()
            ids = torch.tensor(list(langs.values()), device=device)
            probs = torch.softmax(logits[:, ids], dim=-1).cpu().numpy()
        names = list(langs.keys())
        # Stretches with speech only: music and effects would otherwise get a language.
        odds = [{names[j]: float(p[j]) for j in np.argsort(p)[-5:]}
                for p, ns in zip(probs, silent) if ns < speech.NO_SPEECH]
    return speech.combine(odds)


def verdict(lang, share, heard, agree):
    return {"language": lang or "", "confidence": round(share, 4), "heard": heard, "agree": agree}


@app.post("/spoken_language")
def spoken_language(req: SpeechRequest):
    """The language each audio stream is spoken in, read from files this service can see (see
    /spoken_language_clips for audio the server sends)."""
    if len(req.items) > 16:
        raise HTTPException(400, "at most 16 items per request")
    jobs = [decoders.submit(speech_clips, it.path, it.stream) for it in req.items]
    results = []
    for it, job in zip(req.items, jobs):
        try:
            results.append({"path": it.path, "stream": it.stream, **verdict(*hear(job.result()))})
        except Exception as e:  # noqa: BLE001 — report per item, keep the batch going
            results.append({"path": it.path, "stream": it.stream, "error": str(e)[:300]})
    return {"model": SPEECH_ID, "results": results}


class ClipsItem(BaseModel):
    id: str
    clips: list[str]  # base64 of 16-bit little-endian mono PCM at speech.SR


class ClipsRequest(BaseModel):
    items: list[ClipsItem]


@app.post("/spoken_language_clips")
def spoken_language_clips(req: ClipsRequest):
    """The language each track is spoken in, from short stretches of it the server cut and sent
    (so films and episodes needn't be mounted here): the language at least two stretches agree
    on and most of those heard voted for, with its averaged share of Whisper's odds in those
    stretches (0–1). No language when nothing could be heard (a silent or music-only track) or
    the stretches don't agree."""
    if len(req.items) > 16:
        raise HTTPException(400, "at most 16 items per request")
    results = []
    for it in req.items:
        try:
            clips = [np.frombuffer(base64.b64decode(c), dtype="<i2").astype(np.float32) / 32768.0 for c in it.clips[:10]]
            results.append({"id": it.id, **verdict(*hear(clips))})
        except Exception as e:  # noqa: BLE001 — report per item, keep the batch going
            results.append({"id": it.id, "error": str(e)[:300]})
    return {"model": SPEECH_ID, "results": results}


class DJRequest(BaseModel):
    paths: list[str]


def vocal_probabilities(path: str, d: float) -> tuple[list[float], float]:
    """How likely each stretch of a track is sung (AST's singing classes), over 10 s windows
    covering the track (longer windows when it's long, so at most DJ_VOCAL_WINDOWS)."""
    window = max(WINDOW, d / DJ_VOCAL_WINDOWS)
    starts = np.arange(0, max(d - 1, 0.01), window)
    clips = [decode(path, s, WINDOW, TRAITS_SR) for s in starts]
    probs = [0.0] * len(clips)
    ok = [i for i, c in enumerate(clips) if len(c) >= TRAITS_SR]
    for k in range(0, len(ok), 8):
        idx = ok[k:k + 8]
        with gpu_lock, torch.inference_mode():
            m, extractor, index = ast.get()
            inputs = extractor([clips[i] for i in idx], sampling_rate=TRAITS_SR, return_tensors="pt")
            inputs = {kk: v.to(device) for kk, v in inputs.items()}
            if device == "cuda":
                inputs = {kk: v.half() if v.dtype == torch.float32 else v for kk, v in inputs.items()}
            out = torch.sigmoid(m(**inputs).logits.float()).cpu().numpy()
        vocal = index.get("vocal", [])
        for row, i in zip(out, idx):
            probs[i] = float(row[vocal].max()) if vocal else 0.0
    return probs, window


# The DJ analysis's CPU work runs in worker processes (see dj.py), as many as the machine has
# threads less two unless DJ_WORKERS says otherwise, at low priority. The server keeps enough
# tracks coming to keep them busy (it reads djWorkers from /health). Started on first use.
DJ_WORKERS = max(1, int(env("DJ_WORKERS", "0")) or (os.cpu_count() or 4) - 2)
dj_workers = Workers(DJ_WORKERS, initializer="dj:worker_init")
# Each track's vocals (FFmpeg excerpts and the GPU) are heard in a thread while other tracks are
# analysed, so there are threads for twice the workers.
dj_threads = ThreadPoolExecutor(max_workers=DJ_WORKERS * 2)
# Longer tracks aren't analysed for DJ (see dj.MAX_MINUTES); 0 analyses every length.
DJ_MAX_MINUTES = float(env("DJ_MAX_MINUTES", str(dj_analysis.MAX_MINUTES)))


def dj_one(path: str) -> dict:
    d = duration(path)
    if d <= 0:
        raise RuntimeError("unreadable file")
    dj_analysis.check_length(d, DJ_MAX_MINUTES)
    probs, window = vocal_probabilities(path, d)
    return dj_workers.run(dj_analysis.analyze_file, path, d, probs, window, FFMPEG)


@app.post("/dj_analyze")
def dj_analyze(req: DJRequest):
    """The DJ app's analysis of up to 64 whole tracks (see dj.py): the beat grid, key, energy
    per bar, sections, vocals and mix points. Failures are reported per file."""
    if len(req.paths) > 64:
        raise HTTPException(400, "at most 64 paths per request")
    jobs = {p: dj_threads.submit(dj_one, p) for p in req.paths}
    results = []
    for p, job in jobs.items():
        try:
            results.append(job.result())
        except Retry as e:
            results.append({"path": p, "error": str(e)[:300], "retry": True})
        except Exception as e:  # noqa: BLE001 — report per file, keep the batch going
            # A decoder that couldn't start for want of resources is worth another go later.
            results.append({"path": p, "error": str(e)[:300], "retry": "Resource temporarily unavailable" in str(e)})
    return {"model": DJ_ID, "results": results}
