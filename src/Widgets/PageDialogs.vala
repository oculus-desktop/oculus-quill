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
        InsertDialogs.enter_confirms (form);
        dialog.show_over (parent);
        form.child_focus (Gtk.DirectionType.TAB_FORWARD);
    }

    /** Font: family, size, styles and colour of the selection. Only what is changed is applied. */
    public void font (DocumentView view, Gtk.Widget parent) {
        var state = view.edit_state;
        if (state == null) {
            return;
        }
        var families = new Gtk.StringList (view.font_families);
        var family = new Gtk.DropDown (families, new Gtk.PropertyExpression (typeof (Gtk.StringObject), null, "string")) {
            enable_search = true, selected = Gtk.INVALID_LIST_POSITION
        };
        for (uint i = 0; i < families.get_n_items (); i++) {
            if (families.get_string (i) == state.font) {
                family.selected = i;
            }
        }
        var was_family = family.selected;
        var size = new Gtk.SpinButton.with_range (1, 1638, 0.5) { digits = 1, value = state.size > 0 ? state.size : 12 };
        var was_size = size.value;
        string[] commands = { "format.bold", "format.italic", "format.underline", "format.strikethrough",
                              "format.superscript", "format.subscript" };
        string[] names = { _("Bold"), _("Italic"), _("Underline"), _("Strikethrough"), _("Superscript"), _("Subscript") };
        bool[] was = { state.bold, state.italic, state.underline, state.strike, state.superscript, state.subscript };
        Gtk.CheckButton[] checks = {};
        var form = new Form ();
        form.row (_("Font:"), family);
        form.row (_("Size:"), size);
        for (int i = 0; i < names.length; i++) {
            var check = new Gtk.CheckButton.with_label (names[i]) { active = was[i] };
            form.option (check);
            checks += check;
        }
        var dialog = new Panel (_("Font"), form, 360, _("Apply"));
        dialog.applied.connect (() => {
            var item = family.selected_item as Gtk.StringObject;
            if (item != null && family.selected != was_family) {
                var b = new Json.Builder ();
                b.begin_object ().set_member_name ("name").add_string_value (item.string).end_object ();
                view.run.begin ("format.font", Json.to_string (b.get_root (), false));
            }
            if (size.value != was_size) {
                view.run.begin ("format.size", "{\"size\":%s}".printf (num (size.value)));
            }
            for (int i = 0; i < checks.length; i++) {
                if (checks[i].active != was[i]) {
                    view.run.begin (commands[i], "{\"value\":%s}".printf (checks[i].active ? "true" : "false"));
                }
            }
        });
        InsertDialogs.enter_confirms (form);
        dialog.show_over (parent);
        size.grab_focus ();
    }

    /** Paragraph: alignment, indents and spacing. Only what is changed is applied. */
    public void paragraph (DocumentView view, Gtk.Widget parent) {
        var state = view.edit_state;
        if (state == null) {
            return;
        }
        var align = new Gtk.DropDown.from_strings ({ _("Left"), _("Centre"), _("Right"), _("Justify") });
        string[] aligns = { "left", "center", "right", "justify" };
        for (uint i = 0; i < aligns.length; i++) {
            if (aligns[i] == state.paragraph_align) {
                align.selected = i;
            }
        }
        var was_align = align.selected;
        var left = new Gtk.SpinButton.with_range (-22, 22, 0.1) { digits = 2, value = state.indent_left / 72.0 };
        var right = new Gtk.SpinButton.with_range (-22, 22, 0.1) { digits = 2, value = state.indent_right / 72.0 };
        var first = new Gtk.SpinButton.with_range (-22, 22, 0.1) { digits = 2, value = state.indent_first / 72.0 };
        var before = new Gtk.SpinButton.with_range (0, 1584, 1) { value = state.space_before };
        var after = new Gtk.SpinButton.with_range (0, 1584, 1) { value = state.space_after };
        var lines = new Gtk.SpinButton.with_range (0.25, 10, 0.05) {
            digits = 2, value = state.line_spacing_multiple > 0 ? state.line_spacing_multiple : 1
        };
        double[] was = { left.value, right.value, first.value, before.value, after.value, lines.value };

        var form = new Form ();
        form.row (_("Alignment:"), align);
        form.section (_("Indentation"));
        form.row (_("Left (in):"), left);
        form.row (_("Right (in):"), right);
        form.row (_("First line (in):"), first);
        form.section (_("Spacing"));
        form.row (_("Before (pt):"), before);
        form.row (_("After (pt):"), after);
        form.row (_("Line spacing:"), lines);
        var dialog = new Panel (_("Paragraph"), form, 0, _("Apply"));
        dialog.applied.connect (() => {
            if (align.selected != was_align) {
                string[] commands = { "para.alignLeft", "para.alignCenter", "para.alignRight", "para.justify" };
                view.run.begin (commands[align.selected]);
            }
            if (left.value != was[0] || right.value != was[1] || first.value != was[2]) {
                view.run.begin ("para.indents", "{\"left\":%s,\"right\":%s,\"firstLine\":%s}".printf (
                    num (left.value * 72), num (right.value * 72), num (first.value * 72)));
            }
            if (before.value != was[3] || after.value != was[4]) {
                view.run.begin ("para.spacing", "{\"before\":%s,\"after\":%s}".printf (
                    num (before.value), num (after.value)));
            }
            if (lines.value != was[5]) {
                view.run.begin ("para.lineSpacing", "{\"value\":%s}".printf (num (lines.value)));
            }
        });
        InsertDialogs.enter_confirms (form);
        dialog.show_over (parent);
        left.grab_focus ();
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
