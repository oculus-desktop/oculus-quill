/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Sidebar listing the document's headings (and bookmarks); activating one moves the caret there.
public class Quill.NavigationPane : Gtk.Box {
    public DocumentView view { get; construct; }

    private Gtk.ListBox list;
    private Gtk.Stack stack;
    private Gtk.Stack modes;
    private Gtk.ListBox comment_list;
    private Gtk.Stack comment_stack;
    private uint64 listed_revision = uint64.MAX;
    private uint refresh_source = 0;
    private int64[] blocks = {};
    private string?[] bookmarks = {};

    public NavigationPane (DocumentView view) {
        Object (view: view, orientation: Gtk.Orientation.VERTICAL, spacing: 0);
    }

    construct {
        list = new Gtk.ListBox () { selection_mode = Gtk.SelectionMode.NONE };
        list.add_css_class ("navigation-sidebar");
        list.update_property (Gtk.AccessibleProperty.LABEL, _("Document Headings"), -1);
        list.row_activated.connect (on_row_activated);

        var empty = new Granite.Placeholder (_("No Headings")) {
            description = _("Headings you add to the document appear here.")
        };
        stack = new Gtk.Stack ();
        stack.add_named (new Gtk.ScrolledWindow () { child = list, vexpand = true, hscrollbar_policy = Gtk.PolicyType.NEVER }, "list");
        stack.add_named (empty, "empty");

        comment_list = new Gtk.ListBox () { selection_mode = Gtk.SelectionMode.NONE };
        comment_list.add_css_class ("rich-list");
        comment_list.update_property (Gtk.AccessibleProperty.LABEL, _("Comments"), -1);
        var no_comments = new Granite.Placeholder (_("No Comments")) {
            description = _("Select text and choose New Comment to add one.")
        };
        comment_stack = new Gtk.Stack ();
        comment_stack.add_named (new Gtk.ScrolledWindow () { child = comment_list, vexpand = true, hscrollbar_policy = Gtk.PolicyType.NEVER }, "list");
        comment_stack.add_named (no_comments, "empty");

        modes = new Gtk.Stack ();
        modes.add_titled (stack, "headings", _("Headings"));
        modes.add_titled (comment_stack, "comments", _("Comments"));
        modes.add_titled (build_merge_page (), "merge", _("Merge"));
        modes.notify["visible-child-name"].connect (refresh_now);
        var switcher = new Gtk.StackSwitcher () { stack = modes, halign = Gtk.Align.CENTER, margin_top = 6, margin_bottom = 6 };
        append (switcher);
        append (modes);

        view.edit_state_changed.connect (schedule_refresh);
    }

    public override void dispose () {
        if (refresh_source != 0) {
            Source.remove (refresh_source);
            refresh_source = 0;
        }
        base.dispose ();
    }

    public void refresh_now () {
        listed_revision = uint64.MAX;
        schedule_refresh ();
    }

    private void schedule_refresh () {
        if (!get_mapped () || refresh_source != 0 || view.edit_state == null
            || view.edit_state.revision == listed_revision) {
            return;
        }
        refresh_source = Timeout.add (300, () => {
            refresh_source = 0;
            refresh.begin ();
            return Source.REMOVE;
        });
    }

    private async void refresh () {
        if (view.edit_state == null) {
            return;
        }
        var revision = view.edit_state.revision;
        if (modes.visible_child_name == "comments") {
            yield refresh_comments (revision);
            return;
        }
        var result = yield view.session.execute ("link.targets", "{\"name\":\"\"}");
        if (!result.ok || result.result == null) {
            return;
        }
        listed_revision = revision;

        Json.Object root;
        try {
            var parser = new Json.Parser ();
            parser.load_from_data (result.result);
            root = parser.get_root ().get_object ();
        } catch (Error e) {
            return;
        }

        Gtk.Widget? row;
        while ((row = list.get_first_child ()) != null) {
            list.remove (row);
        }
        blocks = {};
        bookmarks = {};
        if (root.has_member ("headings")) {
            foreach (var node in root.get_array_member ("headings").get_elements ()) {
                var h = node.get_object ();
                var level = (int) h.get_int_member_with_default ("level", 1);
                add_row (h.get_string_member_with_default ("text", ""), level - 1, "");
                blocks += h.get_int_member_with_default ("block", 0);
                bookmarks += null;
            }
        }
        if (root.has_member ("bookmarks")) {
            foreach (var node in root.get_array_member ("bookmarks").get_elements ()) {
                add_row (node.get_string (), 0, "bookmark-new-symbolic");
                blocks += -1;
                bookmarks += node.get_string ();
            }
        }
        stack.visible_child_name = blocks.length > 0 ? "list" : "empty";
    }

    private void add_row (string text, int indent, string icon) {
        var label = new Gtk.Label (text != "" ? text : _("(Empty heading)")) {
            halign = Gtk.Align.START,
            ellipsize = Pango.EllipsizeMode.END,
            hexpand = true,
            margin_start = indent * 12
        };
        var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
        if (icon != "") {
            box.append (new Gtk.Image.from_icon_name (icon));
        }
        box.append (label);
        list.append (new Gtk.ListBoxRow () { child = box });
    }

