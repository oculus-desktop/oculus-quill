#!/usr/bin/env python3
# Checks, over AT-SPI, that the document canvas exposes its text and caret to assistive technology.
# Usage: a11y_check.py /path/to/com.oculusdesktop.quill   (needs a session with the accessibility bus)
import os, subprocess, sys, tempfile, time
import gi
gi.require_version("Atspi", "2.0")
from gi.repository import Atspi

binary = sys.argv[1]
doc = tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False)
doc.write("Hello accessible world\nSecond paragraph")
doc.close()
app = subprocess.Popen([binary, doc.name], env=dict(os.environ, GTK_A11Y="atspi"))

def walk(node, depth=0):
    yield node
    for i in range(node.get_child_count()):
        try:
            child = node.get_child_at_index(i)
        except Exception:
            continue
        if child is not None:
            yield from walk(child, depth + 1)

found = None
deadline = time.time() + 20
while time.time() < deadline and found is None:
    time.sleep(1)
    desktop = Atspi.get_desktop(0)
    for i in range(desktop.get_child_count()):
        a = desktop.get_child_at_index(i)
        if a is None or "quill" not in (a.get_name() or "").lower():
            continue
        for n in walk(a):
            if n.get_name() == "Document" and n.get_role_name() in ("text", "entry"):
                try:
                    if Atspi.Text.get_character_count(n) > 0:
                        found = n
                        break
                except Exception:
                    pass
        if found:
            break

ok = False
if found is None:
    print("FAIL: no text-box node named Document with text")
else:
    text = Atspi.Text.get_text(found, 0, -1)
    print("text:", repr(text), "caret:", Atspi.Text.get_caret_offset(found))
    pages = [n.get_name() for a in [found.get_parent()] for n in walk(a) if (n.get_name() or "").startswith("Page ")]
    print("pages:", pages)
    ok = text.startswith("Hello accessible world")

app.terminate()
os.unlink(doc.name)
sys.exit(0 if ok else 1)
