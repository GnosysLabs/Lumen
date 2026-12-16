"""Fast models often act and write done in the same reply. When that done is
set aside for another look (the local checker needs a new screenshot, a
checker vetoes it or gives no answer), they replayed the whole finished task.
The actions that already ran and changed the screen are not run again."""

import asyncio

from lumen.act.executor import Executor
from lumen.act.quartz import DryRunBackend
from lumen.brain import Brain, BrainConfig
from lumen.capture.ring import FrameRing
from lumen.clock import SessionClock
from lumen.decide.fake import FakeDecider
from lumen.providers.fake import FakeProvider
from lumen.safety.gate import SafetyGate
from lumen.safety.killswitch import KillSwitch
from lumen.types import DisplayGeometry, Frame

DISPLAY = DisplayGeometry(1, 0, 0, 1512, 982, 2.0)


class ScreenBackend(DryRunBackend):
    """A screen that reacts: every click or typed text shows a new frame."""

    def __init__(self, ring: FrameRing, clock: SessionClock, reacts: bool = True) -> None:
        super().__init__()
        self.ring, self.clock, self.reacts = ring, clock, reacts

    def post(self, e) -> None:
        super().post(e)
        if self.reacts and e.kind in ("mouse_up", "key_up", "text"):
            self.ring.push(Frame(b"\xff\xd8new", 1280, 831, self.clock.now(), display=DISPLAY))


def make(scripts, decider, reacts=True, **cfg):
    clock = SessionClock()
    ring = FrameRing()
    ring.push(Frame(b"\xff\xd8jpeg", 1280, 831, clock.now(), display=DISPLAY))
    backend = ScreenBackend(ring, clock, reacts)
    ks = KillSwitch()
    provider = FakeProvider(script=scripts, chunk=50)
    brain = Brain(
        provider=provider,
        decider=decider,
        ring=ring,
        executor=Executor(backend, clock, ks),
        gate=SafetyGate(decider),
        clock=clock,
        killswitch=ks,
        config=BrainConfig(max_turns=5, dry_run=False, app_response_timeout_s=0.05, early_done_threshold=None),
        printer=lambda msg: None,
    )
    return brain, provider, backend


def clicks(backend):
    return sum(e.kind == "mouse_down" for e in backend.posted)


SEND = 'click 600 700\ntype "See you at 6"\npress return\ndone "sent"\n'
REPLAY = 'click 600 700\ntype "See you at 6"\npress return\n'


def test_local_checker_a_replay_of_the_finished_task_is_skipped_and_it_is_done():
    from lumen.decide.local import LocalDecider

    brain, provider, backend = make([SEND, REPLAY, 'done "sent"\n'], LocalDecider())
    result = asyncio.run(brain.run("Message Sam: See you at 6"))
    assert clicks(backend) == 1
    assert result.status == "done" and result.summary == "sent"
    assert "already ran and changed the screen" in provider.calls[1]["messages"][-1].content


def test_checker_veto_a_replay_is_skipped():
    decider = FakeDecider({"risk": 0, "step_done": 0.1})
    brain, provider, backend = make([SEND, REPLAY, 'done "sent"\n'], decider)
    result = asyncio.run(brain.run("Message Sam: See you at 6"))
    assert clicks(backend) == 1
    assert result.status == "done"


def test_a_new_step_after_the_set_aside_done_still_runs():
    scripts = [SEND, 'click 600 700\nclick 40 40\n', 'done "sent and archived"\n']
    brain, provider, backend = make(scripts, FakeDecider({"risk": 0, "step_done": 0.1}))
    result = asyncio.run(brain.run("Message Sam, then archive the chat"))
    assert clicks(backend) == 2  # the repeat was skipped, the new click ran
    assert result.status == "done"


def test_when_the_screen_did_not_change_a_retry_is_allowed():
    decider = FakeDecider({"risk": 0, "step_done": 0.1})
    brain, provider, backend = make(['click 600 700\ndone "opened"\n', "click 600 700\n", 'done "opened"\n'],
                                    decider, reacts=False)
    asyncio.run(brain.run("Open the chat"))
    assert clicks(backend) == 2
