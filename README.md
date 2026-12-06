# Quill

A native Oculus Desktop word processor. The UI is Vala, GTK4 and Granite and follows the elementary HIG. Documents are laid out and rendered by the [WordCraft](https://github.com/storytold/wordcraft) engine (MIT OR Apache-2.0), reached through a small C-ABI crate in `engine/`.

Quill is not affiliated with or endorsed by Microsoft. It is not an ArtCraft product, and it does not use ArtCraft's name or logos.

## Building

Needs `meson`, `valac`, `cargo`/`rustc` (Rust is in `com.oculusdesktop.Sdk`), `granite-9`, `gtk4`, `libadwaita-1` and `json-glib-1.0`.

```
meson setup build --prefix=/usr
ninja -C build
```

Flatpak (needs `com.oculusdesktop.Sdk//27.0` and `flatpak-builder`):

```
flatpak-builder --user --install --force-clean build-flatpak com.oculusdesktop.quill.yml
```

The engine builds offline from `cargo-sources.json`. Regenerate it whenever `engine/Cargo.lock` changes, using
[flatpak-cargo-generator.py](https://github.com/flatpak/flatpak-builder-tools/tree/master/cargo)
(needs `aiohttp`, `PyYAML` and `tomlkit`):

```
python3 flatpak-cargo-generator.py engine/Cargo.lock -o cargo-sources.json
```

If you bump WordCraft, also update the `assets` symlink path in the manifest (it names the pinned commit).

## Layout

- `engine/`: Rust `quill-engine` cdylib (C ABI), `engine/include/quill-engine.h`
- `vapi/`: Vala bindings for the engine
- `src/`: GTK4/Granite UI
- `data/`: desktop file, AppStream metainfo, GSettings schema, icon

## Status

Milestone 5: saving. Quill opens DOCX, ODT, RTF, Markdown, HTML and plain text, you can edit them, and save them again. The title shows a bullet while there are unsaved changes.

- **Typing** goes through GTK's input method, so compose keys and dead keys work. The input method's in-progress text (preedit) is not shown yet: composed text appears when it is committed.
- **Caret and selection** are drawn by the view on top of the page, so they move at once while the page re-renders behind them. Click to place the caret, drag to select, double-click for a word, triple-click for a paragraph, Shift+click or Shift+arrows to extend. The view follows the caret.
- **Keys:** arrows, Home/End, Page Up/Down, Ctrl+arrows (word, paragraph), Ctrl+Home/End, Enter, Shift+Enter (line break), Tab, Backspace/Delete (Ctrl for words), Esc to drop a selection.
- **Edit:** Ctrl+Z / Ctrl+Shift+Z / Ctrl+Y undo and redo (also in the header bar, with the name of what would be undone), Ctrl+X/C/V as plain text, Ctrl+A.
- **Format:** bold, italic, underline and font size in the bar under the header (Ctrl+B/I/U). The buttons show the formatting of the selection or caret.
- **Find:** Ctrl+F opens a find bar with a match count; Enter, Ctrl+G and the arrows move between matches.
- **Save** (Ctrl+S, or the header button) writes to the document's own file; **Save As** (Ctrl+Shift+S, in the menu) picks a new name and the format follows the extension: `.docx`, `.odt`, `.rtf`, `.md`, `.txt`, `.html`. A name with no known extension gets `.docx`. **Export as PDF** (menu) writes a PDF and leaves the document and its file alone.
- Closing the window, quitting, or opening another document with unsaved changes asks whether to save, discard or cancel. A failed save keeps your changes and says so.
- Legacy `.doc` files open but cannot be written back, so Save on one asks for a new name. Saving to RTF, Markdown, plain text or HTML drops formatting those formats cannot hold; there is no warning for that yet.
- Pages are added or removed as text reflows, and changed pages re-render while the old picture stays up until the new one arrives.

Not yet: autosave and crash recovery, creating a new blank document, rich-text and image clipboard, font picker, lists, alignment, replace, spell checking, IME preedit display, screen-reader access to the text.

## Tests

```
meson setup build && ninja -C build && meson test -C build     # view maths, UI tests (open/zoom and editing), 2x HiDPI run
cd engine && cargo test --release                              # engine bridge
```

The UI tests drive the real window against a real document and need a display (they skip without one). They send input to the same handlers the key and mouse controllers call, and commit text the way an input method does; real keyboard and pointer events are not synthesised, so those paths are checked by hand. Set `QUILL_SHOTS=/some/dir` to also save screenshots of the window; `QUILL_ICON_THEME` and `QUILL_GTK_THEME` make them use a theme from `XDG_DATA_DIRS` (inside a toolbox, add `/run/host/usr/share` to see the host's elementary theme). The HiDPI test forces 2x through XWayland.

Engine only, to render a page to PNG through the same C ABI the UI uses:

```
cd engine && cargo run --release --example render_page -- tests/fixtures/sample.docx page1.png 0 1.5
```

See THIRD-PARTY.md for upstream notices and how to bump WordCraft.
