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

Milestone 2: the engine bridge is wired to WordCraft. Quill opens DOCX, ODT, RTF, Markdown, HTML and plain text and shows the pages read-only, laid out and rendered by the engine. Editing, saving and export come in later milestones.

Engine tests: `cd engine && cargo test --release`. To render a page to PNG through the same C ABI the UI uses:

```
cd engine && cargo run --release --example render_page -- tests/fixtures/sample.docx page1.png 0 1.5
```

See THIRD-PARTY.md for upstream notices and how to bump WordCraft.
