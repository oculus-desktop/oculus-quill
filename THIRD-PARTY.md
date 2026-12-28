# Third-party notices

## WordCraft (storytold/wordcraft)

Document engine used through `engine/`. Licensed under **MIT OR Apache-2.0** at the user's option.

- Pinned commit: `fada16eb9614273af269a309eb01af694c2e29f3` (the `oculus-fixes-0.22` branch of `oculus-desktop/wordcraft`: upstream v0.22.0 plus fixes) (workspace version 0.22.0), in `engine/Cargo.toml`.
- Its dependencies on `storytold/craft-libs` are pinned to `3e0c3c968245c5e1ef3b2af8d5d63e67975a9b11` of `oculus-desktop/craft-libs` (upstream plus fixes)
  (the rev WordCraft's own workspace uses). `engine/Cargo.lock` was seeded from WordCraft's lock file.
- Upstream licence texts, NOTICE and per-file attribution for bundled assets are copied verbatim into
  `third-party/wordcraft/` (LICENSE-MIT, LICENSE-APACHE, NOTICE, ATTRIBUTION.md and the SIL OFL texts for the
  bundled Source Sans 3, Source Serif 4, Inter and JetBrains Mono fonts). Ship that directory with every build.
- The ArtCraft name, wordmark and logos are trademarks of the ArtCraft Team and are **not** used by Quill.

## Rust dependency licences

`tools/license-audit.py` lists the licence of every crate linked into the engine (358 at the pinned WordCraft
commit) and flags any that has no licence field, is copyleft, or has no permissive alternative in its SPDX expression.
`--check` exits non-zero on anything flagged that is not named in `tools/license-allow.txt`, and runs as a meson test.

Result at the pinned commit: **nothing flagged.** Every crate offers MIT, Apache-2.0, BSD, ISC, Zlib, Unicode-3.0,
0BSD, CC0, BSL-1.0, CDLA-Permissive-2.0 or IJG terms. Two crates are dual licensed with an LGPL-2.1-or-later option
(`MIT OR Apache-2.0 OR LGPL-2.1-or-later`); Quill takes them under MIT or Apache-2.0. Run the audit again whenever
`engine/Cargo.lock` changes.

What the audit does **not** cover: the licence field is what each crate declares, not what a lawyer has verified;
non-Rust files bundled by WordCraft (the fonts, under the SIL OFL, are covered by the notices in
`third-party/wordcraft/`); and the licences of the system libraries the Flatpak runtime provides.

## Bumping WordCraft

1. Change the `rev` in `engine/Cargo.toml`, and the craft-libs rev in `[patch.crates-io]` to match WordCraft's.
2. Re-seed `engine/Cargo.lock` from WordCraft's at that rev, then `cargo test --release` in `engine/`.
3. Re-copy `third-party/wordcraft/*` and update the commit above.
