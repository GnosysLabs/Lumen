"""Accessibility element tables from the client (`ax.elements`, PROTOCOL.md).

The client reads the target app's accessibility tree into a numbered table
(id, role, name, value, enabled, rect in the frame's pixels) and pushes it
when it changes. The planner gets it next to the screenshot and may act on an
element by id (`press #12`, `type #7 "Jev"`, `focus #3`) instead of guessing
pixels. The client re-reads the element before acting and refuses with
`stale_target` when its role, name or frame changed since the table.

Privacy: tables are accepted only from a client that limits capture and input
to one target app; the client reads only that app's process. Elements whose
centre is outside the frame are dropped here as well, so nothing the
screenshot does not show reaches a model through the table.
"""

from __future__ import annotations

import asyncio
import time
from dataclasses import dataclass, field
from typing import Any

from .commands import element_name, element_role, quote

MAX_ELEMENTS = 150  # what the prompt may carry; the client sends at most this many
MAX_WIRE_ELEMENTS = 300  # a table longer than this is refused outright
MAX_TEXT = 200
PROMPT_VALUE_CHARS = 60
TEXT_KEYS = ("title", "label", "placeholder", "id", "value")
ACTIONABLE = {
    "AXButton",
    "AXCheckBox",
    "AXRadioButton",
    "AXMenuItem",
    "AXMenuButton",
    "AXPopUpButton",
    "AXLink",
    "AXDisclosureTriangle",
    "AXTab",
    "AXTextField",
    "AXTextArea",
    "AXSearchField",
    "AXComboBox",
    "AXCell",
    "AXRow",
    "AXSlider",
    "AXIncrementor",
    "AXColorWell",
}


def _clean_text(v: Any) -> str | None:
    """One line of printable text, capped; None when empty or not a string."""
    if not isinstance(v, str):
        return None
    s = " ".join("".join(ch if ch.isprintable() else " " for ch in v).split())
    return s[:MAX_TEXT] or None


def _int(v: Any) -> int | None:
    return v if type(v) is int and -(2**31) <= v < 2**31 else None


@dataclass
class ElementTable:
    table: str  # the client's id for this table; element commands carry it back
    frame_seq: int
    width: int  # the frame size the rects are in
    height: int
    elements: dict[int, dict]
    truncated: bool = False
    t: float = field(default_factory=time.monotonic)
    app: str | None = None  # whose elements these are (the target, or the app in front)

    def get(self, n: int) -> dict | None:
        return self.elements.get(n)

    def __len__(self) -> int:
        return len(self.elements)

    def fits(self, width: int, height: int) -> bool:
        return (self.width, self.height) == (width, height)

    def lines(self, space: str = "pixels", limit: int = MAX_ELEMENTS) -> list[str]:
        """Compact prompt lines: `#2 button "Search" @734,144`.

        The point is the element's centre in the coordinate space the model
        writes (pixels or the 0-1000 grid), so it can match ids to the image.
        """
        out = []
        for n, el in list(self.elements.items())[:limit]:
            cx, cy = el["x"] + el["w"] // 2, el["y"] + el["h"] // 2
            if space == "norm1000":
                cx, cy = round(cx * 1000 / max(1, self.width)), round(cy * 1000 / max(1, self.height))
            name = element_name(el)
            line = f"#{n} {element_role(el)}"
            if name:
                line += " " + quote(name[:PROMPT_VALUE_CHARS])
            value = el.get("value")
            if value and value != name:
                line += " = " + quote(value[:PROMPT_VALUE_CHARS])
            if el.get("enabled") is False:
                line += " (disabled)"
            out.append(f"{line} @{cx},{cy}")
        return out

    def state_text(self, limit: int = 40) -> str:
        """Names and values for a decision question ("App state ...")."""
        parts = []
        for el in list(self.elements.values())[:limit]:
            name, value = element_name(el), el.get("value")
            if not (name or value):
                continue
            s = f"{element_role(el)} {quote(name[:40])}" if name else element_role(el)
            if value and value != name:
                s += f" = {quote(value[:PROMPT_VALUE_CHARS])}"
            parts.append(s)
        return "; ".join(parts)


