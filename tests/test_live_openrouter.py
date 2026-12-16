"""OpenRouter's realtime endpoint (alpha) for Live: the OpenAI Realtime schema
with OpenRouter's limits (no transcription, Gemini cannot delete items)."""

import asyncio
import json

from lumen.live import LIVE_VENDORS
from lumen.live.openrouter import OpenRouterRealtimeBackend
from lumen.types import Frame


class FakeWS:
    def __init__(self):
        self.sent = []

    async def send(self, text):
        self.sent.append(json.loads(text))


def frame(crop=False):
    f = Frame(jpeg=b"\xff\xd8", width=10, height=10, t=0.0, seq=1)
    if crop:
        f.meta["crop"] = (0, 0, 5, 5)
    return f


def test_url_and_session_for_gemini():
    b = OpenRouterRealtimeBackend("google/gemini-3.8-live", api_key="k")
    assert LIVE_VENDORS["openrouter"] == "openrouter"
    assert b.url() == "wss://openrouter.ai/api/alpha/realtime?model=google%2Fgemini-3.8-live"
    s = b.session_update("sys", [])["session"]
    assert "transcription" not in s["audio"]["input"]  # any setting ends the session
    assert s["output_modalities"] == ["audio"]  # no text-only output there
    assert b.name == "openrouter:google/gemini-3.8-live"


def test_gemini_keeps_images_and_skips_crops():
    b = OpenRouterRealtimeBackend("google/gemini-3.8-live", api_key="k")
    b._ws = FakeWS()

    async def run():
        for _ in range(4):
            assert await b.send_frame(frame())
        assert not await b.send_frame(frame(crop=True))

    asyncio.run(run())
    kinds = [m["type"] for m in b._ws.sent]
    assert kinds == ["conversation.item.create"] * 4  # never conversation.item.delete


def test_gpt_realtime_through_openrouter_still_rotates_images():
    b = OpenRouterRealtimeBackend("openai/gpt-realtime-2.1", api_key="k")
    b._ws = FakeWS()
    assert b.session_update("sys", [])["session"]["output_modalities"] == ["text"]

    async def run():
        for _ in range(3):
            await b.send_frame(frame())

    asyncio.run(run())
    assert "conversation.item.delete" in [m["type"] for m in b._ws.sent]
