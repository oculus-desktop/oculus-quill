# Quill

A native Oculus Desktop word processor. The UI is Vala, GTK4 and Granite and follows the elementary HIG. Documents are laid out and rendered by the [WordCraft](https://github.com/storytold/wordcraft) engine (MIT OR Apache-2.0), reached through a small C-ABI crate in `engine/`.

Quill is not affiliated with or endorsed by Microsoft. It is not an ArtCraft product, and it does not use ArtCraft's name or logos.

## Building

Needs `meson`, `valac`, `cargo`/`rustc` (Rust is in `com.oculusdesktop.Sdk`), `granite-9`, `gtk4` and `libadwaita-1`.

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

Milestone 3: a real page view. Quill opens DOCX, ODT, RTF, Markdown, HTML and plain text and shows the pages read-only, laid out and rendered by the engine.

- All engine work runs on one worker thread, so opening and rendering never block the window.
- Only pages near the viewport are rasterised; far-away pages are released, so memory stays bounded for long documents.
- Zoom 25-400% with the status-bar buttons, Ctrl+plus / Ctrl+minus / Ctrl+0, Ctrl+scroll and pinch; fit to width; the page you are on is shown as "Page N of M".
- Rasters follow the display's scale, including fractional scales. Very large zooms are capped by a pixel budget and shown slightly soft rather than failing.

Editing, saving and export come in later milestones.

## Tests

```
meson setup build && ninja -C build && meson test -C build     # view maths, UI smoke test, 2x HiDPI smoke test
cd engine && cargo test --release                              # engine bridge
```

The UI tests drive the real window against a real document and need a display (they skip without one). Set `QUILL_SHOTS=/some/dir` to also save screenshots of the window; `QUILL_ICON_THEME` and `QUILL_GTK_THEME` make them use a theme from `XDG_DATA_DIRS` (inside a toolbox, add `/run/host/usr/share` to see the host's elementary theme). The HiDPI test forces 2x through XWayland.

Engine only, to render a page to PNG through the same C ABI the UI uses:

```
cd engine && cargo run --release --example render_page -- tests/fixtures/sample.docx page1.png 0 1.5
```

See THIRD-PARTY.md for upstream notices and how to bump WordCraft.
