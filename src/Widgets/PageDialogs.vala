/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Page-level dialogs: Page Setup and Word Count.
namespace Quill.PageDialogs {
    private const string[] PAPER_NAMES = { "Letter", "Legal", "A4", "A5" };
    private const double[] PAPER_WIDTHS = { 612, 612, 595.3, 419.5 };

    private Json.Object? parse_object (string? json) {
        if (json == null) {
            return null;
        }
        try {
            var parser = new Json.Parser ();
            parser.load_from_data (json);
            return parser.get_root ().get_object ();
        } catch (Error e) {
            debug ("bad command result: %s", e.message);
            return null;
        }
    }

    private Adw.SpinRow inches_row (string title, double points) {
        var row = new Adw.SpinRow.with_range (0, 6, 0.05) {
            title = title,
            digits = 2,
            value = points / 72.0
        };
        return row;
    }

    /** Page Setup: paper, orientation, margins and columns of the document's section. */
    public async void page_setup (DocumentView view, Gtk.Widget parent) {
        var section = yield view.run ("layout.section", null, false);
        var s = parse_object (section.result);
        if (s == null) {
            return;
        }

        var paper_list = new Gtk.StringList (null);
        paper_list.append (_("Letter"));
        paper_list.append (_("Legal"));
        paper_list.append (_("A4"));
        paper_list.append (_("A5"));
        var orientation_list = new Gtk.StringList (null);
        orientation_list.append (_("Portrait"));
        orientation_list.append (_("Landscape"));

        var landscape = s.get_boolean_member_with_default ("landscape", false);
        var width = s.get_double_member_with_default ("pageW", 612);
        var short_side = landscape ? s.get_double_member_with_default ("pageH", 792) : width;
        uint paper_index = 0;
        for (uint i = 0; i < PAPER_WIDTHS.length; i++) {
            if ((short_side - PAPER_WIDTHS[i]).abs () < 2) {
                paper_index = i;
            }
        }

        var paper = new Adw.ComboRow () { title = _("Paper Size"), model = paper_list, selected = paper_index };
        var orientation = new Adw.ComboRow () {
            title = _("Orientation"),
            model = orientation_list,
            selected = landscape ? 1 : 0
        };
        var page_group = new Adw.PreferencesGroup () { title = _("Page") };
        page_group.add (paper);
        page_group.add (orientation);

        var top = inches_row (_("Top (in)"), s.get_double_member_with_default ("marginTop", 72));
        var bottom = inches_row (_("Bottom (in)"), s.get_double_member_with_default ("marginBottom", 72));
        var left = inches_row (_("Left (in)"), s.get_double_member_with_default ("marginLeft", 72));
        var right = inches_row (_("Right (in)"), s.get_double_member_with_default ("marginRight", 72));
        var margins = new Adw.PreferencesGroup () { title = _("Margins") };
        margins.add (top);
        margins.add (bottom);
        margins.add (left);
        margins.add (right);

        var cols = s.has_member ("columns") ? s.get_object_member ("columns") : null;
        var count = new Adw.SpinRow.with_range (1, 6, 1) {
            title = _("Columns"),
            value = cols != null ? cols.get_int_member_with_default ("count", 1) : 1
        };
        var gap = inches_row (_("Spacing (in)"), cols != null ? cols.get_double_member_with_default ("space", 36) : 36);
        var line = new Adw.SwitchRow () {
            title = _("Line Between Columns"),
            active = cols != null && cols.get_boolean_member_with_default ("separator", false)
        };
        var columns = new Adw.PreferencesGroup () { title = _("Columns") };
        columns.add (count);
        columns.add (gap);
        columns.add (line);

        var page = new Adw.PreferencesPage ();
        page.add (page_group);
        page.add (margins);
        page.add (columns);

        var dialog = new Adw.Dialog () { title = _("Page Setup"), content_width = 460, content_height = 620 };
        var apply = new Gtk.Button.with_label (_("Apply"));
        apply.add_css_class ("suggested-action");
        var cancel = new Gtk.Button.with_label (_("Cancel"));
        var bar = new Adw.HeaderBar () { show_end_title_buttons = false, show_start_title_buttons = false };
        bar.pack_start (cancel);
        bar.pack_end (apply);
        var toolbar = new Adw.ToolbarView () { content = page };
        toolbar.add_top_bar (bar);
        dialog.child = toolbar;
        dialog.default_widget = apply;
        cancel.clicked.connect (() => dialog.close ());
        apply.clicked.connect (() => {
            dialog.close ();
            apply_page_setup.begin (view, PAPER_NAMES[paper.selected], orientation.selected == 1,
                { top.value * 72, bottom.value * 72, left.value * 72, right.value * 72 },
                (int) count.value, gap.value * 72, line.active);
        });
        dialog.present (parent);
    }

    private async void apply_page_setup (DocumentView view, string paper, bool landscape, double[] m,
                                         int columns, double space, bool separator) {
        // The size is set upright and then rotated, so the orientation always wins.
        yield view.run ("layout.size", "{\"name\":\"%s\"}".printf (paper), false);
        yield view.run ("layout.orientation",
            "{\"value\":\"%s\"}".printf (landscape ? "landscape" : "portrait"), false);
        yield view.run ("layout.margins", "{\"top\":%s,\"bottom\":%s,\"left\":%s,\"right\":%s}".printf (
            num (m[0]), num (m[1]), num (m[2]), num (m[3])), false);
        yield view.run ("layout.columns", "{\"count\":%d,\"space\":%s,\"separator\":%s}".printf (
            columns, num (space), separator ? "true" : "false"), true);
    }

    private string num (double v) {
        return v.to_string ().replace (",", ".");
    }

    /** Word Count: words, characters, paragraphs, lines and pages. */
    public async void word_count (DocumentView view, Gtk.Widget parent) {
        var result = yield view.run ("review.wordCount", null, false);
        var c = parse_object (result.result);
        if (c == null) {
            return;
        }
        var group = new Adw.PreferencesGroup ();
        string[] keys = { "pages", "words", "characters", "charactersWithSpaces", "paragraphs", "lines" };
        string[] labels = { _("Pages"), _("Words"), _("Characters (no spaces)"),
                            _("Characters (with spaces)"), _("Paragraphs"), _("Lines") };
        for (int i = 0; i < keys.length; i++) {
            var value = new Gtk.Label ("%lld".printf (c.get_int_member_with_default (keys[i], 0)));
            value.add_css_class ("numeric");
            var row = new Adw.ActionRow () { title = labels[i] };
            row.add_suffix (value);
            group.add (row);
        }
        var dialog = new Adw.Dialog () { title = _("Word Count"), content_width = 360 };
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0) {
            margin_top = 12, margin_bottom = 18, margin_start = 18, margin_end = 18
        };
        box.append (group);
        var toolbar = new Adw.ToolbarView () { content = box };
        toolbar.add_top_bar (new Adw.HeaderBar ());
        dialog.child = toolbar;
        dialog.present (parent);
    }
}
