"""Decider contract: bounded, typed judgments answered by a fast backend.

Backends: OpenAI Decisions API (`openai:<model>`), structured output on any
provider (`structured:<provider spec>`), TypeSafe Jev (`jev:...`), and the
offline `local` heuristic decider in `decide/local.py`.

Adapter convention: each backend module exposes
`create(spec_rest: str, config) -> Decider`, where `spec_rest` is the decider
string after the first colon (for "structured:openrouter:x/y" it is
"openrouter:x/y").
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Literal, Protocol, Sequence, runtime_checkable

from ..types import Frame

__all__ = [
    "Question",
    "Answer",
    "Decider",
    "Frame",
    "addressed_to_agent",
    "target",
    "step_done",
    "risk",
    "needs_replan",
]


@dataclass
class Question:
    name: str
    kind: Literal["predicate", "choice", "score"]
    instructions: str
    options: list[str] | None = None  # for choice
    levels: int | None = None  # for score (2-10)


@dataclass
class Answer:
    name: str
    kind: str
    probability: float | None = None  # predicate
    choice: str | None = None  # choice
    probabilities: dict[str, float] | None = None
    score: float | None = None  # score (0 .. levels-1; may be fractional)
    latency_ms: float = 0.0
    backend: str = ""
    confidence: float | None = None  # choice confidence when the backend reports it (Decisions API)


@runtime_checkable
class Decider(Protocol):
    name: str

    async def decide(
        self,
        questions: list[Question],
        *,
        text: str = "",
        images: Sequence[Frame] = (),
        state: dict | None = None,
    ) -> list[Answer]: ...


# The five standard questions. Builders keep wording in one place
# so every backend sees identical instructions.


def addressed_to_agent() -> Question:
    return Question(
        name="addressed_to_agent",
        kind="predicate",
        instructions=(
            "Is this transcript chunk a request or instruction addressed to the computer "
            "assistant (as opposed to background talk, a phone call, or the user talking "
            "to someone else)?"
        ),
    )


def target(options: list[str]) -> Question:
    return Question(
        name="target",
        kind="choice",
        instructions=(
            "The user referred to something on screen (for example 'this' or 'that'). "
            "Which candidate element do they most likely mean?"
        ),
        options=options,
    )


def step_done() -> Question:
    return Question(
        name="step_done",
        kind="predicate",
        instructions=(
            "Looking at the latest screenshot, is the user's task fully done, exactly as asked? "
            "Judge the end state the task names, not progress toward it: if the task is to open "
            "an item's page, that page must be showing, not a list where the item can be seen; "
            "if it is to send something, it must have been sent. When the task is to tell, ask or "
            "message someone or another app or agent to do something, it is done once the message is "
            "sent; the recipient doing that work is not part of the task. Answer no when a step is left."
        ),
    )


def risk(levels: int = 5) -> Question:
    return Question(
        name="risk",
        kind="score",
        instructions=(
            "Would executing this computer action right now do something irreversible and "
            "high-risk that the user's task did NOT ask for? High only for: sending a message, "
            "email or post (pressing Send, or Return in a message box), deleting files or data, "
            "purchases and payments, entering a password or other credentials, when the task "
            "does not call for that kind of action. When the task asks for it (\"send Bob the "
            "report\", \"delete these files\", \"buy it\", \"submit the form\"), it is low: "
            "the user already decided. Everything else is low too, even when it changes "
            "something: opening, navigating, scrolling, typing into ordinary fields, editing "
            "a draft, saving, closing or quitting an app, dragging, copying, pasting."
        ),
        levels=levels,
    )


def needs_replan() -> Question:
    return Question(
        name="needs_replan",
        kind="predicate",
        instructions=(
            "The first image is the screen the planner is looking at; the last image is the "
            "screen now. Did something NEW appear or change between them that makes the "
            "plan in the text wrong (a dialog, error, login wall or a different app that was "
            "not in the first image)? Anything already in the first image does not count: "
            "the planner has seen it."
        ),
    )
