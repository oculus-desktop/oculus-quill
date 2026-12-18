/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Format Object: rotation, flipping, text wrapping and alternative text for the selected picture,
// shape, text box or chart. Only what the user changed is sent, so opening the dialog and
// applying it never disturbs anything else.
using OculusCraft;

namespace Quill.ObjectDialogs {
    private const string[] WRAP_IDS = { "inline", "square", "tight", "through", "topAndBottom", "behindText", "inFrontOfText" };

    public void format_object (DocumentView view, Gtk.Widget parent) {
        if (view.edit_state == null || !view.edit_state.object_selected) {
            return;
        }
        bool rotation_touched = false;
        bool wrap_touched = false;
        bool alt_touched = false;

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

        var dialog = new Panel (_("Format Object"), form, 420, _("Apply"));
        dialog.applied.connect (() => {
            apply_format.begin (view, rotation_touched, degrees.value, flip_h.active, flip_v.active,
                         wrap_touched, WRAP_IDS[wrap.selected],
                         alt_touched, text.text, title.text, decorative.active);
        });
        dialog.show_over (parent);
    }

    public async void apply_format (DocumentView view, bool rotate, double degrees, bool flip_h, bool flip_v,
                              bool wrap_changed, string wrap, bool alt, string text, string title, bool decorative) {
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
}
