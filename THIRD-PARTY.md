# Third-party notices

## WordCraft (storytold/wordcraft)

Document engine used through `engine/`. Licensed under **MIT OR Apache-2.0** at the user's option.

- Pinned commit: `ce23acdbe623dfe7778df641a8e5c53a15d128c6` (workspace version 0.20.1), in `engine/Cargo.toml`.
- Its dependencies on `storytold/craft-libs` are pinned to `0a15c60d5aee340c9430ced36af7c23fba9d1920`
  (the rev WordCraft's own workspace uses). `engine/Cargo.lock` was seeded from WordCraft's lock file.
- Upstream licence texts, NOTICE and per-file attribution for bundled assets are copied verbatim into
  `third-party/wordcraft/` (LICENSE-MIT, LICENSE-APACHE, NOTICE, ATTRIBUTION.md and the SIL OFL texts for the
  bundled Source Sans 3, Source Serif 4, Inter and JetBrains Mono fonts). Ship that directory with every build.
- The ArtCraft name, wordmark and logos are trademarks of the ArtCraft Team and are **not** used by Quill.

Not yet done: an audit of the full transitive Rust dependency licences (for example with `cargo-license` or
`cargo-deny`) before the first public release.

## Bumping WordCraft

1. Change the `rev` in `engine/Cargo.toml`, and the craft-libs rev in `[patch.crates-io]` to match WordCraft's.
2. Re-seed `engine/Cargo.lock` from WordCraft's at that rev, then `cargo test --release` in `engine/`.
3. Re-copy `third-party/wordcraft/*` and update the commit above.
