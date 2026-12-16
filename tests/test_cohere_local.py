"""Cohere Transcribe 2 Nano on this Mac: the pinned download and how the brain picks it."""

import hashlib
import json

import httpx
import pytest

from lumen.audio import cohere_local
from lumen.audio.stt import make_stt, voice_stays_local
from lumen.config import Config


def files(monkeypatch, blobs):
    manifest = {p: (len(b), hashlib.sha256(b).hexdigest()) for p, b in blobs.items()}
    monkeypatch.setattr(cohere_local, "MANIFEST", manifest)
    monkeypatch.setattr(cohere_local, "TOTAL_BYTES", sum(len(b) for b in blobs.values()))


def server(blobs, seen):
    def handle(req):
        rel = req.url.path.split(f"/resolve/{cohere_local.REVISION}/", 1)[1]
        body = blobs[rel]
        seen.append((rel, req.headers.get("range")))
        if rng := req.headers.get("range"):
            start = int(rng.split("=")[1].rstrip("-"))
            return httpx.Response(206, content=body[start:])
        return httpx.Response(200, content=body)

    return httpx.Client(transport=httpx.MockTransport(handle))


def test_fetch_verifies_every_file_and_resumes_a_partial_download(monkeypatch, tmp_path):
    blobs = {"config.json": b'{"a": 1}', "sub/model.safetensors": b"x" * 5000}
    files(monkeypatch, blobs)
    part = tmp_path / "sub" / "model.safetensors.part"
    part.parent.mkdir(parents=True)
    part.write_bytes(b"x" * 1200)  # an interrupted earlier download
    seen, progress = [], []
    cohere_local.fetch(tmp_path, progress=lambda d, t: progress.append((d, t)), client=server(blobs, seen))
    assert ("sub/model.safetensors", "bytes=1200-") in seen
    assert (tmp_path / "sub" / "model.safetensors").read_bytes() == blobs["sub/model.safetensors"]
    assert cohere_local.installed(tmp_path) and progress[-1] == (5008, 5008)


def test_a_file_that_fails_its_fingerprint_is_deleted_and_nothing_is_marked_ready(monkeypatch, tmp_path):
    files(monkeypatch, {"config.json": b"good"})
    bad = {"config.json": b"evil"}
    with pytest.raises(RuntimeError, match="fingerprint"):
        cohere_local.fetch(tmp_path, client=server(bad, []))
    assert not (tmp_path / "config.json").exists() and not cohere_local.installed(tmp_path)


def test_the_brain_counts_it_as_on_device_and_explains_a_missing_model(monkeypatch, tmp_path):
    monkeypatch.setenv("LUMEN_MODELS_DIR", str(tmp_path))
    monkeypatch.setattr(cohere_local, "supported", lambda: None)
    cfg = Config(provider="fake", decider="fake", stt="cohere-local")
    assert voice_stays_local(cfg)
    with pytest.raises(RuntimeError, match="Settings > Voice"):
        make_stt("cohere-local", cfg)


def test_only_languages_the_model_knows_are_accepted():
    assert cohere_local.CohereLocal("pt-BR").language == "pt"
    assert cohere_local.CohereLocal("").language is None  # the model picks
    with pytest.raises(ValueError, match="does not support"):
        cohere_local.CohereLocal("ru")


def test_status_command_reports_json(capsys, monkeypatch, tmp_path):
    monkeypatch.setenv("LUMEN_MODELS_DIR", str(tmp_path))
    assert cohere_local._main(["status"]) == 0
    out = json.loads(capsys.readouterr().out)
    assert out["installed"] is False and out["total_bytes"] == cohere_local.TOTAL_BYTES
