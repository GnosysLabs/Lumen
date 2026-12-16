"""OpenRouter realtime backend (alpha): wss://openrouter.ai/api/alpha/realtime.

OpenRouter speaks the OpenAI Realtime event schema for every listed model
(google/gemini-3.8-live, openai/gpt-realtime-2.1, Qwen, Microsoft, xAI...),
so this is the OpenAI backend with OpenRouter's limits applied:

- The model goes in the `model` query parameter; the key in the
  Authorization header (the OpenAI backend already does both).
- Any transcription setting ends the session, so none is sent: Live shows no
  transcript of what you said.
- Gemini Live there: audio output only, no output transcripts, and no
  `conversation.item.delete`. Old screen images cannot be removed, so it gets
  full frames only, less often.
"""

from __future__ import annotations

from typing import Sequence

from ..types import Frame, ToolSpec
from .openai import OpenAIRealtimeBackend

URL = "https://openrouter.ai/api/alpha"
DEFAULT_MODEL = "google/gemini-3.8-live"


class OpenRouterRealtimeBackend(OpenAIRealtimeBackend):
    vendor = "openrouter"

    def __init__(self, model: str = DEFAULT_MODEL, *, api_key: str | None, base_url: str = URL, **kw):
        kw["transcribe"] = None  # OpenRouter ends the session on any transcription setting
        super().__init__(model, api_key=api_key, base_url=base_url, **kw)
        self.name = f"openrouter:{model}"
        self.gemini = model.startswith("google/")
        if self.gemini:
            self.max_fps = 0.2  # images stay in its context for the whole session
            self.prefers_crops = False

    def session_update(self, system: str, tools: Sequence[ToolSpec]) -> dict:
        msg = super().session_update(system, tools)
        if self.gemini:
            # Gemini there has no text-only output. Its audio is only played
            # when spoken replies are on; Live acts through tool calls.
            msg["session"]["output_modalities"] = ["audio"]
        return msg

    async def send_frame(self, frame: Frame, note: str = "") -> bool:
        if not self.gemini:
            return await super().send_frame(frame, note)
        if "crop" in frame.meta:
            return False  # crops need old images deleted, which it cannot do
        self._seq += 1
        content = [self.image_content(frame)]
        if note:
            content.insert(0, {"type": "input_text", "text": note})
        await self._send(
            {
                "type": "conversation.item.create",
                "item": {"id": f"img_{self._seq:06d}", "type": "message", "role": "user", "content": content},
            }
        )
        self.frames_sent += 1
        return True

    async def connect(self, system: str, tools: Sequence[ToolSpec]) -> None:
        await super().connect(system, tools)
        if self.gemini:
            self.prefers_crops = False


def create(model: str, config, **kw) -> OpenRouterRealtimeBackend:
    return OpenRouterRealtimeBackend(
        model or DEFAULT_MODEL,
        api_key=config.api_key("openrouter"),
        base_url=config.base_url("openrouter").replace("/v1", "/alpha") if config.base_url("openrouter") else URL,
        **kw,
    )
