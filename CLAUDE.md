# Quill

Word processing for Oculus Desktop; sibling of `oculus-lectern` and `oculus-cellmere`. Shared code belongs in
`oculus-craft`, not here.

- Build inside the Oculus SDK (it has meson, valac and, through the rust-stable extension, cargo).
- GUI tests only headless, never on the live desktop.
- Engine changes belong in `oculus-desktop/wordcraft`, then bump the pinned rev in `engine/Cargo.toml`.
- Conventional Commits, `git commit -s`.
- Never write a version number: it is the 27.0-N tag CI puts on each release (`oculus-craft/tools/app-version.sh`).
  New release notes go in a `<release version="@VERSION@" date="@DATE@">` entry at the top of the metainfo; give the
  previous one the tag it shipped as.
- `meson test` runs the Vala tests and the engine bridge's cargo tests (`--suite rust` for those alone).