def describe(el: dict) -> str:
    """`button "Send"`, `checkbox "Bold" = "1"`: what an element is, in words
    that stay the same from one turn to the next (its #N does not)."""
    name, value = element_name(el), el.get("value")
    s = element_role(el) + (" " + quote(name[:PROMPT_VALUE_CHARS]) if name else "")
    if value and value != name:
        s += " = " + quote(value[:PROMPT_VALUE_CHARS])
    return s


MAX_CHANGES = 8
SAME_VIEW = 0.8  # share of elements two tables have in common to count as the same view


def _key(el: dict) -> tuple[str, str]:
    """Who an element is across reads: role and name. An element with no name
    (a plain text) is known by its text instead; matching those by position
    made every shifted line of a chat look like a changed one."""
    return element_role(el), element_name(el) or "=" + (el.get("value") or "")


def _groups(t: ElementTable) -> dict[tuple[str, str], list[dict]]:
    out: dict[tuple[str, str], list[dict]] = {}
    for el in t.elements.values():
        out.setdefault(_key(el), []).append(el)
    return out


def overlap(a: ElementTable, b: ElementTable) -> float:
    """Share of elements (by role and name) two tables have in common, 0..1."""
    ga, gb = _groups(a), _groups(b)
    common = sum(min(len(v), len(gb.get(k, []))) for k, v in ga.items())
    return common / max(1, len(a.elements), len(b.elements))


def table_changes(before: ElementTable, after: ElementTable, limit: int = MAX_CHANGES) -> list[str]:
    """What changed in the app between two tables: values that changed,
    elements that appeared or went away, and elements that became disabled or
    enabled. [] means the accessibility tree shows no change at all.

    Elements are matched by role and name, not by #N (renumbered every read)
    or position (the layout shifts when something is added)."""
    b, a = _groups(before), _groups(after)
    appeared, gone, changed, disabled, enabled = [], [], [], [], []
    for k in list(b) + [k for k in a if k not in b]:
        old, new = b.get(k, []), a.get(k, [])
        if len(new) > len(old):
            appeared += [(el, describe(el)) for el in new[len(old):]]
        elif len(old) > len(new):
            gone += [(el, describe(el)) for el in old[len(new):]]
        for o, n in zip(old, new):
            if (o.get("value") or "") != (n.get("value") or ""):
                was = quote((o.get("value") or "")[:PROMPT_VALUE_CHARS])
                changed.append((n, f"{describe(n)} (was {was})"))
            if o.get("enabled", True) != n.get("enabled", True):
                (enabled if n.get("enabled", True) else disabled).append(describe(n))
    def controls_first(items: list[tuple[dict, str]]) -> list[str]:
        return [d for el, d in sorted(items, key=lambda it: it[0].get("role") not in ACTIONABLE)]

    out = (
        [f"changed: {d}" for d in controls_first(changed)]
        + [f"appeared: {d}" for d in controls_first(appeared)]
        + [f"gone: {d}" for d in controls_first(gone)]
    )
    more = len(out) - limit
    out = out[:limit] + ([f"and {more} more"] if more > 0 else [])
    for words, names in (("now disabled", disabled), ("now enabled", enabled)):
        if names:
            counts: dict[str, int] = {}
            for d in names:
                counts[d] = counts.get(d, 0) + 1
            shown = [d + (f" x{c}" if c > 1 else "") for d, c in list(counts.items())[:3]]
            rest = len(counts) - 3
            out.append(f"{words}: " + ", ".join(shown) + (f" and {rest} more" if rest > 0 else ""))
    return out