    private void on_row_activated (Gtk.ListBoxRow row) {
        var i = row.get_index ();
        if (i < 0 || i >= blocks.length) {
            return;
        }
        if (blocks[i] >= 0) {
            view.go_to_heading (blocks[i]);
        } else {
            var b = new Json.Builder ();
            b.begin_object ().set_member_name ("bookmark").add_string_value (bookmarks[i]).end_object ();
            view.run.begin ("edit.goto", Json.to_string (b.get_root (), false));
        }
        view.grab_focus_canvas ();
    }

    private async void refresh_comments (uint64 revision) {
        var result = yield view.session.execute ("review.comments", null);
        if (!result.ok || result.result == null) {
            return;
        }
        listed_revision = revision;
        Json.Array items;
        try {
            var parser = new Json.Parser ();
            parser.load_from_data (result.result);
            items = parser.get_root ().get_array ();
        } catch (Error e) {
            return;
        }
        Gtk.Widget? row;
        while ((row = comment_list.get_first_child ()) != null) {
            comment_list.remove (row);
        }
        foreach (var node in items.get_elements ()) {
            var c = node.get_object ();
            var id = c.get_int_member_with_default ("id", 0);
            var resolved = c.get_boolean_member_with_default ("resolved", false);
            var author = new Gtk.Label (c.get_string_member_with_default ("author", "")) {
                halign = Gtk.Align.START, xalign = 0, ellipsize = Pango.EllipsizeMode.END
            };
            author.add_css_class ("heading");
            var text = new Gtk.Label (c.get_string_member_with_default ("text", "")) {
                halign = Gtk.Align.START, xalign = 0, wrap = true, selectable = true
            };
            var column = new Gtk.Box (Gtk.Orientation.VERTICAL, 2) { hexpand = true };
            column.append (author);
            column.append (text);
            var resolve = new Gtk.ToggleButton () {
                icon_name = "object-select-symbolic",
                active = resolved,
                valign = Gtk.Align.START,
                tooltip_text = _("Resolve")
            };
            resolve.add_css_class ("flat");
            resolve.update_property (Gtk.AccessibleProperty.LABEL, _("Resolve"), -1);
            resolve.toggled.connect (() => view.run.begin ("review.resolveComment",
                "{\"id\":%lld,\"value\":%s}".printf (id, resolve.active ? "true" : "false"), false));
            var remove = new Gtk.Button.from_icon_name ("edit-delete-symbolic") {
                valign = Gtk.Align.START,
                tooltip_text = _("Delete Comment")
            };
            remove.add_css_class ("flat");
            remove.update_property (Gtk.AccessibleProperty.LABEL, _("Delete Comment"), -1);
            remove.clicked.connect (() => view.run.begin ("review.deleteComment", "{\"id\":%lld}".printf (id), false));
            var replying = c.has_member ("parent") && !c.get_null_member ("parent");
            if (replying) {
                column.margin_start = 18;
            } else {
                column.append (reply_button (id));
            }
            var entry = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            if (resolved) {
                entry.add_css_class ("dim-label");
            }
            entry.append (column);
            entry.append (resolve);
            entry.append (remove);
            comment_list.append (entry);
        }
        comment_stack.visible_child_name = items.get_length () > 0 ? "list" : "empty";
    }

    private Gtk.Widget reply_button (int64 id) {
        var text = new Gtk.Entry () { placeholder_text = _("Reply"), activates_default = false };
        text.update_property (Gtk.AccessibleProperty.LABEL, _("Reply"), -1);
        var popover = new Gtk.Popover () { child = text };
        text.activate.connect (() => {
            if (text.text.strip () != "") {
                var b = new Json.Builder ();
                b.begin_object ().set_member_name ("id").add_int_value (id)
                    .set_member_name ("text").add_string_value (text.text.strip ()).end_object ();
                view.run.begin ("review.reply", Json.to_string (b.get_root (), false), false);
                popover.popdown ();
            }
        });
        var button = new Gtk.MenuButton () { label = _("Reply"), popover = popover, halign = Gtk.Align.START };
        button.add_css_class ("flat");
        return button;
    }

    // ---- Mail merge -----------------------------------------------------------------------------

    private Gtk.Box merge_fields;
    private Gtk.Label merge_status;
    private Gtk.ToggleButton merge_preview;
    private bool merge_busy = false;

    public void show_comments () {
        modes.visible_child_name = "comments";
    }

    /** Brings the sidebar's Merge tab to the front. */
    public void show_merge () {
        modes.visible_child_name = "merge";
    }

