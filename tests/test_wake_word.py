"""Hands-free wake word: only phrases that start with "Lumen" become requests."""

import asyncio

import pytest

from lumen.audio.wake import strip_wake
from test_server import client, until


@pytest.mark.parametrize(
    "heard, said, rest",
    [
        ("Lumen, open Safari.", True, "Open Safari."),
        ("Hey Lumen, what time is it?", True, "What time is it?"),
        ("lumen open mail", True, "Open mail"),
        ("Luman, open Notes.", True, "Open Notes."),
        ("Lumen.", True, ""),
        ("Open Safari, Lumen.", False, "Open Safari, Lumen."),  # a mention, not a request
        ("Luminous skies tonight.", False, "Luminous skies tonight."),
        ("I told Lumen about it.", False, "I told Lumen about it."),
    ],
)
def test_only_a_phrase_that_starts_with_the_name_counts(heard, said, rest):
    assert strip_wake(heard) == (said, rest)


def run_clip(monkeypatch, s, text, wake=True):
    monkeypatch.setattr("lumen.server.session.heard_speech", lambda *_: True)
    s.cfg.stt = f"fake:{text}"
    return s.listen(b"\0" * 24000 * 2 * 4, wake=wake)


def test_hands_free_ignores_conversation_and_acts_after_the_name(monkeypatch):
    async def run():
        async with client() as (ws, s):
            started = []

            async def start(text, user=False, **_):
                started.append(text)

            s.start = start
            await run_clip(monkeypatch, s, "we should get lunch")
            await until(ws, "input.audio.ignored", reason="no_wake_word")
            await run_clip(monkeypatch, s, "Lumen, open Safari.")
            assert started == ["Open Safari."]
            # "Lumen" alone arms the next phrase, which then needs no name.
            await run_clip(monkeypatch, s, "Lumen.")
            await until(ws, "input.audio.ignored", reason="wake_only")
            await run_clip(monkeypatch, s, "open the calendar")
            assert started == ["Open Safari.", "open the calendar"]
            # Armed once only.
            await run_clip(monkeypatch, s, "and the weather")
            await until(ws, "input.audio.ignored", reason="no_wake_word")
            assert len(started) == 2
            # Push to talk (no wake word asked) acts on anything.
            await run_clip(monkeypatch, s, "open music", wake=False)
            assert started[-1] == "open music"

    asyncio.run(run())


def test_an_answer_to_lumens_question_needs_no_wake_word(monkeypatch):
    """Lumen asked "Do you mean the Downloads window or the Desktop window?":
    the user just answers, without saying "Lumen" first."""
    from types import SimpleNamespace

    from lumen.brain import RunResult
    from lumen.server.session import ANSWER_ARMED_S

    async def run():
        async with client() as (ws, s):
            task = s.tasks.add("close the finder window", activate=True)
            s.current = task.id

            async def asks(_):
                return RunResult("asked", summary="Do you mean the Downloads window or the Desktop window?", turns=1)

            await s.plan(SimpleNamespace(run=asks, cfg=SimpleNamespace(guide=False), said=[], _history=[]), task)
            assert s.waiting and s.wake_armed_until >= s.clock.now() + ANSWER_ARMED_S - 1
            started = []

            async def start(text, user=False, **_):
                started.append(text)

            s.start = start
            await run_clip(monkeypatch, s, "the downloads one")
            assert started == ["the downloads one"]

    asyncio.run(run())
