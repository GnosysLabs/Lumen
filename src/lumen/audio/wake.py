"""The "Lumen" wake word for hands-free listening.

Only a phrase that starts with the name counts ("Lumen, open Safari", "Hey
Lumen, what time is it?"): a mention later in a sentence is conversation, not a
request. Transcribers sometimes spell the name a little differently, so close
spellings count too.
"""

from __future__ import annotations

import re

NAMES = ("lumen", "lumens", "lumin", "luman", "lumon", "loomen", "lumine", "lumena")
_GREETING = r"(?:(?:hey|hi|hello|ok|okay|yo|oh)[\s,]+)?"
_WAKE = re.compile(
    r"^\W*" + _GREETING + r"(?:" + "|".join(NAMES) + r")\b[\s,.!?:;\-–—]*",
    re.IGNORECASE,
)


def strip_wake(text: str) -> tuple[bool, str]:
    """(said the wake word first, the request after it). The request is ""
    when only the name was said ("Lumen.")."""
    m = _WAKE.match(text or "")
    if not m:
        return False, text
    rest = text[m.end():].strip()
    if rest:
        rest = rest[0].upper() + rest[1:]
    return True, rest