def parse_table(data: dict) -> ElementTable:
    """Validate an `ax.elements` payload. Raises ValueError when malformed.

    Keeps elements whose centre lies inside the frame and caps the table at
    MAX_ELEMENTS in the client's order (actionable and enabled first).
    """
    table, seq, frame, els = data.get("table"), data.get("frame_seq"), data.get("frame"), data.get("elements")
    if not (isinstance(table, str) and 0 < len(table) <= 64 and table.isprintable()):
        raise ValueError("invalid element table id")
    if _int(seq) is None or seq < 0:
        raise ValueError("invalid element table frame_seq")
    if not (isinstance(frame, list) and len(frame) == 2 and all(_int(v) is not None and v > 0 for v in frame)):
        raise ValueError("invalid element table frame size")
    if not isinstance(els, list) or len(els) > MAX_WIRE_ELEMENTS:
        raise ValueError("invalid or oversized element list")
    w, h = frame
    out: dict[int, dict] = {}
    for e in els:
        if not isinstance(e, dict):
            raise ValueError("invalid element")
        n, role = _int(e.get("n")), _clean_text(e.get("role"))
        box = [_int(e.get(k)) for k in ("x", "y", "w", "h")]
        if n is None or n < 1 or role is None or None in box or n in out:
            raise ValueError("invalid element")
        x, y, ew, eh = box
        if ew <= 0 or eh <= 0 or not (0 <= x + ew // 2 < w and 0 <= y + eh // 2 < h):
            continue  # not on the frame: the model cannot see it, so it does not get it
        el: dict[str, Any] = {"role": role[:64], "x": x, "y": y, "w": ew, "h": eh}
        for k in TEXT_KEYS:
            v = _clean_text(e.get(k))
            if v:
                el[k] = v
        if e.get("enabled") is False:
            el["enabled"] = False
        out[n] = el
        if len(out) >= MAX_ELEMENTS:
            break
    capped = len(out) >= MAX_ELEMENTS and len(els) > len(out)
    app = _clean_text(data.get("app"))
    return ElementTable(table, seq, w, h, out, truncated=data.get("truncated") is True or capped,
                        app=app[:80] if app else None)


class ElementStore:
    """The newest table from the client, and a way to wait for one that
    matches a frame (the client reads AX right after it sends the frame)."""

    def __init__(self) -> None:
        self.latest: ElementTable | None = None
        self._changed = asyncio.Event()  # frame updates, including unchanged tables
        self._replaced = asyncio.Event()  # Live lookups wait for new contents only
        self.received = 0

    def put(self, table: ElementTable) -> None:
        self.latest = table
        self.received += 1
        self._changed.set()
        self._replaced.set()

    def receive(self, data: dict) -> None:
        """An `ax.elements` payload: a full table, or `unchanged: true` saying
        the table it names still holds for a newer frame."""
        if data.get("unchanged") is True:
            t, seq, frame = self.latest, data.get("frame_seq"), data.get("frame")
            if (
                t is not None
                and data.get("table") == t.table
                and _int(seq) is not None
                and frame == [t.width, t.height]
            ):
                t.frame_seq = max(t.frame_seq, seq)
                self.received += 1
                self._changed.set()
            return
        self.put(parse_table(data))

    def clear(self) -> None:
        self.latest = None

    def for_frame(self, width: int, height: int) -> ElementTable | None:
        t = self.latest
        return t if t is not None and t.fits(width, height) else None

    async def next_table(self, previous: ElementTable | None) -> ElementTable:
        """Wait for new contents. An `unchanged` update only advances frame_seq."""
        while self.latest is None or self.latest is previous:
            self._replaced.clear()
            await self._replaced.wait()
        return self.latest

    async def wait_for(self, seq: int, width: int, height: int, timeout: float = 0.3) -> ElementTable | None:
        """The newest table for this frame size, waiting (bounded) for one
        read at or after frame `seq` when the newest is older."""
        loop = asyncio.get_running_loop()
        end = loop.time() + timeout
        while True:
            t = self.latest
            if t is not None and t.frame_seq >= seq:
                break
            left = end - loop.time()
            if left <= 0 or self.received == 0:
                break
            self._changed.clear()
            try:
                await asyncio.wait_for(self._changed.wait(), left)
            except TimeoutError:
                break
        return self.for_frame(width, height)
