/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

public class Quill.MainWindow : Gtk.ApplicationWindow {
    private Engine.Session session;
    public DocumentView document_view { get; private set; }
    private Gtk.Stack stack;
    private Adw.ToastOverlay toast_overlay;
    private Gtk.Label title_label;
    private bool opening = false;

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

        add_zoom_actions ();

        var open_button = new Gtk.Button.from_icon_name ("document-open") {
            tooltip_text = Granite.markup_accel_tooltip ({ "<Control>o" }, _("Open…"))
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

        stack = new Gtk.Stack ();
        // The placeholder's natural height is large; scrolling lets the window shrink below it.
        stack.add_named (new Gtk.ScrolledWindow () {
            child = welcome,
            hscrollbar_policy = Gtk.PolicyType.NEVER
        }, "welcome");
        stack.add_named (document_view, "document");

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

    private void add_zoom_actions () {
        var zoom_in = new SimpleAction ("zoom-in", null);
        zoom_in.activate.connect (() => document_view.zoom_in ());
        add_action (zoom_in);

        var zoom_out = new SimpleAction ("zoom-out", null);
        zoom_out.activate.connect (() => document_view.zoom_out ());
        add_action (zoom_out);

        var zoom_reset = new SimpleAction ("zoom-reset", null);
        zoom_reset.activate.connect (() => document_view.zoom_reset ());
        add_action (zoom_reset);

        var zoom_fit = new SimpleAction ("zoom-fit-width", null);
        zoom_fit.activate.connect (() => document_view.zoom_fit_width ());
        add_action (zoom_fit);

        var open = new SimpleAction ("open", null);
        open.activate.connect (on_open);
        add_action (open);

        // Zoom is meaningless until a document is showing.
        var has_pages = false;
        document_view.state_changed.connect (() => {
            var now = document_view.page_count > 0;
            if (now != has_pages) {
                has_pages = now;
                zoom_in.set_enabled (now);
                zoom_out.set_enabled (now);
                zoom_reset.set_enabled (now);
                zoom_fit.set_enabled (now);
            }
        });
        zoom_in.set_enabled (false);
        zoom_out.set_enabled (false);
        zoom_reset.set_enabled (false);
        zoom_fit.set_enabled (false);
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
        var name = file.get_basename () ?? "";
        if (path == null) {
            show_open_error (name, "not a local file");
            return;
        }
        if (opening) {
            return;
        }

        opening = true;
        // With no document yet, show the view so its loading spinner is visible while opening.
        if (document_view.page_count == 0) {
            stack.visible_child_name = "document";
        }

        document_view.open.begin (path, (obj, res) => {
            var error = document_view.open.end (res);
            opening = false;

            if (error != null) {
                if (document_view.page_count == 0) {
                    stack.visible_child_name = "welcome";
                }
                show_open_error (name, error);
                return;
            }

            title_label.label = name;
            title = name;
            stack.visible_child_name = "document";
        });
    }

    private void show_open_error (string name, string detail) {
        toast_overlay.add_toast (new Adw.Toast (_("Couldn’t open “%s”").printf (name)));
        // A file that cannot be read is a user-level condition, not a program fault.
        message ("Open failed: %s", detail);
    }
}
