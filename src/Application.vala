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
        set_accels_for_action ("app.quit", { "<Control>q" });
        set_accels_for_action ("win.new", { "<Control>n" });
        set_accels_for_action ("win.open", { "<Control>o" });
        set_accels_for_action ("win.save", { "<Control>s" });
        set_accels_for_action ("win.save-as", { "<Control><Shift>s" });
        set_accels_for_action ("win.zoom-in", { "<Control>plus", "<Control>equal", "<Control>KP_Add" });
        set_accels_for_action ("win.zoom-out", { "<Control>minus", "<Control>KP_Subtract" });
        set_accels_for_action ("win.zoom-reset", { "<Control>0", "<Control>KP_0" });
    }

    protected override void activate () {
        var win = active_window as MainWindow;
        if (win == null) {
            win = new MainWindow (this);
        }
        win.present ();
    }

    protected override void open (File[] files, string hint) {
        activate ();
        var win = (MainWindow) active_window;
        foreach (var file in files) {
            win.open_file (file);
        }
    }
}
