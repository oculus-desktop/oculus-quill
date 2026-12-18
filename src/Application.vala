/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

public class Quill.Application : Gtk.Application {
    public static GLib.Settings settings;

    public Application () {
        Object (
            application_id: "com.oculusdesktop.quill",
            flags: ApplicationFlags.HANDLES_OPEN
        );
        add_main_option ("new-document", 'n', OptionFlags.NONE, OptionArg.NONE,
            _("Start a new document"), null);
    }

    private bool new_document_requested = false;

    protected override int handle_local_options (VariantDict options) {
        if (!options.contains ("new-document")) {
            return -1;
        }
        try {
            register (null);
        } catch (Error e) {
            warning ("register: %s", e.message);
            return -1;
        }
        if (is_remote) {
            // Quill is already running: ask it to make the document, then leave.
            activate_action ("new-document", null);
            return 0;
        }
        // First instance: carry on starting up, and make the document when activated.
        new_document_requested = true;
        return -1;
    }

    /** Tooltip markup with the accelerators currently bound to `action`, e.g. "Save  Ctrl+S". */
    public static string accel_tooltip (string action, string label) {
        var app = GLib.Application.get_default () as Gtk.Application;
        var accels = app != null ? app.get_accels_for_action (action) : new string[0];
        return Granite.markup_accel_tooltip (accels, label);
    }

    static construct {
        settings = new Settings ("com.oculusdesktop.quill");
        GLib.Intl.setlocale (LocaleCategory.ALL, "");
        GLib.Intl.bindtextdomain (GETTEXT_PACKAGE, LOCALEDIR);
        GLib.Intl.bind_textdomain_codeset (GETTEXT_PACKAGE, "UTF-8");
        GLib.Intl.textdomain (GETTEXT_PACKAGE);
    }

    protected override void startup () {
        base.startup ();
        Granite.init ();
        Adw.init ();
        Style.load ();

        var quit_action = new SimpleAction ("quit", null);
        // Close the windows rather than quitting outright, so each can ask about unsaved changes.
        quit_action.activate.connect (() => {
            foreach (var window in get_windows ()) {
                window.close ();
            }
        });
        add_action (quit_action);

        var new_document = new SimpleAction ("new-document", null);
        new_document.activate.connect (() => {
            var win = find_window ();
            if (win == null) {
                win = new MainWindow (this);
                win.start_new ();
                win.present ();
            } else {
                win.activate_action ("new", null);
                win.present ();
            }
        });
        add_action (new_document);
        set_accels_for_action ("app.quit", { "<Control>q" });
        set_accels_for_action ("win.new", { "<Control>n" });
        set_accels_for_action ("win.new-from-template", { "<Control><Shift>n" });
        set_accels_for_action ("win.undo", { "<Control>z" });
        set_accels_for_action ("win.redo", { "<Control><Shift>z", "<Control>y" });
        set_accels_for_action ("win.find", { "<Control>f" });
        set_accels_for_action ("win.insert-link", { "<Control>k" });
        set_accels_for_action ("win.insert-page-break", { "<Control>Return" });
        set_accels_for_action ("win.replace", { "<Control>h" });
        set_accels_for_action ("win.goto-page", { "<Control><Alt>g" });
        set_accels_for_action ("win.update-fields", { "F9" });
        set_accels_for_action ("win.full-screen", { "F11" });
        set_accels_for_action ("win.focus-mode", { "F10" });
        set_accels_for_action ("win.read-aloud", { "<Control><Alt>r" });
        set_accels_for_action ("win.print", { "<Control>p" });
        set_accels_for_action ("win.navigation", { "F8" });
        set_accels_for_action ("win.track-changes", { "<Control><Shift>e" });
        set_accels_for_action ("win.new-comment", { "<Control><Alt>m" });
        set_accels_for_action ("win.paragraph-marks", { "<Control><Shift>8" });
        set_accels_for_action ("win.word-count", { "<Control><Shift>c" });
        set_accels_for_action ("win.find-next", { "<Control>g", "F3" });
        set_accels_for_action ("win.find-previous", { "<Control><Shift>g", "<Shift>F3" });
        set_accels_for_action ("win.bold", { "<Control>b" });
        set_accels_for_action ("win.italic", { "<Control>i" });
        set_accels_for_action ("win.underline", { "<Control>u" });
        set_accels_for_action ("win.align-left", { "<Control>l" });
        set_accels_for_action ("win.align-center", { "<Control>e" });
        set_accels_for_action ("win.align-right", { "<Control>r" });
        set_accels_for_action ("win.align-justify", { "<Control>j" });
        set_accels_for_action ("win.bullets", { "<Control><Shift>l" });
        set_accels_for_action ("win.numbering", { "<Control><Shift>n" });
        set_accels_for_action ("win.indent", { "<Control>m" });
        set_accels_for_action ("win.outdent", { "<Control><Shift>m" });
        set_accels_for_action ("win.preferences", { "<Control>comma" });
        set_accels_for_action ("win.shortcuts", { "<Control>question", "<Control>F1" });
        set_accels_for_action ("win.open", { "<Control>o" });
        set_accels_for_action ("win.save", { "<Control>s" });
        set_accels_for_action ("win.save-as", { "<Control><Shift>s" });
        set_accels_for_action ("win.zoom-in", { "<Control>plus", "<Control>equal", "<Control>KP_Add" });
        set_accels_for_action ("win.zoom-out", { "<Control>minus", "<Control>KP_Subtract" });
        set_accels_for_action ("win.zoom-reset", { "<Control>0", "<Control>KP_0" });
    }

    private bool recovery_offered = false;

    /**
     * The window a request from outside (a launcher, a second instance) should use. A window that is
     * not focused is not `active_window`, so look through all of them: prefer the active one, then one
     * still on its welcome screen, then any. Without this a launch from the dock opened a second window
     * next to the welcome screen.
     */
    private MainWindow? find_window () {
        var active = active_window as MainWindow;
        if (active != null) {
            return active;
        }
        MainWindow? any = null;
        foreach (var window in get_windows ()) {
            var candidate = window as MainWindow;
            if (candidate == null) {
                continue;
            }
            if (candidate.is_blank) {
                return candidate;
            }
            any = any ?? candidate;
        }
        return any;
    }

    protected override void activate () {
        var win = find_window ();
        if (win == null) {
            win = new MainWindow (this);
            if (new_document_requested) {
                win.start_new ();
            }
        } else if (new_document_requested) {
            win.activate_action ("new", null);
        }
        new_document_requested = false;
        win.present ();
        if (!recovery_offered) {
            recovery_offered = true;
            win.offer_recovery ();
        }
    }

    protected override void open (File[] files, string hint) {
        activate ();
        var win = find_window ();
        foreach (var file in files) {
            win.open_file (file);
        }
    }
}
