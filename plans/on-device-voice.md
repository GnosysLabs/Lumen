# Plan: built-in on-device voice with Cohere Transcribe 2 Nano

Status (15 December 2026): built, not yet tried by the user in the app.

Done: the brain engine (`src/lumen/audio/cohere_local.py`, spec
`cohere-local`); the pinned, SHA-256-checked download (revision d99838e2,
915.6 MB, resumable) run by the app with progress in Settings > Voice and
the setup Voice step; "Cohere Transcribe 2 Nano on this Mac" as the default
for new installs on Apple silicon; hands-free on Cohere with the "Lumen"
wake word; mlx-audio and its 33 packages pinned for Apple silicon in
pyproject.toml and the release lock (now locked for macOS 14, Lumen's
minimum). Measured: about 107 ms per clip once loaded; the first load takes
about 12 s and runs in the background when the brain starts.

Not done: the Apple speech fallback while downloading or on Intel (step 4);
our own smaller (6-bit or 4-bit) copy of the model (step 2, "better");
measuring the release app's size with MLX inside (step 3).

## Goal

Someone installs Lumen, talks to it, and it works. No Homebrew, no terminal,
no API key, and the voice never leaves the Mac. Cohere Transcribe 2 Nano
replaces Homebrew `whisper-cli` as the default speech-to-text.

## What we know

- Model: `CohereLabs/cohere-transcribe-2.0-nano` on Hugging Face. 450M
  parameters, 14 languages, Apache 2.0, not gated. About 930 MB as published.
- Community 6-bit build (`nativ-community/cohere-transcribe-2.0-nano-6bit`)
  is about 470 MB. Third-party: make our own instead (step 2).
- Runtime: `mlx-audio` (0.6.12 at the time of writing) runs it on Apple
  silicon through Apple's MLX. Needs Python 3.11 or newer; `mlx` ships
  wheels up to cp315, so the brain's Python 3.14 is fine.
- `mlx-audio` pulls in `mlx`, `numpy`, `scipy`, `transformers`,
  `sentencepiece`, `huggingface_hub`, `miniaudio`, `sounddevice`. Estimated
  +150-250 MB in the bundled brain (to measure).
- MLX does not run on Intel Macs.

## 1. Ship the engine inside the app

- Add `mlx-audio` and its dependencies, pinned, to `scripts/brain-lock.txt`
  so `scripts/build_dmg.sh` bundles them in `Lumen.app/Contents/Resources/brain`.
- Brain: a local speech-to-text engine (`cohere-local`) in
  `src/lumen/audio/stt.py`. It loads the model once and keeps it in
  memory, and transcribes the push-to-talk PCM in a worker thread.
- `voice_stays_local()` counts `cohere-local` as on-device, so the
  disclosure says the voice stays on this Mac.

## 2. Download the model once, during setup

- The onboarding Voice step starts the download and shows progress
  ("Downloading the voice model, 930 MB"). Setup continues meanwhile.
- Pin one exact model revision and check every file's SHA-256. Resume an
  interrupted download. Store under `~/Library/Application Support/Lumen/models/`.
- Better: convert the official weights ourselves to 6-bit or smaller, test
  accuracy against the full model, and host that copy ourselves. About half
  the download.

## 3. Keep it ready, invisibly

- The brain loads the model in the background at startup, so the first
  request transcribes at once.
- Settings > Voice shows only "Ready", "Downloading 43%", or "Download
  failed. Retry."

## 4. Fallback so voice always works

- While the model downloads, and on Intel Macs, use Apple's on-device speech
  recognition (no download). Check which API (SpeechAnalyzer /
  SFSpeechRecognizer) this macOS offers before building.

## Later (optional)

- Native Swift with MLX Swift: drops the Python libraries and shrinks the
  app, but means porting the model. Not the starting point.

## Order of work

1. Dev setup first: install `mlx-audio` into `.venv`, download the model
   (asks first: about 930 MB), add the brain engine and a Settings option.
   Try it live.
2. Make it the default: setup download, progress, fallback.
3. Release build: pinned dependencies in the DMG brain, measure the size.

## Sources

- https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano
- https://cohere.com/blog/transcribe-2
- https://docs.cohere.com/changelog/transcribe-2
