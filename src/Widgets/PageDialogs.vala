/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Page-level dialogs: Page Setup and Word Count.
using OculusCraft;

namespace Quill.PageDialogs {
    private const string[] PAPER_NAMES = { "Letter", "Legal", "A4", "A5" };
    private const double[] PAPER_WIDTHS = { 612, 612, 595.3, 419.5 };
    private const double[] PAPER_HEIGHTS = { 792, 1008, 841.9, 595.3 };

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

    private Gtk.SpinButton inches_row (double points) {
        return new Gtk.SpinButton.with_range (0, 6, 0.05) { digits = 2, value = points / 72.0 };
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
        var w = s.get_double_member_with_default ("pageW", 612);
        var h = s.get_double_member_with_default ("pageH", 792);
        var short_side = double.min (w, h);
        var long_side = double.max (w, h);
        uint paper_index = 0;
        for (uint i = 0; i < PAPER_WIDTHS.length; i++) {
            if ((short_side - PAPER_WIDTHS[i]).abs () < 2 && (long_side - PAPER_HEIGHTS[i]).abs () < 2) {
                paper_index = i;
            }
        }

        var paper = new Gtk.DropDown (paper_list, null) { selected = paper_index };
        var orientation = new Gtk.DropDown (orientation_list, null) { selected = landscape ? 1 : 0 };
        var top = inches_row (s.get_double_member_with_default ("marginTop", 72));
        var bottom = inches_row (s.get_double_member_with_default ("marginBottom", 72));
        var left = inches_row (s.get_double_member_with_default ("marginLeft", 72));
        var right = inches_row (s.get_double_member_with_default ("marginRight", 72));
        var cols = s.has_member ("columns") ? s.get_object_member ("columns") : null;
        var count = new Gtk.SpinButton.with_range (1, 6, 1) {
            value = cols != null ? cols.get_int_member_with_default ("count", 1) : 1
        };
        var gap = inches_row (cols != null ? cols.get_double_member_with_default ("space", 36) : 36);
        var line = new Gtk.Switch () {
            active = cols != null && cols.get_boolean_member_with_default ("separator", false)
        };

        var form = new Form ();
        form.section (_("Page"));
        form.row (_("Paper size:"), paper);
        form.row (_("Orientation:"), orientation);
        form.section (_("Margins"));
        form.row (_("Top (in):"), top);
        form.row (_("Bottom (in):"), bottom);
        form.row (_("Left (in):"), left);
        form.row (_("Right (in):"), right);
        form.section (_("Columns"));
        form.row (_("Columns:"), count);
        form.row (_("Spacing (in):"), gap);
        form.row (_("Line between columns:"), line);
        form.section (_("New Documents"));
        var make_default = new Gtk.CheckButton.with_label (_("Use these settings for new documents"));
        form.option (make_default);

        var dialog = new Panel (_("Page Setup"), form, 0, _("Apply"));
        dialog.applied.connect (() => {
            apply_page_setup.begin (view, PAPER_NAMES[paper.selected], orientation.selected == 1,
                top.value * 72, bottom.value * 72, left.value * 72, right.value * 72,
                (int) count.value, gap.value * 72, line.active, make_default.active);
        });
        dialog.show_over (parent);
        form.child_focus (Gtk.DirectionType.TAB_FORWARD);
    }

    // Scalars, not an array: an async method does not keep a caller's array alive past its first yield.
    private async void apply_page_setup (DocumentView view, string paper, bool landscape,
                                         double top, double bottom, double left, double right,
                                         int columns, double space, bool separator, bool make_default) {
        // The size is set upright and then rotated, so the orientation always wins.
        yield view.run ("layout.size", "{\"name\":\"%s\"}".printf (paper), false);
        yield view.run ("layout.orientation",
            "{\"value\":\"%s\"}".printf (landscape ? "landscape" : "portrait"), false);
        yield view.run ("layout.margins", "{\"top\":%s,\"bottom\":%s,\"left\":%s,\"right\":%s}".printf (
            num (top), num (bottom), num (left), num (right)), false);
        yield view.run ("layout.columns", "{\"count\":%d,\"space\":%s,\"separator\":%s}".printf (
            columns, num (space), separator ? "true" : "false"), true);
        if (make_default) {
            // The settings above are in the document now; this saves them in the Normal template.
            yield view.run ("layout.setDefault", "{\"scope\":\"new\"}", false);
        }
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
        string[] keys = { "pages", "words", "characters", "charactersWithSpaces", "paragraphs", "lines" };
        string[] labels = { _("Pages:"), _("Words:"), _("Characters (no spaces):"),
                            _("Characters (with spaces):"), _("Paragraphs:"), _("Lines:") };
        var form = new Form ();
        for (int i = 0; i < keys.length; i++) {
            var value = new Gtk.Label ("%lld".printf (c.get_int_member_with_default (keys[i], 0))) {
                selectable = true
            };
            value.add_css_class ("numeric");
            form.row (labels[i], value);
        }
        new Panel (_("Word Count"), form).show_over (parent);
    }
}
