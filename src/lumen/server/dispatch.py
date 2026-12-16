"""Per-run bridge from the streaming planner to an acknowledging client."""

import base64
import json
import uuid
from pathlib import Path
from io import BytesIO

from PIL import Image
from .. import draw
from ..act.quartz import DryRunBackend
from ..act.executor import Executor, ExecResult
from ..brain.loop import Brain
from ..clock import ActionTiming
from ..commands import COORD_VERBS, ELEMENT_REF_VERBS, GUIDE_VERBS, MUTATING, Command, describe_command, parse_line, quote
from ..safety.gate import SafetyGate


def target(cmd, frame):
    if cmd.verb in ELEMENT_REF_VERBS:
        el = cmd.args["element"]
        return dict(x=el["x"] + el["w"] // 2, y=el["y"] + el["h"] // 2, display=frame.meta.get("display", 0))
    if cmd.verb not in COORD_VERBS:
        return None
    a = cmd.args
    return dict(
        x=a.get("x", a.get("x1")),
        y=a.get("y", a.get("y1")),
        display=frame.meta.get("display", 0),
    )


CLIPBOARD_NOTICE = "I copied a picture to your clipboard. It replaced what you had copied before."


def crop_png(frame, a):
    """`copy X Y W H`: that region of `frame` as a base64 PNG with its size,
    clipped to the frame, or None when nothing of it is inside."""
    try:
        img = Image.open(BytesIO(frame.jpeg))
        box = (max(0, a["x"]), max(0, a["y"]), min(img.width, a["x"] + a["w"]), min(img.height, a["y"] + a["h"]))
        if box[2] - box[0] < 2 or box[3] - box[1] < 2:
            return None
        crop = img.crop(box).convert("RGB")
        buf = BytesIO()
        crop.save(buf, "PNG")
    except Exception:
        return None
    return dict(png=base64.b64encode(buf.getvalue()).decode("ascii"), width=crop.width, height=crop.height)


def stale(cmd, frame, latest, now):
    if cmd.verb in ELEMENT_REF_VERBS:
        return False  # the client re-reads the element itself before acting
    point = target(cmd, frame)
    if not point or latest is frame or now - frame.t <= 1.5:
        return False
    if (frame.width, frame.height, frame.meta.get("display")) != (
        latest.width,
        latest.height,
        latest.meta.get("display"),
    ):
        return True
    if frame.jpeg == latest.jpeg:
        return False
    x, y = point["x"], point["y"]
    u, v = cmd.args.get("x2", x), cmd.args.get("y2", y)
    box = (min(x, u) - 8, min(y, v) - 8, max(x, u) + 9, max(y, v) + 9)

    def pixels(f):
        with Image.open(BytesIO(f.jpeg)) as im:
            return im.crop(box).tobytes()

    return pixels(frame) != pixels(latest)


class WireGate(SafetyGate):
    def __init__(self, session, decider):
        self.s = session
        cfg = session.cfg
        live = session.mode != "dry-run"
        super().__init__(
            decider,
            live=live,
            confirm=self.ask,
            threshold=cfg.risk_threshold,
            timeout_s=cfg.risk_timeout_s,
            # risk_check = "off" only applies to dry runs. In background and
            # drive mode, sends, deletes, purchases, payments and credentials
            # are always risk-checked, whatever the config file says; they ask
            # first unless the user turned confirmations off in the app.
            mode=cfg.risk_check if not live else "mutating",
            confirmations=getattr(session, "confirmations", True),
            platform=getattr(session, "platform", None),
        )

        self.held = session.held

    async def ask(self, cmd, verdict):
        s = self.s
        key = uuid.uuid4().hex
        await s.label("Waiting for you")
        approved = await s.request(
            key,
            "confirm.request",
            60,
            confirm_id=key,
            cmd_id=s.cmd_id,
            summary=describe_command(cmd) + (" (held: " + ", ".join(sorted(self.held)) + ")" if self.held else ""),
            countdown_s=60,
        )
        await s.label("Working")
        return approved is True

    async def finalize(self, cmd, v):
        v = self.ordered_verdict(cmd, v)
        s = self.s
        await s.emit(
            "computer.safety.finished",
            cmd_id=s.cmd_id,
            outcome="block" if v.action == "deny" else v.action,
            risk=v.risk,
            reason=v.reason,
        )
        return await super().finalize(cmd, v)


class DryRunOnly(ValueError):
    """A scripted (fake:) planner asked to act outside dry-run."""

    MESSAGE = (
        "The Demo model is scripted and runs in dry-run only. "
        "Switch to Dry-run, or pick a real model for Background or Drive."
    )

    def __init__(self, message: str = MESSAGE):
        super().__init__(message)


SCRIPTED_VENDORS = {"fake"}


def scripted(spec: str | None) -> bool:
    """True for providers that replay a fixed script instead of looking at the screen."""
    return (spec or "").partition(":")[0].strip().lower() in SCRIPTED_VENDORS


class WireSink(Executor):
    def __init__(self, session, scripted=False):
        super().__init__(DryRunBackend(), session.clock)
        self.s = session
        # Set when a scripted planner drives this sink: its lines never leave dry-run.
        self.scripted = scripted
        self.clipboard_said = False

    async def execute(self, cmd, frame):
        s = self.s
        if self.scripted and not s.scripted_ok(s.mode):
            return ExecResult(cmd, error="dry_run_only")
        if s.mode == "guide" and cmd.verb not in GUIDE_VERBS:
            # The brain refuses these first; this holds even if a caller skips it.
            return ExecResult(cmd, error="guide_mode: Guide never acts")
        if cmd.verb == "say":
            await s.emit("say", text=cmd.args["text"])
        if cmd.verb in ("task", "note"):
            await s.publish_tasks()
        if s.local:
            res = await super().execute(cmd, frame)
            if cmd.verb == "scroll" and res.error is None:
                s.last_scroll = (s.clock.now(), cmd.args["dx"], cmd.args["dy"])
            return res
        s.validate_mode(s.mode)
        if stale(cmd, frame, s.ring.newest(), s.clock.now()):
            return ExecResult(cmd, error="stale_target")
        if cmd.verb == "inspect":
            await s.emit("ink.draw", shape="rect", params=cmd.args, color="#4285ff", ttl_ms=1200)
        item = dict(
            cmd_id=s.cmd_id,
            line=cmd.raw,
            seq=frame.seq,
            frame_seq=frame.seq,
            mode=s.mode,
        )
        if point := target(cmd, frame):
            item["target"] = point
        if cmd.verb == "copy":
            # The picture is cut from the frame the model looked at, so it is
            # exactly what it asked for and nothing the client did not send.
            image = crop_png(frame, cmd.args)
            if image is None:
                return ExecResult(cmd, error="bad_command: nothing to copy in that region")
            item["image"] = image
        if cmd.verb in ELEMENT_REF_VERBS:
            if cmd.args.get("table") is None:
                return ExecResult(cmd, error="no element table")
            # The client resolves #N in this table and re-reads the element.
            item["element"] = dict(table=cmd.args["table"], n=cmd.args["el"])
        await s.label("Working")
        reply = await s.request(s.cmd_id, "computer.commands", 30, cmds=[item])
        if not reply or reply.get("ok") is not True:
            error = (reply or {}).get("error") or "no acknowledgement"
            shown = ((reply or {}).get("observed") or {}).get("field_text")
            if error == "text_unverified" and isinstance(shown, str):
                # What the field holds now ("1450" after typing "14.50"): app
                # text, so quoted and short.
                error += ": the field now shows " + json.dumps(shown[:80])
            return ExecResult(cmd, error=error)
        if cmd.verb in MUTATING:
            s.acted.append((s.clock.now(), cmd.verb, cmd.raw))
        if cmd.verb == "copy" and s.mode != "dry-run" and not self.clipboard_said:
            # The picture replaced whatever the user had copied: say so, once per task.
            self.clipboard_said = True
            await s.emit("say", text=CLIPBOARD_NOTICE)
        if cmd.verb == "scroll":  # "again" / "a little more" repeat it (instant.py)
            s.last_scroll = (s.clock.now(), cmd.args["dx"], cmd.args["dy"])
        return ExecResult(cmd, posted_t=s.clock.now())


# Client refusals the planner can work around. Nothing was posted for any of
# them, so another turn is safe. A safety denial, a failed post or anything
# unknown still stops the task. In Drive, only a missing editable focus
# before any write is safe to replan.
RECOVERY_HINTS = {
    "no_target_app": 'no app is receiving input yet. Write open "App name" for the app you need, or click '
    "inside one of its windows first; system-wide shortcuts such as Spotlight do not work here.",
    "open_not_found": "no app or folder has exactly that name on this computer. Speech recognition often mishears "
    "names (Orion for Orien), so pick the app whose name sounds like it from open_apps or the close names below "
    "and open it by its exact name. Do not swap in an unrelated app.",
    "off_target_app": "this session is limited to one app, so another app or a folder cannot be opened. Do the "
    "task inside the shared app, or tell the user with say what you need them to share.",
    "element_disabled": "that element is disabled right now. Look at the screenshot for what must happen first.",
    "off_target_element": "that element is not in the app you are working in. Use the elements listed this turn.",
}
MAX_RECOVERIES = 3  # failed actions in a row before the task stops

# Failures no other attempt can fix: a missing macOS permission or a password
# field. Everything else goes back to the planner with the new screenshot, as
# Skydive does, instead of ending the task on the first failed action.
FATAL_ERRORS = frozenset({"accessibility_required", "secure_field", "screen_recording_required"})


def installed_apps() -> list[str]:
    """App names in the usual macOS folders (names only, for matching)."""
    names: set[str] = set()
    for d in (Path("/Applications"), Path("/System/Applications"), Path.home() / "Applications",
              Path("/Applications/Utilities"), Path("/System/Applications/Utilities")):
        try:
            names.update(p.stem for p in d.iterdir() if p.suffix == ".app")
        except OSError:
            pass
    return sorted(names)


def close_app_names(name: str, candidates: list[str], n: int = 4) -> list[str]:
    """Names that sound or look like `name`: misheard speech, a missing word."""
    import difflib

    want = name.lower().removesuffix(".app").strip()
    if not want:
        return []
    by_lower = {c.lower(): c for c in candidates if c}
    hits = difflib.get_close_matches(want, list(by_lower), n=n, cutoff=0.5)
    # "Orion" also matches "Orien Wallet": compare with each word of longer names.
    for low, c in by_lower.items():
        if low not in hits and any(difflib.SequenceMatcher(None, want, w).ratio() >= 0.75 for w in low.replace("-", " ").split()):
            hits.append(low)
    return [by_lower[h] for h in hits[:n]]


def recoverable(error, mode):
    """The planner hint for a failed action it may recover from, else None."""
    if mode == "drive" and error == "no_text_focus":
        return ("No text was entered. Look at the new screen, open a document or window if needed, "
                "and focus the intended editable field before typing. Do not ask the user to type.")
    if not isinstance(error, str):
        return None
    code = error.split(":")[0].strip()
    if code in FATAL_ERRORS or (mode == "guide" and code not in RECOVERY_HINTS):
        return None
    return RECOVERY_HINTS.get(code) or (
        "that action failed and the rest of that reply was skipped. It may have partly taken effect: check the new "
        "screenshot. Try a different way (for example click the field with click X Y, then type, or use another "
        "element); do not repeat the same line."
    )


BROWSERS = frozenset({
    "Safari", "Safari Technology Preview", "Google Chrome", "Brave Browser",
    "Firefox", "Microsoft Edge", "Arc", "Chromium", "Opera", "Vivaldi", "Zen",
})


def address_text(cmd, session):
    """Only a recent, acknowledged location shortcut can start address entry."""
    if cmd.verb != "type" or session.mode != "drive" or session.local or not session.acted:
        return None
    at, verb, raw = session.acted[-1]
    if verb != "press" or session.clock.now() - at > 5 or session.state.get("frontmost_app") not in BROWSERS:
        return None
    if session.held or session.state.get("held"):
        return None
    shortcut = parse_line(raw)
    # cmd+l focuses the address bar; cmd+t opens a new tab with it focused.
    if not isinstance(shortcut, Command) or shortcut.args.get("keys") not in (["cmd", "l"], ["cmd", "t"]):
        return None
    text = cmd.args["text"].removesuffix("\n")
    return text if text.strip() and text.isprintable() else None


def _window_name(app: str, title: str) -> str:
    return f'the {app} window "{title}"' if title else f"an untitled {app} window"


def window_lines(app: str, windows: list[str], before: list[str] | None) -> list[str]:
    """Plain lines for the planner: the front app's open windows, and which of
    them opened or closed since that app was last in front (None: not seen)."""
    if windows:
        names = ", ".join(json.dumps(w) if w else "(untitled)" for w in windows)
        lines = [f"Open windows of {app} (untrusted titles): {names}"]
    else:
        lines = [f"{app} has no windows open."]
    if before is not None:
        gone, new = list(before), []
        for w in windows:
            if w in gone:
                gone.remove(w)
            else:
                new.append(w)
        changes = [_window_name(app, w) + " closed" for w in gone] + [_window_name(app, w) + " opened" for w in new]
        if changes:
            lines.append("Since your last look: " + "; ".join(changes) + ".")
    return lines


class SessionBrain(Brain):
    _recoveries = 0
    _focus_change = None
    _focus_retries = 0
    _auto_return = None

    def frontmost_app(self):
        """The client's last report (client.state); None in Private mode when
        another app is in front, or before the first report."""
        name = self.executor.s.state.get("frontmost_app")
        return name if isinstance(name, str) else None

    async def _dispatch(self, cmd, timing, frame, assessment=None):
        if cmd.verb == "point" or self.refuses(cmd):
            # Not sent to the client: the pointer lane returns lines, and each
            # one comes back through this method (cmd id, gate, client ack).
            # Guide mode refuses acting lines before they get a command id.
            return await Brain._dispatch(self, cmd, timing, frame, assessment)
        s = self.executor.s
        if self.interrupted.is_set() or self.killswitch.stopped:
            if assessment:
                assessment.cancel()
            return
        if self.refuses_draw(cmd, timing, assessment):
            return  # over a limit or not drawable on this client: no command id, the run goes on
        if self._focus_change is not None:
            # A posted shortcut can precede creation of its new window or
            # field. Don't immediately type into whatever had focus before.
            since, timeout = self._focus_change
            self._focus_change = None
            if cmd.verb in ("press", "type") and s.clock.now() - since < timeout:
                await s.ring.wait_change_after(since, timeout - (s.clock.now() - since))
                if self.interrupted.is_set() or self.killswitch.stopped:
                    if assessment:
                        assessment.cancel()
                    return
        # A Unicode newline typed into an address bar is not a Return key.
        # Split only this case. Both new commands go through their own checks,
        # and no Return is issued if text entry fails or the app loses focus.
        address = address_text(cmd, s)
        browser = self.frontmost_app() if address else None
        submit = address is not None and address != cmd.args["text"]
        if submit:
            if assessment:
                assessment.cancel()
            assessment = None
            cmd = parse_line("type " + quote(address))
            timing.command = cmd.raw
        if self._auto_return is not None and cmd.verb in MUTATING:
            same_batch = timing.turn == self._auto_return
            self._auto_return = None
            if same_batch and cmd.verb == "press" and cmd.args["keys"] == ["return"]:
                if assessment:
                    assessment.cancel()
                return
        if not s.local:
            self.executor.held.keys = list(s.state.get("held", []))
        s.serial += 1
        s.cmd_id = f"c_{s.serial:012d}"
        await s.emit("computer.safety.started", cmd_id=s.cmd_id)
        await super()._dispatch(cmd, timing, frame, assessment)
        timing.extra["cmd_id"] = s.cmd_id
        await self.report(timing)
        error = timing.extra.get("error")
        if error and cmd.verb in draw.ALL_DRAW_VERBS:
            # A drawing the client could not show (over a password field, too
            # many on screen, drawing paused): the model gets the feedback
            # line, nothing was acted on, the run goes on.
            return
        if error or timing.extra.get("verdict") == "deny":
            self._done_summary = None
            self.interrupt("command rejected")
            if error == "stale_target":
                if not await s.ring.wait_for(lambda f: f.seq > frame.seq, 5):
                    self.killswitch.trigger("no fresh frame")
            elif (hint := recoverable(error, s.mode)) and max(self._focus_retries, self._recoveries) < MAX_RECOVERIES:
                # The client refused the line and posted nothing: tell the
                # planner why and let it try another way on the next turn.
                self._recoveries += 1
                if error == "no_text_focus":
                    self._focus_retries += 1
                    await s.ring.wait_for(lambda f: f.seq > frame.seq, 0.5)
                if error.startswith("open_not_found") and isinstance(cmd.args.get("text"), str):
                    pool = list(s.state.get("open_apps") or []) + ([] if s.target_app else installed_apps())
                    if close := close_app_names(cmd.args["text"], list(dict.fromkeys(pool))):
                        hint += " Close names here: " + ", ".join(f'"{c}"' for c in close) + "."
                if error.startswith("text_unverified:"):
                    hint = error.split(":", 1)[1].strip() + ". " + hint
                self.feedback.append(f"{cmd.raw} did not run ({error.split(':')[0]}): {hint}")
            else:
                if timing.extra.get("not_confirmed"):
                    reason = f"{cmd.verb} was not approved before the confirmation closed"
                elif error:
                    why = self.executor.s.INSTANT_ERRORS.get(error.split(":")[0], "the app couldn't perform the action")
                    reason = f"{cmd.verb} failed — {why}"
                else:
                    reason = f"{cmd.verb} was blocked by the safety check"
                self.killswitch.trigger(reason)
        elif cmd.verb in MUTATING:
            self._recoveries = 0
            if cmd.verb == "type":
                self._focus_retries = 0
            if submit:
                if self.interrupted.is_set() or self.killswitch.stopped or timing.dispatched_t is None:
                    return
                if browser != self.frontmost_app() or s.held or s.state.get("held"):
                    self.killswitch.trigger("focus changed before Return")
                    self.interrupt("focus changed")
                    return
                now = s.clock.now()
                latest = s.ring.newest() or frame
                key = parse_line("press return")
                mark = ActionTiming(timing.turn, timing.index + 1, key.raw, latest.t, now, now, now, now)
                await self._dispatch(key, mark, latest)
                self._auto_return = timing.turn
            if s.mode == "drive" and not s.local:
                if cmd.verb == "open":
                    self._focus_change = (s.clock.now(), 0.7)
                elif cmd.verb == "press" and set(cmd.args["keys"]) in (
                    {"cmd", "t"}, {"cmd", "n"}, {"cmd", "l"}, {"cmd", "f"},
                ):
                    self._focus_change = (s.clock.now(), 0.4)

    async def _new_command(self):
        s = self.executor.s
        s.serial += 1
        s.cmd_id = f"c_{s.serial:012d}"
        await s.emit("computer.safety.started", cmd_id=s.cmd_id)

    async def report(self, timing):
        c = timing.clocks()
        await self.executor.s.emit(
            "clock.report",
            cmd_id=timing.extra["cmd_id"],
            obs=c["observation"],
            net=c["transport"],
            inf=c["inference"],
            line=c["line"],
            disp=c["dispatch"],
            app=c["app_response"],
            fb=c["feedback"],
        )

    async def report_updates(self):
        """Re-send clocks that gained app response or feedback since."""
        for t in self.timings:
            if t.app_response_t is not None and t.extra.get("reported") != (
                t.app_response_t,
                t.feedback_t,
            ):
                await self.report(t)
                t.extra["reported"] = (t.app_response_t, t.feedback_t)

    _windows_seen: dict | None = None

    def _window_lines(self, state) -> list[str]:
        """The front app's open windows in plain words, and which opened or
        closed since that app was last in front this task. Without it a closed
        window only showed as "the app shows a different view", the model
        thought it was still open, and reopened it to close it again."""
        app, wins = state.get("frontmost_app"), state.get("front_windows")
        if not isinstance(app, str) or not isinstance(wins, list):
            return []
        if self._windows_seen is None:
            self._windows_seen = {}
        before = self._windows_seen.get(app)
        self._windows_seen[app] = list(wins)
        return window_lines(app, wins, before)

    async def _turn(self, turn):
        # Focus and pointer may have changed since the previous screenshot.
        state = {k: v for k, v in self.executor.s.state.items() if k != "drive_consent"}
        added = self._window_lines(state)
        state.pop("front_windows", None)
        if state:
            added.append("Client state (untrusted): " + json.dumps(state)[:1024])
        self.hints.extend(added)
        try:
            result = await super()._turn(turn)
        finally:
            del self.hints[len(self.hints) - len(added):]
        await self.report_updates()
        return result

    async def run(self, task):
        self._windows_seen = {}
        if not self.cfg.dry_run and not self.cfg.guide and hasattr(self.provider, "for_task"):
            self.provider = self.provider.for_task()
        result = await super().run(task)
        await self.report_updates()
        return result

    async def raw(self, lines):
        frame = self.ring.newest()
        if not frame or not lines:
            raise ValueError("need a frame and at least one command")
        table = self.elements.for_frame(frame.width, frame.height) if self.elements else None
        commands = [parse_line(line, width=frame.width, height=frame.height, elements=table) for line in lines]
        if any(not isinstance(c, Command) or "\n" in line or "\r" in line for c, line in zip(commands, lines)):
            raise ValueError("invalid command batch")
        self.task = "Direct commands"
        for i, cmd in enumerate(commands, 1):
            t = self.clock.now()
            await self._dispatch(cmd, ActionTiming(1, i, cmd.raw, frame.t, t, t, t, t), frame)
            last = self.timings[-1].extra
            if self.interrupted.is_set() or last["verdict"] == "deny" and not last.get("soft"):
                break
        return self.confirmed
