/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Sidebar listing the document's headings (and bookmarks); activating one moves the caret there.
public class Quill.NavigationPane : Gtk.Box {
    public DocumentView view { get; construct; }

    private Gtk.ListBox list;
    private Gtk.Stack stack;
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
        append (stack);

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
                add_row (h.get_string_member_with_default ("text", ""), level - 1, "document-edit-symbolic");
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
        box.append (new Gtk.Image.from_icon_name (icon));
        box.append (label);
        list.append (new Gtk.ListBoxRow () { child = box });
    }

    private void on_row_activated (Gtk.ListBoxRow row) {
        var i = row.get_index ();
        if (i < 0 || i >= blocks.length) {
            return;
        }
        if (blocks[i] >= 0) {
            view.run.begin ("quill.gotoBlock", "{\"block\":%lld}".printf (blocks[i]));
        } else {
            var b = new Json.Builder ();
            b.begin_object ().set_member_name ("bookmark").add_string_value (bookmarks[i]).end_object ();
            view.run.begin ("edit.goto", Json.to_string (b.get_root (), false));
        }
        view.grab_focus_canvas ();
    }
}
