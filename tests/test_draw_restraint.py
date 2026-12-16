from lumen.brain.prompt import system_prompt


def test_drive_does_not_ask_the_model_to_box_what_it_acts_on():
    prompt = system_prompt(platform="macos", draw=True)
    assert "Do not draw while you act" in prompt
    assert "first box" not in prompt and "Box what you found" not in prompt
    assert "box #N" in prompt  # drawing stays available when the user asks for it


def test_the_planner_asks_instead_of_guessing_when_it_matters():
    system = system_prompt(platform="macos")
    assert "Ask instead of guessing" in system
    assert "Do not ask when the screen or the request already answers it" in system
