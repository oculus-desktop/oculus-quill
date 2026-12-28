# Hand-tuned sizes (see tools/make-icons.py); the 128px master doubles as the scalable icon.
foreach size : ['16', '24', '32', '48', '64', '128']
    install_data(
        'icons/@0@.svg'.format(size),
        install_dir: join_paths(get_option('datadir'), 'icons', 'hicolor', '@0@x@0@'.format(size), 'apps'),
        rename: meson.project_name() + '.svg'
    )
endforeach
install_data(
    'icons/128.svg',
    install_dir: join_paths(get_option('datadir'), 'icons', 'hicolor', 'scalable', 'apps'),
    rename: meson.project_name() + '.svg'
)

# Icons the elementary icon theme lacks: the symbolic line-spacing glyph and the dialog icons.
foreach icon : ['format-line-spacing-symbolic', 'format-text-subscript-symbolic',
                'format-text-superscript-symbolic', 'quill-highlight-symbolic', 'quill-insert-table', 'quill-insert-footnote',
                'quill-insert-toc', 'quill-insert-citation']
    install_data(
        'icons/hicolor/scalable/actions/@0@.svg'.format(icon),
        install_dir: join_paths(get_option('datadir'), 'icons', 'hicolor', 'scalable', 'actions')
    )
endforeach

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

# Lets the desktop start Quill, or its "New Document" action, over D-Bus.
configure_file(
    input: meson.project_name() + '.service.in',
    output: meson.project_name() + '.service',
    configuration: {'bindir': join_paths(get_option('prefix'), get_option('bindir'))},
    install: true,
    install_dir: join_paths(get_option('datadir'), 'dbus-1', 'services')
)

# The newest <release> takes its version and date from the release tag
stamped_metainfo = configure_file(
    input: meson.project_name() + '.metainfo.xml.in',
    output: meson.project_name() + '.stamped.metainfo.xml.in',
    command: ['sh', oculuscraft_proj.get_variable('stamp_metainfo'), meson.project_source_root(), '@INPUT@'],
    capture: true,
)

i18n.merge_file(
    input: stamped_metainfo,
    output: meson.project_name() + '.metainfo.xml',
    po_dir: join_paths(meson.project_source_root(), 'po'),
    type: 'xml',
    install: true,
    install_dir: join_paths(get_option('datadir'), 'metainfo'),
)

# Compiled schema in the build tree so tests can run without installing (GSETTINGS_SCHEMA_DIR).
gnome.compile_schemas(build_by_default: true, depend_files: files(meson.project_name() + '.gschema.xml'))

# Validate the generated desktop and AppStream files (skipped when the tools are missing).
desktop_validate = find_program('desktop-file-validate', required: false)
if desktop_validate.found()
    test('validate-desktop', desktop_validate, args: [meson.current_build_dir() / meson.project_name() + '.desktop'])
endif
appstreamcli = find_program('appstreamcli', required: false)
if appstreamcli.found()
    # --no-net: the screenshot URLs only exist once the repository is published.
    test('validate-appstream', appstreamcli,
        args: ['validate', '--no-net', meson.current_build_dir() / meson.project_name() + '.metainfo.xml'])
endif
