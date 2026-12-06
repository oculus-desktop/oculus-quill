# Pure arithmetic: no display needed.
view_math_test = executable(
    'test-view-math',
    'ViewMathTest.vala',
    view_math_source,
    dependencies: [dependency('glib-2.0'), dependency('gobject-2.0'), meson.get_compiler('c').find_library('m')],
    build_by_default: false,
)
test('view-math', view_math_test)

# Drives the real window on a real display; exits 77 (skipped) when there is none.
# GSETTINGS_BACKEND=memory keeps it from touching the user's settings.
ui_smoke_test = executable(
    'test-ui-smoke',
    app_sources,
    'UiSmoke.vala',
    config_file,
    dependencies: app_deps,
    build_by_default: false,
)
test(
    'ui-smoke',
    ui_smoke_test,
    env: [
        'GSETTINGS_BACKEND=memory',
        'GSETTINGS_SCHEMA_DIR=' + meson.project_build_root() / 'data',
        'QUILL_FIXTURE=' + meson.project_source_root() / 'engine' / 'tests' / 'fixtures' / 'sample.docx',
    ],
    timeout: 120,
    is_parallel: false,
)

# The same, forced to a 2x display through XWayland (GDK_SCALE only applies to X11), to prove the
# rasters follow the display scale. Skipped when there is no X display.
test(
    'ui-smoke-hidpi',
    ui_smoke_test,
    env: [
        'GDK_BACKEND=x11',
        'GDK_SCALE=2',
        'GSETTINGS_BACKEND=memory',
        'GSETTINGS_SCHEMA_DIR=' + meson.project_build_root() / 'data',
        'QUILL_FIXTURE=' + meson.project_source_root() / 'engine' / 'tests' / 'fixtures' / 'sample.docx',
    ],
    timeout: 120,
    is_parallel: false,
)