    private Gtk.Widget build_merge_page () {
        merge_status = new Gtk.Label (_("Choose a list of recipients to begin.")) {
            wrap = true, xalign = 0, margin_bottom = 6
        };
        merge_status.add_css_class ("dim-label");
        var choose = new Gtk.Button.with_label (_("Choose Recipients…"));
        choose.clicked.connect (() => choose_recipients.begin ());

        merge_fields = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
        var fields_label = new Granite.HeaderLabel (_("Insert Field")) { margin_top = 12 };

        merge_preview = new Gtk.ToggleButton.with_label (_("Preview Results"));
        merge_preview.toggled.connect (() => {
            view.run.begin ("mailings.preview",
                merge_preview.active ? "{\"value\":true}" : "{\"value\":false}", false);
        });
        var previous = new Gtk.Button.from_icon_name ("go-previous-symbolic") { tooltip_text = _("Previous Record") };
        var next = new Gtk.Button.from_icon_name ("go-next-symbolic") { tooltip_text = _("Next Record") };
        previous.clicked.connect (() => view.run.begin ("mailings.previous", null, false));
        next.clicked.connect (() => view.run.begin ("mailings.next", null, false));
        var step = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) { halign = Gtk.Align.CENTER, margin_top = 6 };
        step.add_css_class ("linked");
        step.append (previous);
        step.append (next);

        var finish = new Gtk.Button.with_label (_("Finish and Merge…"));
        finish.add_css_class ("suggested-action");
        finish.margin_top = 12;
        finish.clicked.connect (() => finish_merge.begin ());

        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6) {
            margin_top = 12, margin_bottom = 12, margin_start = 12, margin_end = 12
        };
        box.append (merge_status);
        box.append (choose);
        box.append (fields_label);
        box.append (merge_fields);
        box.append (merge_preview);
        box.append (step);
        box.append (finish);
        return new Gtk.ScrolledWindow () { child = box, hscrollbar_policy = Gtk.PolicyType.NEVER };
    }

    private async void choose_recipients () {
        var window = get_root () as Gtk.Window;
        var filter = new Gtk.FileFilter () { name = _("Recipient lists") };
        foreach (var pattern in new string[] { "*.csv", "*.tsv", "*.txt", "*.xlsx", "*.xls", "*.ods" }) {
            filter.add_pattern (pattern);
        }
        var filters = new ListStore (typeof (Gtk.FileFilter));
        filters.append (filter);
        var chooser = new Gtk.FileDialog () { title = _("Choose Recipients"), filters = filters, default_filter = filter };
        try {
            var file = yield chooser.open (window, null);
            var b = new Json.Builder ();
            b.begin_object ().set_member_name ("path").add_string_value (file.get_path ()).end_object ();
            var result = yield view.run ("mailings.start", null, false);
            result = yield view.run ("mailings.recipients", Json.to_string (b.get_root (), false), false);
            if (!result.ok) {
                merge_status.label = result.error ?? _("Couldn’t read that list.");
                return;
            }
            var parser = new Json.Parser ();
            parser.load_from_data (result.result);
            var info = parser.get_root ().get_object ();
            Gtk.Widget? old;
            while ((old = merge_fields.get_first_child ()) != null) {
                merge_fields.remove (old);
            }
            if (info.has_member ("fields")) {
                foreach (var node in info.get_array_member ("fields").get_elements ()) {
                    var field = node.get_string ();
                    var button = new Gtk.Button.with_label (field) { halign = Gtk.Align.FILL };
                    button.add_css_class ("flat");
                    button.clicked.connect (() => {
                        var fb = new Json.Builder ();
                        fb.begin_object ().set_member_name ("field").add_string_value (field).end_object ();
                        view.run.begin ("mailings.insertField", Json.to_string (fb.get_root (), false));
                        view.grab_focus_canvas ();
                    });
                    merge_fields.append (button);
                }
            }
            var records = info.get_int_member_with_default ("records", 0);
            merge_status.label = ngettext ("%lld recipient loaded.", "%lld recipients loaded.", (ulong) records)
                .printf (records);
        } catch (Error e) {
            if (!(e is Gtk.DialogError.DISMISSED)) {
                merge_status.label = e.message;
            }
        }
    }

    private async void finish_merge () {
        if (merge_busy) {
            return;
        }
        var window = get_root () as Gtk.Window;
        // Beside the document, or in Documents, not in the home folder.
        var path = view.edit_state != null ? view.edit_state.path : null;
        var folder = path != null ? File.new_for_path (path).get_parent ()
            : File.new_for_path (Environment.get_user_special_dir (UserDirectory.DOCUMENTS)
                                 ?? Path.build_filename (Environment.get_home_dir (), "Documents"));
        var chooser = new Gtk.FileDialog () {
            title = _("Save Merged Document"), initial_name = "merged.docx", initial_folder = folder
        };
        try {
            var file = yield chooser.save (window, null);
            merge_busy = true;
            var b = new Json.Builder ();
            b.begin_object ()
                .set_member_name ("path").add_string_value (file.get_path ())
                .set_member_name ("records").add_string_value ("all")
                .end_object ();
            var result = yield view.run ("mailings.finish", Json.to_string (b.get_root (), false), false);
            merge_status.label = result.ok ? _("Merged document saved.") : (result.error ?? _("The merge failed."));
        } catch (Error e) {
            if (!(e is Gtk.DialogError.DISMISSED)) {
                merge_status.label = e.message;
            }
        }
        merge_busy = false;
    }
}
