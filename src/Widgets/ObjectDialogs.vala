/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Format Object: rotation, flipping, text wrapping and alternative text for the selected picture,
// shape, text box or chart. Only what the user changed is sent, so opening the dialog and
// applying it never disturbs anything else.
using OculusCraft;

namespace Quill.ObjectDialogs {
    private const string[] TABLE_ALIGNS = { "left", "center", "right" };
    private const string[] WRAP_IDS = { "inline", "square", "tight", "through", "topAndBottom", "behindText", "inFrontOfText" };

    public void format_object (DocumentView view, Gtk.Widget parent) {
        if (view.edit_state == null || !view.edit_state.object_selected) {
            return;
        }
        bool rotation_touched = false;
        bool wrap_touched = false;
        bool alt_touched = false;
        bool size_touched = false;

        // The drawn size: what the object measures on the page now, whatever way it was sized.
        var drawn = view.edit_state.object_rect;
        var width = new Gtk.SpinButton.with_range (0.01, 55, 0.05) { digits = 2, value = drawn.w / 72.0 };
        var height = new Gtk.SpinButton.with_range (0.01, 55, 0.05) { digits = 2, value = drawn.h / 72.0 };
        width.update_property (Gtk.AccessibleProperty.LABEL, _("Width in inches"), -1);
        height.update_property (Gtk.AccessibleProperty.LABEL, _("Height in inches"), -1);
        // A picture keeps its proportions unless told not to, as in Word.
        var lock_ratio = new Gtk.Switch () {
            active = view.edit_state.object_is_picture, valign = Gtk.Align.CENTER, halign = Gtk.Align.START
        };
        var ratio = drawn.w > 0 && drawn.h > 0 ? drawn.w / drawn.h : 1;
        var following = false;
        width.value_changed.connect (() => {
            size_touched = true;
            if (lock_ratio.active && !following) {
                following = true;
                height.value = width.value / ratio;
                following = false;
            }
        });
        height.value_changed.connect (() => {
            size_touched = true;
            if (lock_ratio.active && !following) {
                following = true;
                width.value = height.value * ratio;
                following = false;
            }
        });

        var degrees = new Gtk.SpinButton.with_range (0, 359, 1) { value = 0 };
        degrees.update_property (Gtk.AccessibleProperty.LABEL, _("Rotation in degrees"), -1);
        var flip_h = new Gtk.Switch () { valign = Gtk.Align.CENTER, halign = Gtk.Align.START };
        var flip_v = new Gtk.Switch () { valign = Gtk.Align.CENTER, halign = Gtk.Align.START };
        degrees.value_changed.connect (() => rotation_touched = true);
        flip_h.notify["active"].connect (() => rotation_touched = true);
        flip_v.notify["active"].connect (() => rotation_touched = true);

        var wrap = new Gtk.DropDown.from_strings ({
            _("In Line with Text"), _("Square"), _("Tight"), _("Through"),
            _("Top and Bottom"), _("Behind Text"), _("In Front of Text")
        });
        wrap.notify["selected"].connect (() => wrap_touched = true);

        var title = new Gtk.Entry () { placeholder_text = _("Title (optional)"), hexpand = true };
        title.update_property (Gtk.AccessibleProperty.LABEL, _("Alternative text title"), -1);
        var text = new Gtk.Entry () {
            placeholder_text = _("Describe this for people who can’t see it"),
            hexpand = true
        };
        text.update_property (Gtk.AccessibleProperty.LABEL, _("Alternative text"), -1);
        var decorative = new Gtk.Switch () { valign = Gtk.Align.CENTER, halign = Gtk.Align.START };
        text.changed.connect (() => alt_touched = true);
        title.changed.connect (() => alt_touched = true);
        decorative.notify["active"].connect (() => {
            alt_touched = true;
            text.sensitive = !decorative.active;
            title.sensitive = !decorative.active;
        });

        var form = new Form ();
        form.section (_("Size"));
        form.row (_("Width (in):"), width);
        form.row (_("Height (in):"), height);
        form.row (_("Lock aspect ratio:"), lock_ratio);
        form.section (_("Rotation"));
        form.row (_("Angle (°):"), degrees);
        form.row (_("Flip horizontally:"), flip_h);
        form.row (_("Flip vertically:"), flip_v);
        form.section (_("Layout"));
        form.row (_("Wrap text:"), wrap);
        form.section (_("Alternative Text"));
        form.row (_("Title:"), title);
        form.row (_("Description:"), text);
        form.row (_("Decorative:"), decorative);

        InsertDialogs.enter_confirms (form);
        var dialog = new Panel (_("Format Object"), form, 420, _("Apply"));
        dialog.applied.connect (() => {
            apply_format.begin (view, size_touched, width.value * 72, height.value * 72,
                         rotation_touched, degrees.value, flip_h.active, flip_v.active,
                         wrap_touched, WRAP_IDS[wrap.selected],
                         alt_touched, text.text, title.text, decorative.active);
        });
        dialog.show_over (parent);
        form.child_focus (Gtk.DirectionType.TAB_FORWARD);
    }

