project(
    'com.oculusdesktop.quill',
    'vala', 'c',
    version: '27.0',
    meson_version: '>=0.58.0'
)

gnome = import('gnome')

# Shared dialogs and helpers (liboculuscraft.so.1), built as a subproject: ./subprojects/oculus-craft is a
# symlink to the sibling checkout for development, and a git source in the Flatpak manifest.
oculuscraft_proj = subproject('oculus-craft')
oculuscraft_dep = oculuscraft_proj.get_variable('oculuscraft_dep')
add_project_arguments('--vapidir', oculuscraft_proj.get_variable('oculuscraft_vapidir'), language: 'vala')
# Targets that compile the app's UI add this (the pure-logic tests do not link GTK).
craft_vala_args = ['--pkg', 'oculuscraft-1']
i18n = import('i18n')

add_project_arguments('-DGETTEXT_PACKAGE="@0@"'.format (meson.project_name()), language:'c')

config_data = configuration_data()
config_data.set_quoted('LOCALEDIR', join_paths(get_option('prefix'), get_option('localedir')))
config_data.set_quoted('GETTEXT_PACKAGE', meson.project_name())
# The release this source is built from: the 27.0-N tag CI put on it
app_version = run_command('sh', oculuscraft_proj.get_variable('app_version'), meson.project_source_root(),
    check: true).stdout().strip()
config_data.set_quoted('VERSION', app_version)
config_file = configure_file(
    input: 'src/Config.vala.in',
    output: '@BASENAME@',
    configuration: config_data
)

# Rust engine (C ABI shim over the WordCraft engine crates), built with cargo.
subdir('engine')

add_project_arguments(['--vapidir', join_paths(meson.project_source_root(), 'vapi')], language: 'vala')

# Everything but the entry point, shared with the UI test.
app_sources = files(
    'src/Application.vala',
    'src/MainWindow.vala',
    'src/AskTools.vala',
    'src/Style.vala',
    'src/Engine/EditState.vala',
    'src/Engine/Session.vala',
    'src/Printing.vala',
    'src/Speech.vala',
    'src/ReadAloud.vala',
    'src/Widgets/DocumentView.vala',
    'src/Widgets/FormatBar.vala',
    'src/Widgets/Ruler.vala',
    'src/Widgets/MirrorPane.vala',
    'src/Widgets/AdvancedDialogs.vala',
    'src/Widgets/ObjectDialogs.vala',
    'src/Widgets/StylesDialog.vala',
    'src/Widgets/PageDialogs.vala',
    'src/Widgets/DesignDialog.vala',
    'src/Widgets/ReviewDialogs.vala',
    'src/Widgets/NavigationPane.vala',
    'src/Widgets/InsertDialogs.vala',
    'src/Widgets/WordFeatures.vala',
    'src/Widgets/PageWidget.vala',
    'src/Widgets/TextCanvas.vala',
    'src/Widgets/ViewMath.vala',
)

view_math_source = files('src/Widgets/ViewMath.vala')

app_deps = [
    dependency('glib-2.0'),
    dependency('gobject-2.0'),
    dependency('json-glib-1.0'),
    dependency('granite-9'),
    dependency('marble-9'),
    dependency('marble-core-1'),
    oculuscraft_dep,
    dependency('gtk4', version: '>= 4.12'),
    dependency('libadwaita-1', version: '>=1.8.0'),
    dependency('poppler-glib'),
    engine_dep,
    meson.get_compiler('c').find_library('m'),
    meson.get_compiler('vala').find_library('quill-engine', dirs: join_paths(meson.project_source_root(), 'vapi'))
]

executable(
    meson.project_name(),
    app_sources,
    'src/Main.vala',
    config_file,
    dependencies: app_deps,
    vala_args: craft_vala_args,
    install : true
)

subdir('data')
subdir('po')
subdir('test')

# Licences of every Rust crate the engine links (needs cargo and the crate sources; skipped without python3).
python = find_program('python3', required: false)
if python.found()
    test('license-audit', python,
        args: [meson.project_source_root() / 'tools' / 'license-audit.py', '--check'],
        timeout: 180)
endif

# Every model action is a Marble tool (ADR 0041): Marble's lint finds app code that reacts to model output on its own.
no_app_actions = find_program('check-no-app-actions', required: false)
if no_app_actions.found()
    test('no-app-actions', no_app_actions, args: [meson.project_source_root() / 'src'],
        workdir: meson.project_source_root())
endif

gnome.post_install(glib_compile_schemas: true)

# Upstream (WordCraft) licence texts and notices must travel with the binary.
install_subdir(
    'third-party/wordcraft',
    install_dir: join_paths(get_option('datadir'), 'licenses', meson.project_name())
)
