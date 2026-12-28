/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

public class Quill.Application : OculusCraft.Application {
    public static GLib.Settings settings;
    public static OculusCraft.Recovery recovery;

    static construct {
        settings = new Settings ("com.oculusdesktop.quill");
        GLib.Intl.setlocale (LocaleCategory.ALL, "");
        GLib.Intl.bindtextdomain (GETTEXT_PACKAGE, LOCALEDIR);
        GLib.Intl.bind_textdomain_codeset (GETTEXT_PACKAGE, "UTF-8");
        GLib.Intl.textdomain (GETTEXT_PACKAGE);
        recovery = new OculusCraft.Recovery ("quill", _("Untitled Document"), { "docx" });
    }

    public Application () {
        base ("com.oculusdesktop.quill", _("Start a new document"));
    }

    protected override OculusCraft.AppWindow create_window () {
        return new MainWindow (this);
    }

    protected override void configure () {
        Style.load ();
        set_accels_for_action ("app.quit", { "<Control>q" });
        set_accels_for_action ("win.new", { "<Control>n" });
        set_accels_for_action ("win.new-from-template", { "<Control><Shift>n" });
        set_accels_for_action ("win.undo", { "<Control>z" });
        set_accels_for_action ("win.thesaurus", { "<Shift>F7" });
        set_accels_for_action ("win.redo", { "<Control><Shift>z", "<Control>y" });
        set_accels_for_action ("win.find", { "<Control>f" });
        set_accels_for_action ("win.insert-link", { "<Control>k" });
        set_accels_for_action ("win.insert-page-break", { "<Control>Return" });
        set_accels_for_action ("win.replace", { "<Control>h" });
        set_accels_for_action ("win.goto-page", { "<Control><Alt>g" });
        set_accels_for_action ("win.insert-footnote", { "<Control><Alt>f" });
        set_accels_for_action ("win.font-dialog", { "<Control>d" });
        // Word's keys and Writer's.
        set_accels_for_action ("win.heading1", { "<Control><Alt>1", "<Control>1" });
        set_accels_for_action ("win.heading2", { "<Control><Alt>2", "<Control>2" });
        set_accels_for_action ("win.heading3", { "<Control><Alt>3", "<Control>3" });
        set_accels_for_action ("win.body-text", { "<Control><Alt>0" });
        set_accels_for_action ("win.update-fields", { "F9" });
        set_accels_for_action ("win.full-screen", { "F11" });
        // F10 is the main menu's.
        set_accels_for_action ("win.focus-mode", { "<Control><Shift>f" });
        set_accels_for_action ("win.select-next-object", { "F4" });
        set_accels_for_action ("win.select-previous-object", { "<Shift>F4" });
        set_accels_for_action ("win.read-aloud", { "<Control><Alt>r" });
        set_accels_for_action ("win.print", { "<Control>p" });
        set_accels_for_action ("win.navigation", { "F8" });
        set_accels_for_action ("win.ask", { "<Control><Alt>a" });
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
        set_accels_for_action ("win.numbering", { "<Control><Shift>7" });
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
}
