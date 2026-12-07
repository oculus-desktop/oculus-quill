#!/usr/bin/env python3
"""Reads Quill's accessibility tree over AT-SPI, as a screen reader does, and checks that the
document text and caret are exposed and that every control has a name. Run by a11y-check.sh."""
import sys
import time

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi  # noqa: E402

CONTROLS = {
    Atspi.Role.PUSH_BUTTON, Atspi.Role.TOGGLE_BUTTON, Atspi.Role.COMBO_BOX, Atspi.Role.CHECK_BOX,
    Atspi.Role.RADIO_BUTTON, Atspi.Role.SPIN_BUTTON, Atspi.Role.ENTRY, Atspi.Role.MENU_ITEM,
    Atspi.Role.SWITCH, Atspi.Role.SLIDER,
}


def walk(node, depth=0):
    yield node, depth
    try:
        count = node.get_child_count()
    except Exception:
        return
    for i in range(count):
        try:
            child = node.get_child_at_index(i)
        except Exception:
            continue
        if child is not None:
            yield from walk(child, depth + 1)


def find_app():
    desktop = Atspi.get_desktop(0)
    for _ in range(60):
        for i in range(desktop.get_child_count()):
            app = desktop.get_child_at_index(i)
            if app is not None and "quill" in (app.get_name() or "").lower():
                return app
        time.sleep(0.5)
    return None


def main():
    app = find_app()
    if app is None:
        print("FAIL: Quill is not on the accessibility bus")
        return 1
    time.sleep(2)
    problems = []
    texts = []
    pages = []
    controls = 0
    for node, depth in walk(app):
        role = node.get_role()
        name = (node.get_name() or "").strip()
        if role in CONTROLS:
            controls += 1
            if not name and not (node.get_description() or "").strip():
                problems.append(f"unnamed {role.value_nick} at depth {depth}")
        if name.startswith("Page ") and " of " in name:
            pages.append(name)
        try:
            has_text = "Text" in node.get_interfaces()
        except Exception:
            has_text = False
        if has_text:
            try:
                n = Atspi.Text.get_character_count(node)
                caret = Atspi.Text.get_caret_offset(node)
                if name == "Document":
                    texts.append((role.value_nick, Atspi.Text.get_text(node, 0, min(n, 80)), caret, n))
            except Exception as e:
                problems.append(f"reading text failed: {e}")
    if "--dump" in sys.argv:
        for node, depth in walk(app):
            try:
                ifaces = ",".join(node.get_interfaces())
            except Exception:
                ifaces = "?"
            print("  " * depth + f"{node.get_role().value_nick} {node.get_name()!r} [{ifaces}]")
    print(f"controls inspected: {controls}")
    print(f"page labels: {pages}")
    for t in texts[:10]:
        print("text:", t)
    if not pages:
        problems.append("no 'Page N of M' labels")
    if not any(t[3] > 0 for t in texts):
        problems.append("the document canvas exposes no text (the paragraph at the caret)")
    for p in problems:
        print("PROBLEM:", p)
    print("a11y check:", "FAILED" if problems else "ok")
    return 1 if problems else 0


sys.exit(main())
