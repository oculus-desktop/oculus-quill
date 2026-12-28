# Builds libquill_engine with cargo. Offline when CARGO_HOME is vendored (Flatpak).
cargo = find_program('cargo')

engine_lib = custom_target(
    'quill-engine',
    input: ['Cargo.toml', 'src/lib.rs', 'src/cloud_save.rs'],
    output: 'libquill_engine.so',
    command: [
        find_program('sh'), '-c',
        'CARGO_TARGET_DIR="$1" "$2" build --release --manifest-path "$3" && cp "$1/release/libquill_engine.so" "$4"',
        'sh',
        meson.current_build_dir() / 'cargo-target',
        cargo.full_path(),
        meson.current_source_dir() / 'Cargo.toml',
        '@OUTPUT@',
    ],
    build_always_stale: true,
    install: true,
    install_dir: join_paths(get_option('prefix'), get_option('libdir')),
)

# The bridge's own tests, in the build's cargo target folder
test(
    'cargo',
    cargo,
    args: ['test', '--release', '--locked', '--manifest-path', meson.current_source_dir() / 'Cargo.toml'],
    env: ['CARGO_TARGET_DIR=' + meson.current_build_dir() / 'cargo-target'],
    depends: engine_lib,
    suite: 'rust',
    is_parallel: false,
    timeout: 1800,
)

engine_dep = declare_dependency(
    link_with: engine_lib,
    include_directories: include_directories('include'),
)
