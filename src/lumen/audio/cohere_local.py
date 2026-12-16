"""Cohere Transcribe 2 Nano on this Mac (speech-to-text spec `cohere-local`).

The model runs through mlx-audio (Apple MLX) on Apple silicon: audio never
leaves the Mac and no key is needed. The weights are downloaded once, pinned to
one revision of Cohere's official checkpoint and checked file by file against
SHA-256 fingerprints, into ~/Library/Application Support/Lumen/models.

    python -m lumen.audio.cohere_local status    {"installed": true, ...}
    python -m lumen.audio.cohere_local fetch     JSON progress lines, then {"done": true}
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import os
import platform
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

NAME = "cohere-local"
REPO = "CohereLabs/cohere-transcribe-2.0-nano"
REVISION = "d99838e261282b5198596c33d7a106ca66230ff0"
BASE = f"https://huggingface.co/{REPO}/resolve/{REVISION}"

# path -> (size in bytes, sha256). Only what the model loads: no benchmark
# audio, images, or fp8 calibration data.
MANIFEST: dict[str, tuple[int, str]] = {
    "config.json": (1936, "257e3681520efc671c34dc065cb04efdb93cb0688ace7654ea2662e5ee506d95"),
    "generation_config.json": (250, "66f1c7bee7c16a0ec29b660a9c178693aa3aebc527b5b49491eae5485f947bf4"),
    "processor_config.json": (1187, "c6b8badb39b4621af0348edf9c2fca088ff178d8b6e664933c5023ced493b773"),
    "tokenizer.json": (1816684, "e1d0e811976d86979b8d4320d26b52c626b45588b1d9bb39846613bdb054fee5"),
    "tokenizer_config.json": (4238, "9acb489676f6933e83f121cb0974d1f055b283dca5b7bf7c99cc647c7942abc3"),
    "special_tokens_map.json": (4086, "d385b32b139031cd70ae6d5010b6ad47803e4e5e672418a8e2a10353eddb09bf"),
    "chat_template.jinja": (1921, "54a355aeca36937a3152140f93316847497717c68bdcbd534ec0db154812746c"),
    "alignment_tokenizer/tokenizer.json": (
        1639617,
        "f8cc0473d6eddf38289a2084c3a12bbf211911ff95819fe5f3ee43c113bb1587",
    ),
    "alignment_tokenizer/tokenizer_config.json": (
        269,
        "0c661b8af99274bf302673793b8e85ae90050d330a8be42cf121f61c64c75f68",
    ),
    "model.safetensors": (912147414, "4b59b6cec716eb988ac7e2e519293d42c5ddd6c615f58914849508f6d2bedc14"),
}
TOTAL_BYTES = sum(size for size, _ in MANIFEST.values())
VERIFIED = ".verified"  # holds REVISION once every file matched its fingerprint

# The 14 languages the model knows (ISO 639-1); anything else is refused.
LANGUAGES = {"ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"}


def model_dir() -> Path:
    override = os.environ.get("LUMEN_MODELS_DIR")
    root = Path(override) if override else Path.home() / "Library/Application Support/Lumen/models"
    return root / "cohere-transcribe-2.0-nano"


def supported() -> str | None:
    """None when this Mac can run the model, else why not (in plain words)."""
    if sys.platform != "darwin" or platform.machine() != "arm64":
        return "Cohere Transcribe on this Mac needs an Apple silicon Mac (M1 or later)"
    try:
        import mlx_audio.stt  # noqa: F401
    except ImportError:
        return "the on-device speech engine (mlx-audio) is not installed with Lumen's brain"
    return None


def installed(directory: Path | None = None) -> bool:
    d = directory or model_dir()
    try:
        if (d / VERIFIED).read_text().strip() != REVISION:
            return False
    except OSError:
        return False
    return all((d / p).is_file() and (d / p).stat().st_size == size for p, (size, _) in MANIFEST.items())


def _sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while chunk := f.read(1 << 20):
            h.update(chunk)
    return h.hexdigest()


def fetch(directory: Path | None = None, progress=lambda done, total: None, client=None) -> Path:
    """Download and verify every file. Resumes a partial download (`.part`
    files); a file that fails its fingerprint is deleted and the call raises."""
    import httpx

    d = directory or model_dir()
    d.mkdir(parents=True, exist_ok=True)
    (d / VERIFIED).unlink(missing_ok=True)
    own = client is None
    http = client or httpx.Client(follow_redirects=True, timeout=httpx.Timeout(30.0, read=60.0))
    done = 0
    try:
        for rel, (size, digest) in MANIFEST.items():
            dest = d / rel
            dest.parent.mkdir(parents=True, exist_ok=True)
            if dest.is_file() and dest.stat().st_size == size and _sha256(dest) == digest:
                done += size
                progress(done, TOTAL_BYTES)
                continue
            part = dest.with_name(dest.name + ".part")
            have = part.stat().st_size if part.is_file() else 0
            if have > size:
                part.unlink()
                have = 0
            headers = {"Range": f"bytes={have}-"} if have else {}
            if have < size:
                with http.stream("GET", f"{BASE}/{rel}", headers=headers) as r:
                    if r.status_code == 200 and have:
                        have = 0  # the server ignored the range: start over
                    elif r.status_code not in (200, 206):
                        raise RuntimeError(f"download of {rel} failed: HTTP {r.status_code}")
                    last = 0.0
                    with part.open("ab" if have else "wb") as f:
                        for chunk in r.iter_bytes(1 << 20):
                            f.write(chunk)
                            have += len(chunk)
                            now = time.monotonic()
                            if now - last > 0.25:
                                progress(done + have, TOTAL_BYTES)
                                last = now
            if part.stat().st_size != size or _sha256(part) != digest:
                part.unlink(missing_ok=True)
                raise RuntimeError(f"{rel} did not match its fingerprint and was deleted; try the download again")
            part.replace(dest)
            done += size
            progress(done, TOTAL_BYTES)
    finally:
        if own:
            http.close()
    (d / VERIFIED).write_text(REVISION)
    return d


class CohereLocal:
    """One model, loaded once per brain and shared by every clip. MLX work
    runs on a single dedicated thread, never on the event loop."""

    name = f"{NAME}:nano"
    _model = None
    _lock = threading.Lock()
    _pool = ThreadPoolExecutor(max_workers=1, thread_name_prefix="cohere-local")

    def __init__(self, language: str = ""):
        lang = (language or "").strip().lower().split("-", 1)[0]
        if lang and lang not in LANGUAGES:
            raise ValueError(
                f"Cohere Transcribe does not support language {language!r}; it knows "
                + ", ".join(sorted(LANGUAGES))
                + ", or automatic"
            )
        self.language = lang or None  # None: the model picks the language
        self.last_ms = 0.0

    @classmethod
    def _load(cls):
        with cls._lock:
            if cls._model is None:
                from mlx_audio.stt import load

                cls._model = load(str(model_dir()))
            return cls._model

    @classmethod
    def warm(cls) -> None:
        """Load the model in the background so the first clip is quick."""
        if cls._model is None and installed() and supported() is None:
            cls._pool.submit(cls._load)

    def _run(self, pcm: bytes, rate: int) -> str:
        import numpy as np

        audio = np.frombuffer(pcm, dtype="<i2").astype(np.float32) / 32768.0
        result = self._load().generate(audio, sample_rate=rate, language=self.language, transcript_mode="clean")
        return (getattr(result, "text", "") or "").strip()

    async def transcribe(self, pcm: bytes, rate: int) -> str:
        t0 = time.perf_counter()
        text = await asyncio.get_running_loop().run_in_executor(self._pool, self._run, pcm, rate)
        self.last_ms = (time.perf_counter() - t0) * 1000
        return text


def _main(argv: list[str]) -> int:
    cmd = argv[0] if argv else "status"

    def say(**obj):
        print(json.dumps(obj), flush=True)

    if cmd == "status":
        say(installed=installed(), supported=supported() is None, reason=supported(), total_bytes=TOTAL_BYTES)
        return 0
    if cmd == "fetch":
        if why := supported():
            say(error=why)
            return 1
        try:
            fetch(progress=lambda done, total: say(done_bytes=done, total_bytes=total))
        except Exception as exc:  # the app shows this line to the user
            say(error=str(exc)[:300])
            return 1
        say(done=True)
        return 0
    say(error=f"unknown command {cmd!r}: use status or fetch")
    return 2


if __name__ == "__main__":
    raise SystemExit(_main(sys.argv[1:]))
