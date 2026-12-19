/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Design: the document-wide look. Every choice starts at "Keep Current", so Apply only changes what
// was asked for.
using OculusCraft;

namespace Quill.DesignDialog {
    private const string[] STYLE_SETS = { "default", "basic", "lines", "shaded", "casual", "centered", "minimalist", "title" };
    private const string[] SPACINGS = { "default", "none", "compact", "tight", "open", "relaxed", "double" };

    private string hex_of (Gdk.RGBA c) {
        return "%02X%02X%02X".printf ((int) Math.round (c.red * 255), (int) Math.round (c.green * 255),
                                      (int) Math.round (c.blue * 255));
    }

    private string one (string key, string value) {
        var b = new Json.Builder ();
        b.begin_object ().set_member_name (key).add_string_value (value).end_object ();
        return Json.to_string (b.get_root (), false);
    }

    private Gtk.StringList with_keep (string[] labels) {
        var list = new Gtk.StringList (null);
        list.append (_("Keep Current"));
        foreach (var label in labels) {
            list.append (label);
        }
        return list;
    }

    public async void show (DocumentView view, Gtk.Widget parent) {
        var themes_result = yield view.run ("design.themes", null, false);
        string[] themes = {};
        if (themes_result.ok && themes_result.result != null) {
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (themes_result.result);
                foreach (var node in parser.get_root ().get_array ().get_elements ()) {
                    themes += node.get_string ();
                }
            } catch (Error e) {
                debug ("bad theme list: %s", e.message);
            }
        }

        var theme = new Gtk.DropDown (with_keep (themes), null);
        var colors = new Gtk.DropDown (with_keep (themes), null);
        var style_set = new Gtk.DropDown (with_keep ({ _("Default"), _("Basic"), _("Lines"), _("Shaded"),
                                                       _("Casual"), _("Centred"), _("Minimalist"), _("Title") }), null);
        var spacing = new Gtk.DropDown (with_keep ({ _("Default"), _("None"), _("Compact"), _("Tight"), _("Open"),
                                                     _("Relaxed"), _("Double") }), null);
        var page_color_on = new Gtk.CheckButton.with_label (_("Use colour"));
        var page_color = new Gtk.ColorDialogButton (new Gtk.ColorDialog ()) { rgba = { 1.0f, 0.95f, 0.77f, 1 } };
        page_color.sensitive = false;
        page_color_on.bind_property ("active", page_color, "sensitive");
        var color_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
        color_box.append (page_color_on);
        color_box.append (page_color);
        var watermark = new Gtk.Entry () { placeholder_text = _("None"), width_chars = 20 };
        var watermark_remove = new Gtk.CheckButton.with_label (_("Remove watermark"));
        var watermark_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
        watermark_box.append (watermark);
        watermark_box.append (watermark_remove);
        var borders = new Gtk.DropDown (with_keep ({ _("None"), _("Box") }), null);

        var form = new Form ();
        form.section (_("Look"));
        form.row (_("Theme:"), theme);
        form.row (_("Theme colours:"), colors);
        form.row (_("Style set:"), style_set);
        form.row (_("Paragraph spacing:"), spacing);
        form.section (_("Page Background"));
        form.row (_("Page colour:"), color_box);
        form.row (_("Watermark:"), watermark_box);
        form.row (_("Page borders:"), borders);
        form.section (_("New Documents"));
        var make_default = new Gtk.CheckButton.with_label (_("Use this look for new documents"));
        form.option (make_default);

        var dialog = new Panel (_("Design"), form, 0, _("Apply"));
        dialog.applied.connect (() => {
            apply_choices.begin (view,
                theme.selected > 0 ? themes[theme.selected - 1] : null,
                colors.selected > 0 ? themes[colors.selected - 1] : null,
                style_set.selected > 0 ? STYLE_SETS[style_set.selected - 1] : null,
                spacing.selected > 0 ? SPACINGS[spacing.selected - 1] : null,
                page_color_on.active ? hex_of (page_color.get_rgba ()) : null,
                watermark_remove.active ? "" : (watermark.text.strip () != "" ? watermark.text.strip () : null),
                (int) borders.selected, make_default.active);
        });
        dialog.show_over (parent);
        form.child_focus (Gtk.DirectionType.TAB_FORWARD);
    }

    private async void apply_choices (DocumentView view, string? theme, string? colors, string? style_set,
                                      string? spacing, string? page_color, string? watermark, int borders, bool make_default) {
        // Theme first, so the colours, fonts and style set chosen with it win over its defaults.
        if (theme != null) {
            yield view.run ("design.theme", one ("name", theme), false);
        }
        if (colors != null) {
            yield view.run ("design.themeColors", one ("name", colors), false);
        }
        if (style_set != null) {
            yield view.run ("design.styleSet", one ("name", style_set), false);
        }
        if (spacing != null) {
            yield view.run ("design.paragraphSpacing", one ("value", spacing), false);
        }
        if (page_color != null) {
            yield view.run ("design.pageColor", one ("color", page_color), false);
        }
        if (watermark != null) {
            if (watermark == "") {
                yield view.run ("design.watermark", "{\"remove\":true}", false);
            } else {
                yield view.run ("design.watermark", "{\"text\":%s,\"diagonal\":true}".printf (
                    Json.to_string (new Json.Node.alloc ().init_string (watermark), false)), false);
            }
        }
        if (borders == 1) {
            yield view.run ("design.pageBorders", "{\"kind\":\"none\"}", false);
        } else if (borders == 2) {
            yield view.run ("design.pageBorders",
                "{\"kind\":\"box\",\"width\":1.5,\"style\":\"single\",\"applyTo\":\"document\"}", false);
        }
        if (make_default) {
            yield view.run ("design.setDefault", "{\"scope\":\"new\"}", false);
        }
    }
}
