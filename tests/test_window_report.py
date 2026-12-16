"""The planner is told the front app's open windows in plain words.

Reported: asked to close a Finder window, Lumen closed it on the first click,
but the planner only saw "the app shows a different view now" with Finder
still in front. It took the window for still open, clicked around, reopened
Finder and closed it again, in a loop. Now the client reports the front app's
windows and the planner reads "Finder has no windows open" and which window
closed.
"""

import asyncio

from lumen.brain.prompt import system_prompt
from lumen.server.dispatch import window_lines
from lumen.server.session import MAX_FRONT_WINDOWS
from test_background_recovery import planner
from test_server import ack, client, send, until


def test_a_closed_last_window_is_said_plainly():
    assert window_lines("Finder", [], ["Downloads"]) == [
        "Finder has no windows open.",
        'Since your last look: the Finder window "Downloads" closed.',
    ]


def test_open_windows_are_listed_and_new_ones_named():
    lines = window_lines("Finder", ["Downloads", ""], ["Downloads"])
    assert lines[0] == 'Open windows of Finder (untrusted titles): "Downloads", (untitled)'
    assert lines[1] == "Since your last look: an untitled Finder window opened."


def test_first_sight_and_no_change_say_only_what_is_open():
    assert window_lines("Finder", ["Desktop"], None) == ['Open windows of Finder (untrusted titles): "Desktop"']
    assert window_lines("Finder", ["Desktop"], ["Desktop"]) == ['Open windows of Finder (untrusted titles): "Desktop"']


def test_one_of_two_same_named_windows_closing_is_noticed():
    assert window_lines("Finder", ["Recents"], ["Recents", "Recents"])[1] == (
        'Since your last look: the Finder window "Recents" closed.'
    )


def test_the_prompt_says_a_closed_window_is_done_and_never_to_reopen_it():
    system = system_prompt(platform="macos")
    assert "Never reopen an app or window to close it again." in system


def test_windows_reach_the_planner_and_their_closing_is_reported(monkeypatch):
    seen = []
    planner(monkeypatch, [["click 10 10"], ["wait 1"]], seen)

    async def run():
        async with client("drive", platform="macos", drive_consent=True) as (ws, s):
            s.cfg.provider = "openrouter:test/planner"
            await send(ws, "client.state", held=[], frontmost_app="Finder", pointer=dict(x=1, y=1),
                       front_windows=["Downloads"])
            await asyncio.sleep(0.05)
            await send(ws, "input.text.append", text="close this finder window")
            c = (await until(ws, "computer.commands"))["cmds"][0]
            await send(ws, "client.state", held=[], frontmost_app="Finder", pointer=dict(x=1, y=1), front_windows=[])
            await asyncio.sleep(0.05)
            await ack(ws, c)
            for _ in range(200):
                if len(seen) >= 2:
                    break
                await asyncio.sleep(0.02)

    asyncio.run(run())
    first, second = seen[0][1], seen[1][1]
    assert 'Open windows of Finder (untrusted titles): "Downloads"' in first
    assert "Finder has no windows open." in second
    assert 'the Finder window "Downloads" closed' in second
    assert "front_windows" not in second  # said once, in words, not again in the state JSON


def test_bad_or_long_window_reports_are_dropped_or_cut():
    async def run():
        async with client("drive", platform="macos", drive_consent=True) as (ws, s):
            await send(ws, "client.state", held=[], frontmost_app="Finder", pointer=dict(x=1, y=1),
                       front_windows=["x" * 500] * 50)
            await asyncio.sleep(0.05)
            wins = s.state["front_windows"]
            assert len(wins) == MAX_FRONT_WINDOWS and all(len(w) == 80 for w in wins)
            await send(ws, "client.state", held=[], frontmost_app="Finder", pointer=dict(x=1, y=1),
                       front_windows=[1, 2])
            await asyncio.sleep(0.05)
            assert "front_windows" not in s.state

    asyncio.run(run())
