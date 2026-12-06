/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Design: the document-wide look. Every choice starts at "Keep Current", so Apply only changes what
// was asked for.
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

        var theme = new Adw.ComboRow () { title = _("Theme"), model = with_keep (themes) };
        var colors = new Adw.ComboRow () { title = _("Theme Colours"), model = with_keep (themes) };
        var style_set = new Adw.ComboRow () {
            title = _("Style Set"),
            model = with_keep ({ _("Default"), _("Basic"), _("Lines"), _("Shaded"), _("Casual"), _("Centred"),
                                 _("Minimalist"), _("Title") })
        };
        var spacing = new Adw.ComboRow () {
            title = _("Paragraph Spacing"),
            model = with_keep ({ _("Default"), _("None"), _("Compact"), _("Tight"), _("Open"), _("Relaxed"), _("Double") })
        };
        var look = new Adw.PreferencesGroup () { title = _("Look") };
        look.add (theme);
        look.add (colors);
        look.add (style_set);
        look.add (spacing);

        var page_color_on = new Adw.SwitchRow () { title = _("Page Colour") };
        var page_color = new Gtk.ColorDialogButton (new Gtk.ColorDialog ()) {
            rgba = { 1.0f, 0.95f, 0.77f, 1 },
            valign = Gtk.Align.CENTER
        };
        page_color.update_property (Gtk.AccessibleProperty.LABEL, _("Page Colour"), -1);
        page_color_on.add_suffix (page_color);
        var watermark = new Adw.EntryRow () { title = _("Watermark Text") };
        var watermark_remove = new Adw.SwitchRow () { title = _("Remove Watermark") };
        var borders = new Adw.ComboRow () {
            title = _("Page Borders"),
            model = with_keep ({ _("None"), _("Box") })
        };
        var background = new Adw.PreferencesGroup () { title = _("Page Background") };
        background.add (page_color_on);
        background.add (watermark);
        background.add (watermark_remove);
        background.add (borders);

        var page = new Adw.PreferencesPage ();
        page.add (look);
        page.add (background);

        var dialog = new Adw.Dialog () { title = _("Design"), content_width = 460, content_height = 640 };
        var apply = new Gtk.Button.with_label (_("Apply"));
        apply.add_css_class ("suggested-action");
        var cancel = new Gtk.Button.with_label (_("Cancel"));
        var bar = new Adw.HeaderBar () { show_end_title_buttons = false, show_start_title_buttons = false };
        bar.pack_start (cancel);
        bar.pack_end (apply);
        var toolbar = new Adw.ToolbarView () { content = page };
        toolbar.add_top_bar (bar);
        dialog.child = toolbar;
        cancel.clicked.connect (() => dialog.close ());
        apply.clicked.connect (() => {
            dialog.close ();
            apply_choices.begin (view,
                theme.selected > 0 ? themes[theme.selected - 1] : null,
                colors.selected > 0 ? themes[colors.selected - 1] : null,
                style_set.selected > 0 ? STYLE_SETS[style_set.selected - 1] : null,
                spacing.selected > 0 ? SPACINGS[spacing.selected - 1] : null,
                page_color_on.active ? hex_of (page_color.get_rgba ()) : null,
                watermark_remove.active ? "" : (watermark.text.strip () != "" ? watermark.text.strip () : null),
                (int) borders.selected);
        });
        dialog.present (parent);
    }

    private async void apply_choices (DocumentView view, string? theme, string? colors, string? style_set,
                                      string? spacing, string? page_color, string? watermark, int borders) {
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
    }
}
