# Single scalable master for now; hand-tuned 16/24/32/48/64 variants follow (elementary icon guidelines).
install_data(
    'icons/128.svg',
    install_dir: join_paths(get_option('datadir'), 'icons', 'hicolor', 'scalable', 'apps'),
    rename: meson.project_name() + '.svg'
)
install_data(
    'icons/128.svg',
    install_dir: join_paths(get_option('datadir'), 'icons', 'hicolor', '128x128', 'apps'),
    rename: meson.project_name() + '.svg'
)

install_data(
    meson.project_name() + '.gschema.xml',
    install_dir: join_paths(get_option('datadir'), 'glib-2.0', 'schemas')
)

i18n.merge_file(
    input: meson.project_name() + '.desktop.in',
    output: meson.project_name() + '.desktop',
    po_dir: join_paths(meson.project_source_root(), 'po'),
    type: 'desktop',
    install: true,
    install_dir: join_paths(get_option('datadir'), 'applications'),
)

i18n.merge_file(
    input: meson.project_name() + '.metainfo.xml.in',
    output: meson.project_name() + '.metainfo.xml',
    po_dir: join_paths(meson.project_source_root(), 'po'),
    type: 'xml',
    install: true,
    install_dir: join_paths(get_option('datadir'), 'metainfo'),
)

# Compiled schema in the build tree so tests can run without installing (GSETTINGS_SCHEMA_DIR).
gnome.compile_schemas(build_by_default: true, depend_files: files(meson.project_name() + '.gschema.xml'))
