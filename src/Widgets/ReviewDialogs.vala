/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Document-level review tools: restrict editing, compare, the accessibility checker and the
// document inspector.
namespace Quill.ReviewDialogs {
    private Json.Object? object_of (string? json) {
        if (json == null) {
            return null;
        }
        try {
            var parser = new Json.Parser ();
            parser.load_from_data (json);
            return parser.get_root ().get_object ();
        } catch (Error e) {
            return null;
        }
    }

    private Adw.Dialog panel (string title, Gtk.Widget content, int width = 440) {
        var dialog = new Adw.Dialog () { title = title, content_width = width };
        var toolbar = new Adw.ToolbarView () { content = content };
        toolbar.add_top_bar (new Adw.HeaderBar ());
        dialog.child = toolbar;
        return dialog;
    }

    /** Restrict Editing: who may change what, optionally behind a password. */
    public void restrict_editing (DocumentView view, Gtk.Widget parent) {
        string[] modes = { "readOnly", "comments", "trackedChanges" };
        var mode = new Gtk.DropDown.from_strings ({ _("No changes (read only)"), _("Comments only"), _("Tracked changes only") });
        mode.update_property (Gtk.AccessibleProperty.LABEL, _("Allowed Editing"), -1);
        var password = new Gtk.PasswordEntry () { placeholder_text = _("Password (optional)"), show_peek_icon = true };
        password.update_property (Gtk.AccessibleProperty.LABEL, _("Password"), -1);
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
        box.append (mode);
        box.append (password);

        var dialog = new Adw.AlertDialog (_("Restrict Editing"),
            _("Limit what readers can change. Stopping protection needs the password, if one is set.")) {
            extra_child = box
        };
        dialog.add_response ("cancel", _("Cancel"));
        dialog.add_response ("stop", _("Stop Protection"));
        dialog.add_response ("apply", _("Restrict"));
        dialog.set_response_appearance ("apply", Adw.ResponseAppearance.SUGGESTED);
        dialog.default_response = "apply";
        dialog.close_response = "cancel";
        dialog.response.connect ((response) => {
            var b = new Json.Builder ();
            b.begin_object ();
            if (response == "apply") {
                b.set_member_name ("mode").add_string_value (modes[mode.selected]);
            } else if (response == "stop") {
                b.set_member_name ("stop").add_boolean_value (true);
            } else {
                return;
            }
            if (password.text != "") {
                b.set_member_name ("password").add_string_value (password.text);
            }
            b.end_object ();
            run_checked.begin (view, parent, "review.restrict", Json.to_string (b.get_root (), false));
        });
        dialog.present (parent);
    }

    private async void run_checked (DocumentView view, Gtk.Widget parent, string command, string params) {
        var result = yield view.run (command, params);
        if (!result.ok) {
            var failed = new Adw.AlertDialog (_("That didn’t work"), result.error ?? _("Unknown error"));
            failed.add_response ("close", _("Close"));
            failed.present (parent);
        }
    }

    /** Compare: marks the differences from another document as tracked changes in this one. */
    public async void compare (DocumentView view, Gtk.Window parent, bool combine) {
        var chooser = new Gtk.FileDialog () {
            title = combine ? _("Choose Document to Combine With") : _("Choose Revised Document")
        };
        try {
            var file = yield chooser.open (parent, null);
            var path = file.get_path ();
            if (path == null) {
                return;
            }
            var b = new Json.Builder ();
            b.begin_object ().set_member_name ("path").add_string_value (path).end_object ();
            yield run_checked (view, parent, combine ? "review.combine" : "review.compare",
                Json.to_string (b.get_root (), false));
        } catch (Error e) {
            if (!(e is Gtk.DialogError.DISMISSED)) {
                warning ("Compare: %s", e.message);
            }
        }
    }

    /** Check Accessibility: what would trip up a reader using assistive technology. */
    public async void accessibility (DocumentView view, Gtk.Widget parent) {
        var result = yield view.run ("file.accessibility", null, false);
        var report = object_of (result.result);
        if (report == null) {
            return;
        }
        var group = new Adw.PreferencesGroup ();
        var issues = report.has_member ("issues") ? report.get_array_member ("issues") : null;
        if (issues == null || issues.get_length () == 0) {
            group.add (new Adw.ActionRow () { title = _("No problems found"), subtitle = _("Nothing needs attention.") });
        } else {
            foreach (var node in issues.get_elements ()) {
                var issue = node.get_object ();
                var kind = issue.get_string_member_with_default ("kind", "");
                var row = new Adw.ActionRow () {
                    title = Markup.escape_text (issue.get_string_member_with_default ("issue", "")),
                    subtitle = kind == "tip" ? _("Suggestion") : _("Needs attention")
                };
                row.add_prefix (new Gtk.Image.from_icon_name (kind == "tip" ? "dialog-information-symbolic" : "dialog-warning-symbolic"));
                group.add (row);
            }
        }
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0) {
            margin_top = 12, margin_bottom = 18, margin_start = 18, margin_end = 18
        };
        box.append (group);
        panel (_("Accessibility Check"), box).present (parent);
    }

    /** Inspect Document: what a copy would carry along, with buttons to remove it. */
    public async void inspect (DocumentView view, Gtk.Widget parent) {
        var result = yield view.run ("file.inspect", null, false);
        var report = object_of (result.result);
        if (report == null || !report.has_member ("found")) {
            return;
        }
        var found = report.get_object_member ("found");
        var group = new Adw.PreferencesGroup () {
            description = _("Remove these before sharing the document.")
        };
        string[] keys = { "comments", "revisions", "hiddenCount" };
        string[] removals = { "comments", "revisions", "hidden" };
        string[] labels = { _("Comments"), _("Tracked changes"), _("Hidden text") };
        for (int i = 0; i < keys.length; i++) {
            var count = found.get_int_member_with_default (keys[i], 0);
            var row = new Adw.ActionRow () { title = labels[i] };
            row.add_suffix (new Gtk.Label ("%lld".printf (count)) { css_classes = { "numeric", "dim-label" } });
            if (count > 0) {
                var remove = new Gtk.Button.with_label (_("Remove")) { valign = Gtk.Align.CENTER };
                var which = removals[i];
                remove.clicked.connect (() => {
                    remove.sensitive = false;
                    run_checked.begin (view, parent, "file.inspect", "{\"remove\":[\"%s\"]}".printf (which));
                });
                row.add_suffix (remove);
            }
            group.add (row);
        }
        var properties = new Adw.ActionRow () {
            title = _("Author and properties"),
            subtitle = found.get_boolean_member_with_default ("properties", false) ? _("Present") : _("None")
        };
        if (found.get_boolean_member_with_default ("properties", false)) {
            var remove = new Gtk.Button.with_label (_("Remove")) { valign = Gtk.Align.CENTER };
            remove.clicked.connect (() => {
                remove.sensitive = false;
                run_checked.begin (view, parent, "file.inspect", "{\"remove\":[\"properties\"]}");
            });
            properties.add_suffix (remove);
        }
        group.add (properties);
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0) {
            margin_top = 12, margin_bottom = 18, margin_start = 18, margin_end = 18
        };
        box.append (group);
        panel (_("Inspect Document"), box).present (parent);
    }
}
