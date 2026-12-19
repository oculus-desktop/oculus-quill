/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Document-level review tools: restrict editing, compare, the accessibility checker and the
// document inspector.
using OculusCraft;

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

    /** Restrict Editing: who may change what, optionally behind a password. */
    public void restrict_editing (DocumentView view, Gtk.Widget parent) {
        string[] modes = { "readOnly", "comments", "trackedChanges" };
        var mode = new Gtk.DropDown.from_strings ({ _("No changes (read only)"), _("Comments only"), _("Tracked changes only") });
        var password = new Gtk.PasswordEntry () { show_peek_icon = true };
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
        box.append (InsertDialogs.labelled (_("Allowed editing"), mode));
        box.append (InsertDialogs.labelled (_("Password (optional)"), password));

        var dialog = new OculusCraft.AlertDialog (_("Restrict Editing"),
            _("Limit what readers can change. Stopping protection needs the password, if one is set.")) {
            extra_child = box,
            icon_name = "dialog-password"
        };
        dialog.add_response ("cancel", _("Cancel"));
        dialog.add_response ("stop", _("Stop Protection"));
        dialog.add_response ("apply", _("Restrict"));
        dialog.set_response_appearance ("apply", OculusCraft.Appearance.SUGGESTED);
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
        mode.grab_focus ();
    }

    private async void run_checked (DocumentView view, Gtk.Widget parent, string command, string params) {
        var result = yield view.run (command, params);
        if (!result.ok) {
            var failed = new OculusCraft.AlertDialog (_("That didn’t work"), result.error ?? _("Unknown error"));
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

    /** Document Properties: what the file says about itself. */
    public async void document_properties (DocumentView view, Gtk.Widget parent) {
        var result = yield view.run ("file.properties", "{}", false);
        var current = object_of (result.result);
        if (current == null) {
            return;
        }
        string[] read = { "title", "subject", "creator", "keywords" };
        string[] write = { "title", "subject", "author", "keywords" };
        string[] labels = { _("Title:"), _("Subject:"), _("Author:"), _("Keywords:") };
        var form = new OculusCraft.Form ();
        Gtk.Entry[] entries = {};
        for (int i = 0; i < read.length; i++) {
            var entry = new Gtk.Entry () {
                text = current.get_string_member_with_default (read[i], ""), hexpand = true, activates_default = true
            };
            form.row (labels[i], entry);
            entries += entry;
        }
        var panel = new OculusCraft.Panel (_("Document Properties"), form, 420, _("Apply"));
        panel.applied.connect (() => {
            var b = new Json.Builder ();
            b.begin_object ();
            for (int i = 0; i < write.length; i++) {
                b.set_member_name (write[i]).add_string_value (entries[i].text);
            }
            b.end_object ();
            view.run.begin ("file.properties", Json.to_string (b.get_root (), false), false);
        });
        panel.show_over (parent);
        entries[0].grab_focus ();
    }

    /** Check Accessibility: what would trip up a reader using assistive technology. */
    public async void accessibility (DocumentView view, Gtk.Widget parent) {
        var result = yield view.run ("file.accessibility", null, false);
        var report = object_of (result.result);
        if (report == null) {
            return;
        }
        var list = new Gtk.Box (Gtk.Orientation.VERTICAL, 12) { width_request = 440 };
        var issues = report.has_member ("issues") ? report.get_array_member ("issues") : null;
        Panel? panel = null;
        if (issues == null || issues.get_length () == 0) {
            list.append (new Gtk.Label (_("No problems found. Nothing needs attention.")) { halign = Gtk.Align.START });
        } else {
            foreach (var node in issues.get_elements ()) {
                var issue = node.get_object ();
                var tip = issue.get_string_member_with_default ("kind", "") == "tip";
                var text = new Gtk.Label (issue.get_string_member_with_default ("issue", "")) {
                    halign = Gtk.Align.START, xalign = 0, wrap = true, hexpand = true
                };
                var sub = new Gtk.Label (tip ? _("Suggestion") : _("Needs attention")) { halign = Gtk.Align.START };
                sub.add_css_class ("dim-label");
                var col = new Gtk.Box (Gtk.Orientation.VERTICAL, 2) { hexpand = true };
                col.append (text);
                col.append (sub);
                var fix = issue.get_string_member_with_default ("fix", "");
                // The engine's advice names its own commands and panes; say where to do it here.
                switch (issue.get_string_member_with_default ("rule", "")) {
                    case "docTitle":
                        fix = _("Set a title in Document Properties, in the main menu.");
                        break;
                    case "tableAltText":
                        fix = _("Add a title or description in Table Properties, in the Table menu.");
                        break;
                    case "altText":
                        fix = _("Right-click it, choose Format Object, then describe it or mark it decorative.");
                        break;
                    case "floating":
                        fix = _("Set its wrapping to In Line with Text in Format Object.");
                        break;
                    case "blankParagraphs":
                        fix = _("Use space before or after in the Paragraph dialog, or a page break.");
                        break;
                    default:
                        break;
                }
                if (fix != "") {
                    col.append (new Gtk.Label (fix) { halign = Gtk.Align.START, xalign = 0, wrap = true });
                }
                var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
                row.append (new Gtk.Image.from_icon_name (tip ? "dialog-information" : "dialog-warning") { pixel_size = 24, valign = Gtk.Align.START });
                row.append (col);

                // Go To puts the caret (or the selection) where the problem is; the action then fixes it there.
                var buttons = new Gtk.Box (Gtk.Orientation.VERTICAL, 6) { valign = Gtk.Align.START };
                var go = new Gtk.Button.with_label (_("Go To"));
                go.clicked.connect (() => {
                    panel.destroy ();
                    go_to_issue.begin (view, issue, false);
                });
                buttons.append (go);
                if (issue.has_member ("action") && issue.get_member ("action").get_node_type () == Json.NodeType.OBJECT) {
                    var action = issue.get_object_member ("action");
                    var fix_button = new Gtk.Button.with_label (action.get_string_member_with_default ("label", _("Fix")));
                    fix_button.clicked.connect (() => {
                        panel.destroy ();
                        go_to_issue.begin (view, issue, true, parent);
                    });
                    buttons.append (fix_button);
                }
                row.append (buttons);
                list.append (row);
            }
        }
        var scroller = new Gtk.ScrolledWindow () {
            child = list, min_content_height = 120, max_content_height = 420, propagate_natural_height = true,
            hscrollbar_policy = Gtk.PolicyType.NEVER
        };
        panel = new Panel (_("Check Accessibility"), scroller, 520);
        panel.show_over (parent);
    }

    /** Moves to an accessibility finding; with `fix`, runs its action there and checks again. */
    private async void go_to_issue (DocumentView view, Json.Object issue, bool fix, Gtk.Widget? parent = null) {
        if (issue.has_member ("select") && issue.get_member ("select").get_node_type () == Json.NodeType.OBJECT) {
            yield view.run ("select.range", Json.to_string (issue.get_member ("select"), false), true);
        } else if (issue.has_member ("pos") && issue.get_member ("pos").get_node_type () == Json.NodeType.OBJECT) {
            var b = new Json.Builder ();
            b.begin_object ().set_member_name ("pos").add_value (issue.get_member ("pos").copy ()).end_object ();
            yield view.run ("caret.set", Json.to_string (b.get_root (), false), true);
        }
        if (!fix) {
            return;
        }
        var action = issue.get_object_member ("action");
        var params_json = action.has_member ("params") ? Json.to_string (action.get_member ("params"), false) : "{}";
        yield view.run (action.get_string_member_with_default ("command", ""), params_json, true);
        yield accessibility (view, parent);
    }

    /** Inspect Document: what a copy would carry along, with buttons to remove it. */
    public async void inspect (DocumentView view, Gtk.Widget parent) {
        var result = yield view.run ("file.inspect", null, false);
        var report = object_of (result.result);
        if (report == null || !report.has_member ("found")) {
            return;
        }
        var found = report.get_object_member ("found");
        var form = new Form ();
        string[] keys = { "comments", "revisions", "hiddenCount" };
        string[] removals = { "comments", "revisions", "hidden" };
        string[] labels = { _("Comments:"), _("Tracked changes:"), _("Hidden text:") };
        for (int i = 0; i < keys.length; i++) {
            var count = found.get_int_member_with_default (keys[i], 0);
            var cell = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
            cell.append (new Gtk.Label ("%lld".printf (count)) { width_chars = 3, xalign = 0 });
            if (count > 0) {
                var remove = new Gtk.Button.with_label (_("Remove"));
                var which = removals[i];
                remove.clicked.connect (() => {
                    remove.sensitive = false;
                    run_checked.begin (view, parent, "file.inspect", "{\"remove\":[\"%s\"]}".printf (which));
                });
                cell.append (remove);
            }
            form.row (labels[i], cell);
        }
        var props = found.get_boolean_member_with_default ("properties", false);
        var props_cell = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
        props_cell.append (new Gtk.Label (props ? _("Present") : _("None")) { width_chars = 7, xalign = 0 });
        if (props) {
            var remove = new Gtk.Button.with_label (_("Remove"));
            remove.clicked.connect (() => {
                remove.sensitive = false;
                run_checked.begin (view, parent, "file.inspect", "{\"remove\":[\"properties\"]}");
            });
            props_cell.append (remove);
        }
        form.row (_("Author and properties:"), props_cell);
        var note = new Gtk.Label (_("Remove these before sharing the document.")) { halign = Gtk.Align.START, margin_top = 12 };
        note.add_css_class ("dim-label");
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
        box.append (form);
        box.append (note);
        new Panel (_("Inspect Document"), box).show_over (parent);
    }
}
