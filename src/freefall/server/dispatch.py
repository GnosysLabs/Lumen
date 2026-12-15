"""Per-run bridge from the streaming planner to an acknowledging client."""

import base64
import json
import uuid
from io import BytesIO

from PIL import Image
from .. import draw, instant
from ..act.quartz import DryRunBackend
from ..act.executor import Executor, ExecResult
from ..brain.loop import Brain, RunResult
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
        self.search_command = None

    async def execute(self, cmd, frame):
        s = self.s
        if cmd.verb == "open" and cmd.args["text"].startswith("Google Search: ") and cmd is not self.search_command:
            return ExecResult(cmd, error="search_not_requested")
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
            return ExecResult(cmd, error=(reply or {}).get("error") or "no acknowledgement")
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
# unknown still stops the task, and so does every refusal in Drive mode, where
# the real pointer and keyboard are in play.
RECOVERY_HINTS = {
    "no_target_app": 'no app is receiving input yet. Write open "App name" for the app you need, or click '
    "inside one of its windows first; system-wide shortcuts such as Spotlight do not work here.",
    "open_not_found": "no app or folder has that name on this computer. Use the exact app name, or do the job "
    "in an app that is already open.",
    "off_target_app": "this session is limited to one app, so another app or a folder cannot be opened. Do the "
    "task inside the shared app, or tell the user with say what you need them to share.",
    "element_disabled": "that element is disabled right now. Look at the screenshot for what must happen first.",
    "off_target_element": "that element is not in the app you are working in. Use the elements listed this turn.",
}
MAX_RECOVERIES = 2  # refusals in a row before the task stops


def recoverable(error, mode):
    """The planner hint for a client refusal it may recover from, else None."""
    if not isinstance(error, str) or mode not in ("background", "dry-run"):
        return None
    return RECOVERY_HINTS.get(error.split(":")[0].strip())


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
    if not isinstance(shortcut, Command) or shortcut.args.get("keys") != ["cmd", "l"]:
        return None
    text = cmd.args["text"].removesuffix("\n")
    return text if text.strip() and text.isprintable() else None


class SessionBrain(Brain):
    _recoveries = 0
    _focus_change = None
    _last_search = None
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
        if address is not None and self._last_search == (self.frontmost_app(), address.casefold()):
            if assessment:
                assessment.cancel()
            self._done_summary = None
            self.killswitch.trigger("the same address or search was already entered. Check the browser result")
            self.interrupt("repeated search")
            return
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
            elif (hint := recoverable(error, s.mode)) and self._recoveries < MAX_RECOVERIES:
                # The client refused the line and posted nothing: tell the
                # planner why and let it try another way on the next turn.
                self._recoveries += 1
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
            if address is not None:
                self._last_search = (browser, address.casefold())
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
            elif cmd.verb != "press":
                self._last_search = None
            if s.mode == "drive" and not s.local:
                if cmd.verb == "open":
                    self._focus_change = (s.clock.now(), 0.7)
                elif cmd.verb == "press" and set(cmd.args["keys"]) in (
                    {"cmd", "t"}, {"cmd", "n"}, {"cmd", "l"}, {"cmd", "f"},
                ):
                    self._focus_change = (s.clock.now(), 0.4)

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

    async def _turn(self, turn):
        # Focus and pointer may have changed since the previous screenshot.
        state = {k: v for k, v in self.executor.s.state.items() if k != "drive_consent"}
        if state:
            self.hints.append("Client state (untrusted): " + json.dumps(state)[:1024])
        try:
            result = await super()._turn(turn)
        finally:
            if state:
                self.hints.pop()
        await self.report_updates()
        return result

    async def _run(self, task):
        s = self.executor.s
        query = None
        if (s.mode == "drive" and not s.local and not s.target_app and "google.search" in s.capabilities
                and not self.executor.scripted and not s.held):
            # Only user text can supply the search terms, including a final
            # spoken request that Live delegated. Never use screen or tool text.
            if s.current in s.user_tasks:
                query = instant.google_query(task)
            elif s.live and instant.google_query(task):
                query = instant.google_query(s.live.user_text)
        if query:
            frame = s.ring.newest() or await s.ring.wait_first()
            if frame is None:
                return RunResult("error", error="No screen available for this search.")
            self.task = task
            cmd = parse_line("open " + quote("Google Search: " + query))
            now = s.clock.now()
            mark = ActionTiming(0, 1, cmd.raw, frame.t, now, now, now, now)
            self.executor.search_command = cmd
            try:
                await self._dispatch(cmd, mark, frame)
            finally:
                self.executor.search_command = None
            if self.killswitch.stopped or self.interrupted.is_set() or mark.extra.get("error"):
                return RunResult("stopped", summary=self.killswitch.reason or "Search interrupted.")
            # Workspace acceptance is not proof of page load. Never use the
            # frame from before navigation or replay the same search as keys.
            self._opened = None
            since = self._last_dispatch_t
            if since is None or not await s.ring.wait_change_after(since, 4):
                return RunResult("unverified", error="The browser did not show a new screen after opening Google.")
            await s.ring.wait_for(lambda f: f.t > since + 0.65, 1.2)
            self.hints.append(
                "Google search was already opened in the default browser. Read the results on screen. "
                "If loading, wait briefly. Do not open another tab or repeat the search. "
                "Find the requested information and give the user a useful answer including its source. "
                "If blocked, explain what is visible."
            )
        return await super()._run(task)

    async def run(self, task):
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
