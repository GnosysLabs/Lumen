"""OpenRouter: one key, most models. Any model id OpenRouter lists works,
e.g. openrouter:google/gemini-3.1-flash-lite or openrouter:qwen/qwen2.5-vl-72b-instruct."""

from __future__ import annotations

from typing import AsyncIterator, Sequence

from .base import Frame, Message, ProviderError, ToolSpec
from .openai_compatible import OpenAICompatibleProvider

# Room for a reasoning-mandatory model's thinking, which counts toward max_tokens
# and would otherwise eat the budget meant for the command lines.
REASONING_HEADROOM = 1024


def reasoning_required(err: Exception) -> bool:
    """OpenRouter's 400 for a model whose reasoning cannot be turned off."""
    return "reasoning is mandatory" in str(err).lower()


class OpenRouterProvider(OpenAICompatibleProvider):
    vendor = "openrouter"
    # Learned from the first refusal; reasoning stays on (at low effort) after.
    reasoning_on = False

    def headers(self) -> dict[str, str]:
        if not self._key:
            raise ProviderError("no OpenRouter API key (set OPENROUTER_API_KEY)")
        h = super().headers()
        h["x-title"] = "Lumen"
        return h

    def payload(self, messages: list[Message], images: Sequence[Frame], max_tokens: int) -> dict:
        p = super().payload(messages, images, max_tokens)
        # Keep latency low: no reasoning tokens unless the model requires them.
        if self.reasoning_on:
            p["reasoning"] = {"effort": "low", "exclude": True}
            p["max_tokens"] = max_tokens + REASONING_HEADROOM
        else:
            p["reasoning"] = {"enabled": False}
        p["usage"] = {"include": True}
        return p

    async def stream(
        self,
        messages: list[Message],
        *,
        images: Sequence[Frame] = (),
        tools: Sequence[ToolSpec] = (),
        max_tokens: int = 800,
    ) -> AsyncIterator[str]:
        try:
            async for text in super().stream(messages, images=images, tools=tools, max_tokens=max_tokens):
                yield text
            return
        except ProviderError as err:
            # The refusal comes before any output, so a retry cannot repeat text.
            if self.reasoning_on or not reasoning_required(err):
                raise
            self.reasoning_on = True
        async for text in super().stream(messages, images=images, tools=tools, max_tokens=max_tokens):
            yield text


async def list_models(base_url: str = "https://openrouter.ai/api/v1") -> list[dict]:
    """Public model list (no key needed)."""
    from ._http import client

    resp = await client(base_url).get(f"{base_url}/models")
    resp.raise_for_status()
    return resp.json().get("data", [])


def create(model: str, config) -> OpenRouterProvider:
    return OpenRouterProvider(model, config.api_key("openrouter"), config.base_url("openrouter"))
