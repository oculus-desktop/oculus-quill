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
    private string document_name = "";
    private Gtk.Button undo_button;
    private Gtk.Button redo_button;
    private Gtk.Button save_button;
    private SimpleAction save_action;
    private SimpleAction save_as_action;
    private SimpleAction export_action;
    private bool close_confirmed = false;
    private bool busy_saving = false;

    /** Extensions the engine can write. Anything else (a legacy .doc, say) is saved under a new name. */
    private const string[] WRITABLE = { "docx", "docm", "dotx", "dotm", "odt", "ott", "rtf", "md", "markdown", "txt", "html", "htm" };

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

        var new_button = new Gtk.Button.from_icon_name ("document-new") {
            tooltip_text = Granite.markup_accel_tooltip ({ "<Control>n" }, _("New Document")),
            action_name = "win.new"
        };

        var open_button = new Gtk.Button.from_icon_name ("document-open") {
            tooltip_text = Granite.markup_accel_tooltip ({ "<Control>o" }, _("Open…"))
        };
        open_button.clicked.connect (on_open);

        undo_button = new Gtk.Button.from_icon_name ("edit-undo-symbolic") {
            tooltip_text = Granite.markup_accel_tooltip ({ "<Control>z" }, _("Undo")),
            sensitive = false
        };
        undo_button.clicked.connect (() => document_view.undo ());
        redo_button = new Gtk.Button.from_icon_name ("edit-redo-symbolic") {
            tooltip_text = Granite.markup_accel_tooltip ({ "<Control><Shift>z" }, _("Redo")),
            sensitive = false
        };
        redo_button.clicked.connect (() => document_view.redo ());
        save_button = new Gtk.Button.from_icon_name ("document-save") {
            tooltip_text = Granite.markup_accel_tooltip ({ "<Control>s" }, _("Save")),
            action_name = "win.save"
        };

        var menu = new Menu ();
        menu.append (_("Save As…"), "win.save-as");
        menu.append (_("Export as PDF…"), "win.export-pdf");
        var app_section = new Menu ();
        app_section.append (_("About Quill"), "win.about");
        menu.append_section (null, app_section);
        var menu_button = new Gtk.MenuButton () {
            icon_name = "open-menu",
            menu_model = menu,
            tooltip_text = _("Menu"),
            primary = true
        };

        var find_button = new Gtk.Button.from_icon_name ("edit-find-symbolic") {
            tooltip_text = Granite.markup_accel_tooltip ({ "<Control>f" }, _("Find…"))
        };
        find_button.clicked.connect (() => document_view.show_find ());

        title_label = new Gtk.Label (_("Quill"));
        title_label.add_css_class ("title");

        var header = new Gtk.HeaderBar () {
            title_widget = title_label
        };
        header.add_css_class (Granite.STYLE_CLASS_FLAT);
        header.pack_start (new_button);
        header.pack_start (open_button);
        header.pack_start (save_button);
        header.pack_start (undo_button);
        header.pack_start (redo_button);
        header.pack_end (menu_button);
        header.pack_end (find_button);
        set_titlebar (header);

        var welcome = new Granite.Placeholder (_("Write Something")) {
            description = _("Start a new document or open an existing one. Quill works with DOCX, ODT, RTF, Markdown and plain text."),
            icon = new ThemedIcon ("com.oculusdesktop.quill")
        };
        var welcome_new = welcome.append_button (
            new ThemedIcon ("document-new"),
            _("New Document"),
            _("Start with a blank page")
        );
        welcome_new.clicked.connect (on_new);
        var welcome_open = welcome.append_button (
            new ThemedIcon ("document-open"),
            _("Open a Document"),
            _("Choose a file from your computer")
        );
        welcome_open.clicked.connect (on_open);

        document_view.edit_state_changed.connect (on_edit_state_changed);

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
            if (!close_confirmed && has_unsaved_changes ()) {
                confirm_close.begin ();
                return true;
            }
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

        save_action = new SimpleAction ("save", null);
        save_action.activate.connect (() => save.begin ());
        add_action (save_action);

        save_as_action = new SimpleAction ("save-as", null);
        save_as_action.activate.connect (() => save_as.begin ());
        add_action (save_as_action);

        export_action = new SimpleAction ("export-pdf", null);
        export_action.activate.connect (() => export_pdf.begin ());
        add_action (export_action);
        save_action.set_enabled (false);
        save_as_action.set_enabled (false);
        export_action.set_enabled (false);

        var about = new SimpleAction ("about", null);
        about.activate.connect (show_about);
        add_action (about);

        var open = new SimpleAction ("open", null);
        open.activate.connect (on_open);
        add_action (open);

        var new_action = new SimpleAction ("new", null);
        new_action.activate.connect (on_new);
        add_action (new_action);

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

    /** One document per window: a window that already has one opens the new document in another. */
    private void on_new () {
        if (document_view.page_count == 0 && !opening) {
            start_new ();
            return;
        }
        var window = new MainWindow (application);
        window.start_new ();
        window.present ();
    }

    /** Starts an untitled document in this window (null template: blank). */
    public void start_new (string? template = null) {
        if (opening) {
            return;
        }
        opening = true;
        stack.visible_child_name = "document";
        document_view.new_document.begin (template, (obj, res) => {
            var error = document_view.new_document.end (res);
            opening = false;
            if (error != null) {
                if (document_view.page_count == 0) {
                    stack.visible_child_name = "welcome";
                }
                toast_overlay.add_toast (new Adw.Toast (_("Couldn’t create a new document")));
                message ("New document failed: %s", error);
                return;
            }
            document_name = _("Untitled Document");
            update_title ();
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
        open_checked.begin (file);
    }

    /** Opens `file`, first offering to save changes to the document being replaced. */
    private async void open_checked (File file) {
        if (opening) {
            return;
        }
        if (has_unsaved_changes ()) {
            var choice = yield ask_unsaved (_("Save changes before opening another document?"));
            if (choice == UnsavedChoice.CANCEL || (choice == UnsavedChoice.SAVE && !(yield save ()))) {
                return;
            }
        }
        start_open (file);
    }

    private void start_open (File file) {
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

            document_name = name;
            update_title ();
            stack.visible_child_name = "document";
        });
    }

    private void on_edit_state_changed () {
        var state = document_view.edit_state;
        undo_button.sensitive = state != null && state.can_undo;
        redo_button.sensitive = state != null && state.can_redo;
        undo_button.tooltip_markup = Granite.markup_accel_tooltip ({ "<Control>z" },
            state != null && state.undo_label != null ? _("Undo %s").printf (state.undo_label) : _("Undo"));
        redo_button.tooltip_markup = Granite.markup_accel_tooltip ({ "<Control><Shift>z" },
            state != null && state.redo_label != null ? _("Redo %s").printf (state.redo_label) : _("Redo"));
        save_action.set_enabled (state != null);
        save_as_action.set_enabled (state != null);
        export_action.set_enabled (state != null);
        update_title ();
    }

    // A bullet before the name marks changes that are not saved. Saving arrives with milestone 5.
    private void update_title () {
        if (document_name == "") {
            return;
        }
        var state = document_view.edit_state;
        var text = state != null && state.dirty ? "• " + document_name : document_name;
        title_label.label = text;
        title = text;
    }

    private void show_about () {
        var dialog = new Adw.AboutDialog () {
            application_name = _("Quill"),
            application_icon = "com.oculusdesktop.quill",
            developer_name = "Oculus Desktop Project",
            version = VERSION,
            comments = _("Write and edit documents. Quill is not affiliated with or endorsed by Microsoft."),
            website = "https://oculusdesktop.com/",
            issue_url = "https://github.com/oculus-desktop/oculus-quill/issues",
            copyright = "© 2026 Oculus Desktop Project",
            license_type = Gtk.License.GPL_3_0,
            translator_credits = _("translator-credits")
        };
        dialog.add_legal_section (
            "WordCraft",
            "© 2026 ArtCraft Team and the WordCraft contributors",
            Gtk.License.MIT_X11,
            null
        );
        dialog.add_acknowledgement_section (_("Document engine"), { "WordCraft https://github.com/storytold/wordcraft" });
        dialog.present (this);
    }

    // --- Saving ----------------------------------------------------------------------------

    private enum UnsavedChoice {
        CANCEL,
        DISCARD,
        SAVE
    }

    /** Closes without asking about unsaved changes (tests, and after the user chose Discard). */
    public void force_close () {
        close_confirmed = true;
        close ();
    }

    public bool has_unsaved_changes () {
        var state = document_view.edit_state;
        return state != null && state.dirty;
    }

    private async UnsavedChoice ask_unsaved (string message) {
        var dialog = new Gtk.AlertDialog ("%s", message);
        dialog.detail = _("If you don’t save, your changes will be lost.");
        dialog.buttons = { _("Cancel"), _("Discard Changes"), _("Save") };
        dialog.cancel_button = 0;
        dialog.default_button = 2;
        try {
            var index = yield dialog.choose (this, null);
            return (UnsavedChoice) index;
        } catch (Error e) {
            return UnsavedChoice.CANCEL;
        }
    }

    private async void confirm_close () {
        var name = document_name != "" ? document_name : _("this document");
        var choice = yield ask_unsaved (_("Save changes to “%s” before closing?").printf (name));
        if (choice == UnsavedChoice.CANCEL || (choice == UnsavedChoice.SAVE && !(yield save ()))) {
            return;
        }
        close_confirmed = true;
        close ();
    }

    private static bool is_writable_path (string path) {
        var dot = path.last_index_of_char ('.');
        if (dot < 0) {
            return false;
        }
        var extension = path.substring (dot + 1).down ();
        foreach (var known in WRITABLE) {
            if (known == extension) {
                return true;
            }
        }
        return false;
    }

    /** Saves the document. Returns true if its changes are now on disk. */
    public async bool save () {
        var state = document_view.edit_state;
        if (state == null || busy_saving) {
            return false;
        }
        if (state.path == null || !is_writable_path (state.path)) {
            return yield save_as ();
        }
        busy_saving = true;
        var result = yield document_view.save_in_place ();
        busy_saving = false;
        if (!result.ok) {
            show_save_error (document_name, result.error);
            return false;
        }
        return true;
    }

    /** Asks where to save, then saves there. Returns true on success. */
    public async bool save_as () {
        if (document_view.edit_state == null || busy_saving) {
            return false;
        }
        var path = yield choose_file (_("Save As"), suggested_name ("docx"), true);
        if (path == null) {
            return false;
        }
        return yield save_as_path (path);
    }

    public async bool save_as_path (string path) {
        busy_saving = true;
        var result = yield document_view.save_as (path);
        busy_saving = false;
        if (!result.ok) {
            show_save_error (Path.get_basename (path), result.error);
            return false;
        }
        document_name = Path.get_basename (path);
        update_title ();
        return true;
    }

    public async bool export_pdf () {
        if (document_view.edit_state == null) {
            return false;
        }
        var path = yield choose_file (_("Export as PDF"), suggested_name ("pdf"), false);
        if (path == null) {
            return false;
        }
        return yield export_pdf_to (path);
    }

    public async bool export_pdf_to (string path) {
        var result = yield document_view.export_pdf (path);
        if (!result.ok) {
            toast_overlay.add_toast (new Adw.Toast (_("Couldn’t export “%s”").printf (Path.get_basename (path))));
            message ("Export failed: %s", result.error ?? "unknown error");
            return false;
        }
        toast_overlay.add_toast (new Adw.Toast (_("Exported “%s”").printf (Path.get_basename (path))));
        return true;
    }

    private string suggested_name (string extension) {
        var name = document_name != "" ? document_name : _("Untitled");
        var dot = name.last_index_of_char ('.');
        var stem = dot > 0 ? name.substring (0, dot) : name;
        return "%s.%s".printf (stem, extension);
    }

    private async string? choose_file (string title, string initial_name, bool document_formats) {
        var dialog = new Gtk.FileDialog () {
            title = title,
            initial_name = initial_name
        };
        var state = document_view.edit_state;
        if (state != null && state.path != null) {
            dialog.initial_folder = File.new_for_path (state.path).get_parent ();
        }
        try {
            var file = yield dialog.save (this, null);
            var path = file.get_path ();
            if (path == null) {
                return null;
            }
            // A name with no extension the engine understands would not say what format to write.
            if (document_formats && !is_writable_path (path)) {
                path += ".docx";
            } else if (!document_formats && !path.down ().has_suffix (".pdf")) {
                path += ".pdf";
            }
            return path;
        } catch (Error e) {
            if (!(e is Gtk.DialogError.DISMISSED)) {
                warning ("File dialog: %s", e.message);
            }
            return null;
        }
    }

    private void show_save_error (string name, string? detail) {
        toast_overlay.add_toast (new Adw.Toast (_("Couldn’t save “%s”").printf (name)));
        message ("Save failed: %s", detail ?? "unknown error");
    }

    private void show_open_error (string name, string detail) {
        toast_overlay.add_toast (new Adw.Toast (_("Couldn’t open “%s”").printf (name)));
        // A file that cannot be read is a user-level condition, not a program fault.
        message ("Open failed: %s", detail);
    }
}
