"""The planner is told what its last actions changed in the app, in words
that survive renumbering, so it can see an action already took effect."""

from types import SimpleNamespace

from lumen.brain.loop import Brain, said
from lumen.elements import ElementTable, overlap, table_changes


def table(seq, *els, app="Chat"):
    rows = {}
    for i, (role, title, *rest) in enumerate(els, 1):
        el = {"role": role, "x": 10 * i, "y": 10 * i, "w": 4, "h": 4}
        if title:
            el["title"] = title
        if rest and rest[0] is not None:
            el["value"] = rest[0]
        if len(rest) > 1 and rest[1] is False:
            el["enabled"] = False
        rows[i] = el
    return ElementTable(f"t{seq}", seq, 1000, 1000, rows, app=app)


CHAT = [("AXPopUpButton", "React"), ("AXButton", "Reply"), ("AXStaticText", None, "Hello"), ("AXStaticText", None, "How are you")]
PICKER = [("AXButton", "Thumbs Up"), ("AXButton", "Heart"), ("AXCheckBox", "Smileys", "0")]


def test_a_new_state_and_greyed_out_controls_are_reported():
    after = table(2, ("AXPopUpButton", "React", None, False), *CHAT[1:], ("AXCheckBox", "👍 · Me", "1"))
    got = table_changes(table(1, *CHAT), after)
    assert 'appeared: checkbox "👍 · Me" = "1"' in got
    assert 'now disabled: popupbutton "React"' in got


def test_no_change_is_an_empty_list():
    assert table_changes(table(1, *CHAT), table(2, *CHAT)) == []


def test_shifted_text_is_not_reported_as_changed():
    # A new message pushes the others down: one line appeared, none changed.
    after = table(2, *CHAT[:2], ("AXStaticText", None, "New one"), *CHAT[2:])
    assert table_changes(table(1, *CHAT), after) == ['appeared: statictext = "New one"']


def test_the_history_names_the_element_not_just_its_number():
    cmd = SimpleNamespace(as_written="press #55", args={"element": {"role": "AXButton", "title": "Thumbs Up"}})
    assert said(cmd) == 'press #55 [button "Thumbs Up"]'
    assert said(SimpleNamespace(as_written="click 3 4", args={})) == "click 3 4"


def brain():
    b = Brain.__new__(Brain)
    b._seen, b._acted_turn, b._log = [], 0, lambda *a, **k: None
    return b


def test_effects_compare_with_the_same_view_before_a_picker_opened():
    b = brain()
    assert b._effects(1, table(1, *CHAT)) is None  # nothing done yet
    b._acted_turn = 1  # pressed React: a picker opened
    picker = b._effects(2, table(2, *PICKER))
    assert picker[0].startswith("the app shows a different view")
    b._acted_turn = 2  # pressed Thumbs Up: the picker closed
    done = table(3, *CHAT, ("AXCheckBox", "👍 · Me", "1"))
    assert overlap(table(1, *CHAT), done) >= 0.8
    assert b._effects(3, done) == ['appeared: checkbox "👍 · Me" = "1"']
    # A turn that did nothing still hears what the last action changed.
    assert b._effects(4, table(4, *CHAT, ("AXCheckBox", "👍 · Me", "1"))) == ['appeared: checkbox "👍 · Me" = "1"']


def test_a_box_drawn_around_a_control_snaps_to_it_whichever_point_was_meant():
    from lumen import draw
    from lumen.commands import parse_all

    t = ElementTable("t1", 1, 1000, 800, {
        14: {"role": "AXTextArea", "title": "Post", "x": 369, "y": 200, "w": 400, "h": 48},
        3: {"role": "AXGroup", "x": 0, "y": 0, "w": 1000, "h": 800},  # the whole window: never a target
    })

    def snapped(line):
        return draw.snap_to_element(parse_all(line, width=1000, height=800, elements=t)[0], t).raw

    assert snapped('box 569 224 400 50 "Post field"') == 'box #14 "Post field"'  # X Y written as the centre
    assert snapped('box 369 200 380 50 "Post field" color=red') == 'box #14 "Post field" color=red'  # as the corner
    assert snapped('box 40 40 30 30 "Here"') == 'box 40 40 30 30 "Here"'  # nothing there: as drawn