    public async void apply_format (DocumentView view, bool resize, double width, double height, bool rotate, double degrees, bool flip_h, bool flip_v,
                              bool wrap_changed, string wrap, bool alt, string text, string title, bool decorative) {
        if (resize) {
            var size = "{\"width\":%s,\"height\":%s,\"lockAspect\":false}".printf (
                width.to_string ().replace (",", "."), height.to_string ().replace (",", "."));
            // Pictures, charts and SmartArt size with picture.size; shapes, text boxes and canvases with shape.size.
            var done = yield view.run ("picture.size", size, false);
            if (!done.ok) {
                yield view.run ("shape.size", size, false);
            }
        }
        if (rotate) {
            yield view.run ("arrange.rotation", "{\"degrees\":%d,\"flipH\":%s,\"flipV\":%s}".printf (
                (int) degrees, flip_h ? "true" : "false", flip_v ? "true" : "false"), false);
        }
        if (wrap_changed) {
            yield view.run ("arrange.wrap", "{\"wrap\":\"%s\"}".printf (wrap), false);
        }
        if (alt) {
            var b = new Json.Builder ();
            b.begin_object ();
            b.set_member_name ("text").add_string_value (text);
            b.set_member_name ("title").add_string_value (title);
            b.set_member_name ("decorative").add_boolean_value (decorative);
            b.end_object ();
            yield view.run ("object.altText", Json.to_string (b.get_root (), false), false);
        }
    }

    /** Table Properties: alignment and whether text wraps around the table. */
    public async void table_properties (DocumentView view, Gtk.Widget parent) {
        var current = yield view.run ("table.properties", "{}", false);
        if (!current.ok || current.result == null) {
            return;
        }
        Json.Object? props = null;
        try {
            var parser = new Json.Parser ();
            parser.load_from_data (current.result);
            props = parser.get_root ().get_object ();
        } catch (Error e) {
            debug ("bad table properties: %s", e.message);
            return;
        }
        var align = new Gtk.DropDown.from_strings ({ _("Left"), _("Centre"), _("Right") });
        var current_align = props.get_string_member_with_default ("align", "left");
        for (uint i = 0; i < TABLE_ALIGNS.length; i++) {
            if (TABLE_ALIGNS[i] == current_align) {
                align.selected = i;
            }
        }
        var wrap = new Gtk.DropDown.from_strings ({ _("None"), _("Around") }) {
            selected = props.get_string_member_with_default ("wrapping", "none") == "around" ? 1 : 0
        };
        var header = new Gtk.CheckButton.with_label (_("Repeat as header row at the top of each page")) {
            active = props.has_member ("row") && props.get_member ("row").get_node_type () == Json.NodeType.OBJECT
                     && props.get_object_member ("row").get_boolean_member_with_default ("headerRow", false)
        };

        var column_width = new Gtk.SpinButton.with_range (0.1, 22, 0.1) { digits = 2, value = 1.5 };
        var width_touched = false;
        column_width.value_changed.connect (() => width_touched = true);

        var form = new Form ();
        form.section (_("Table"));
        form.row (_("Alignment:"), align);
        form.row (_("Text wrapping:"), wrap);
        form.section (_("Row"));
        form.option (header);
        form.section (_("Column"));
        form.row (_("Width (in):"), column_width);
        var alt_title = new Gtk.Entry () { placeholder_text = _("Unchanged if empty"), hexpand = true };
        var alt_text = new Gtk.Entry () { placeholder_text = _("Unchanged if empty"), hexpand = true };
        form.section (_("Alternative Text"));
        form.row (_("Title:"), alt_title);
        form.row (_("Description:"), alt_text);

        InsertDialogs.enter_confirms (form);
        var dialog = new Panel (_("Table Properties"), form, 0, _("Apply"));
        dialog.applied.connect (() => {
            var b = new Json.Builder ();
            b.begin_object ();
            b.set_member_name ("align").add_string_value (TABLE_ALIGNS[align.selected]);
            b.set_member_name ("wrapping").add_string_value (wrap.selected == 1 ? "around" : "none");
            b.set_member_name ("headerRow").add_boolean_value (header.active);
            b.end_object ();
            view.run.begin ("table.properties", Json.to_string (b.get_root (), false), false);
            if (alt_title.text.strip () != "" || alt_text.text.strip () != "") {
                var alt = new Json.Builder ();
                alt.begin_object ();
                if (alt_title.text.strip () != "") {
                    alt.set_member_name ("title").add_string_value (alt_title.text.strip ());
                }
                if (alt_text.text.strip () != "") {
                    alt.set_member_name ("text").add_string_value (alt_text.text.strip ());
                }
                alt.end_object ();
                view.run.begin ("table.altText", Json.to_string (alt.get_root (), false), false);
            }
            if (width_touched) {
                view.run.begin ("table.columnWidth", "{\"width\":%d}".printf ((int) Math.round (column_width.value * 72)), false);
            }
        });
        dialog.show_over (parent);
        form.child_focus (Gtk.DirectionType.TAB_FORWARD);
    }
}
