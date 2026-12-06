/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

public class Quill.MainWindow : Gtk.ApplicationWindow {
    private Engine.Session session;
    private DocumentView document_view;
    private Gtk.Stack stack;
    private Adw.ToastOverlay toast_overlay;
    private Gtk.Label title_label;

    public MainWindow (Gtk.Application app) {
        Object (application: app, title: _("Quill"));
    }

    construct {
        session = new Engine.Session ();
        document_view = new DocumentView (session);

        default_width = Application.settings.get_int ("window-width");
        default_height = Application.settings.get_int ("window-height");
        if (Application.settings.get_boolean ("window-maximized")) {
            maximize ();
        }

        var open_button = new Gtk.Button.from_icon_name ("document-open") {
            tooltip_text = _("Open…")
        };
        open_button.clicked.connect (on_open);

        title_label = new Gtk.Label (_("Quill"));
        title_label.add_css_class ("title");

        var header = new Gtk.HeaderBar () {
            title_widget = title_label
        };
        header.add_css_class (Granite.STYLE_CLASS_FLAT);
        header.pack_start (open_button);
        set_titlebar (header);

        var welcome = new Granite.Placeholder (_("Write Something")) {
            description = _("Open a document to read it here. Quill opens DOCX, ODT, RTF, Markdown and plain text."),
            icon = new ThemedIcon ("com.oculusdesktop.quill")
        };
        var welcome_open = welcome.append_button (
            new ThemedIcon ("document-open"),
            _("Open a Document"),
            _("Choose a file from your computer")
        );
        welcome_open.clicked.connect (on_open);

        var scrolled = new Gtk.ScrolledWindow () {
            child = document_view,
            hscrollbar_policy = Gtk.PolicyType.AUTOMATIC
        };

        stack = new Gtk.Stack ();
        // The placeholder's natural height is large; scrolling lets the window shrink below it.
        stack.add_named (new Gtk.ScrolledWindow () {
            child = welcome,
            hscrollbar_policy = Gtk.PolicyType.NEVER
        }, "welcome");
        stack.add_named (scrolled, "document");

        toast_overlay = new Adw.ToastOverlay () {
            child = stack
        };
        child = toast_overlay;

        close_request.connect (() => {
            Application.settings.set_boolean ("window-maximized", maximized);
            if (!maximized) {
                Application.settings.set_int ("window-width", default_width);
                Application.settings.set_int ("window-height", default_height);
            }
            return false;
        });
    }

    private void on_open () {
        var filter = new Gtk.FileFilter () { name = _("Documents") };
        filter.add_suffix ("docx");
        filter.add_suffix ("odt");
        filter.add_suffix ("rtf");
        filter.add_suffix ("md");
        filter.add_suffix ("txt");
        filter.add_suffix ("html");

        var filters = new ListStore (typeof (Gtk.FileFilter));
        filters.append (filter);

        var dialog = new Gtk.FileDialog () { filters = filters };
        dialog.open.begin (this, null, (obj, res) => {
            try {
                open_file (dialog.open.end (res));
            } catch (Error e) {
                if (!(e is Gtk.DialogError.DISMISSED)) {
                    warning ("Open failed: %s", e.message);
                }
            }
        });
    }

    public void open_file (File file) {
        var path = file.get_path ();
        string? error = null;
        if (path == null || !session.open (path, out error)) {
            toast_overlay.add_toast (new Adw.Toast (
                _("Couldn’t open “%s”").printf (file.get_basename ())
            ));
            warning ("Open failed: %s", error ?? "not a local file");
            return;
        }

        title_label.label = file.get_basename ();
        title = file.get_basename ();
        document_view.reload ();
        stack.visible_child_name = "document";
    }
}
