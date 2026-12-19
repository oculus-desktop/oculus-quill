/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Manage Styles: every style in the document, with its look, and the means to create, change, show
// in the gallery or delete them. Built-in styles can be changed but not deleted.
using OculusCraft;

namespace Quill.StylesDialog {
    private const string[] ALIGNS = { "left", "center", "right", "justify" };

    private string num (double v) {
        return "%.2f".printf (v).replace (",", ".");
    }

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

    private Json.Array? array_of (string? json) {
        if (json == null) {
            return null;
        }
        try {
            var parser = new Json.Parser ();
            parser.load_from_data (json);
            return parser.get_root ().get_array ();
        } catch (Error e) {
            return null;
        }
    }

    private string summary (Json.Object? format) {
        if (format == null) {
            return "";
        }
        string[] bits = {};
        var font = format.get_string_member_with_default ("font", "");
        if (font != "") {
            bits += font;
        }
        if (format.has_member ("size")) {
            bits += "%g pt".printf (format.get_double_member_with_default ("size", 0));
        }
        if (format.get_boolean_member_with_default ("bold", false)) {
            bits += _("Bold");
        }
        if (format.get_boolean_member_with_default ("italic", false)) {
            bits += _("Italic");
        }
        return string.joinv (", ", bits);
    }

    /** Manage Styles: lists the styles and opens the editor for the one chosen. */
    public async void manage (DocumentView view, Gtk.Widget parent) {
        var result = yield view.run ("styles.manage", "{\"sort\":\"alphabetical\"}", false);
        var styles = array_of (result.result);
        if (styles == null) {
            return;
        }
        var list = new Gtk.ListBox () { selection_mode = Gtk.SelectionMode.NONE };
        list.add_css_class ("rich-list");
        list.update_property (Gtk.AccessibleProperty.LABEL, _("Styles"), -1);
        Panel? panel = null;
        foreach (var node in styles.get_elements ()) {
            var style = node.get_object ();
            var kind = style.get_string_member_with_default ("type", "paragraph");
            if (kind != "paragraph" && kind != "linked") {
                continue;
            }
            var id = style.get_string_member_with_default ("id", "");
            var name = style.get_string_member_with_default ("name", id);
            var built_in = style.get_boolean_member_with_default ("builtIn", false);
            var look = summary (style.has_member ("format") ? style.get_object_member ("format") : null);

            var title = new Gtk.Label (name) { halign = Gtk.Align.START, xalign = 0, ellipsize = Pango.EllipsizeMode.END };
            var sub = new Gtk.Label (look != "" ? look : (built_in ? _("Built-in style") : _("Custom style"))) {
                halign = Gtk.Align.START, xalign = 0, ellipsize = Pango.EllipsizeMode.END
            };
            sub.add_css_class ("dim-label");
            var text = new Gtk.Box (Gtk.Orientation.VERTICAL, 2) { hexpand = true };
            text.append (title);
            text.append (sub);

            var gallery = new Gtk.CheckButton () {
                active = style.get_boolean_member_with_default ("inGallery", false),
                tooltip_text = _("Show in the Styles list"),
                valign = Gtk.Align.CENTER
            };
            gallery.update_property (Gtk.AccessibleProperty.LABEL, _("Show %s in the Styles list").printf (name), -1);
            gallery.toggled.connect (() => {
                view.run.begin ("styles.setVisibility", "{\"style\":\"%s\",\"gallery\":%s}".printf (
                    id, gallery.active ? "true" : "false"), false, (obj, res) => {
                    view.run.end (res);
                    view.refresh_styles ();
                });
            });
            var modify = new Gtk.Button.from_icon_name ("document-edit-symbolic") {
                tooltip_text = _("Modify Style"), valign = Gtk.Align.CENTER
            };
            modify.add_css_class ("flat");
            modify.update_property (Gtk.AccessibleProperty.LABEL, _("Modify %s").printf (name), -1);
            modify.clicked.connect (() => {
                var p = panel;
                if (p != null) {
                    p.destroy ();
                }
                edit.begin (view, parent, style);
            });
            var remove = new Gtk.Button.from_icon_name ("edit-delete-symbolic") {
                tooltip_text = _("Delete Style"), valign = Gtk.Align.CENTER, sensitive = !built_in
            };
            remove.add_css_class ("flat");
            remove.update_property (Gtk.AccessibleProperty.LABEL, _("Delete %s").printf (name), -1);
            remove.clicked.connect (() => {
                var p = panel;
                if (p != null) {
                    p.destroy ();
                }
                delete_style.begin (view, parent, id);
            });

            var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            row.append (text);
            row.append (gallery);
            row.append (modify);
            row.append (remove);
            list.append (row);
        }
        var scroll = new Gtk.ScrolledWindow () {
            child = list,
            hscrollbar_policy = Gtk.PolicyType.NEVER,
            min_content_height = 320,
            width_request = 480
        };
        var add = new Gtk.Button.with_label (_("New Style…")) { halign = Gtk.Align.START, margin_top = 12 };
        add.clicked.connect (() => {
            var p = panel;
            if (p != null) {
                p.destroy ();
            }
            edit.begin (view, parent, null);
        });
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 0);
        var hint = new Gtk.Label (_("Ticked styles appear in the style list on the toolbar.")) {
            halign = Gtk.Align.START, xalign = 0, wrap = true, margin_bottom = 6
        };
        hint.add_css_class ("dim-label");
        box.append (hint);
        box.append (scroll);
        box.append (add);
        panel = new Panel (_("Manage Styles"), box, 520);
        panel.show_over (parent);
    }

    private async void delete_style (DocumentView view, Gtk.Widget parent, string id) {
        yield view.run ("styles.delete", "{\"style\":\"%s\"}".printf (id), true);
        view.refresh_styles ();
        manage.begin (view, parent);
    }

    /** New Style or Modify Style: the look of a paragraph style, from the document's own values. */
    private async void edit (DocumentView view, Gtk.Widget parent, Json.Object? style) {
        var existing = style != null;
        var format = existing && style.has_member ("format") ? style.get_object_member ("format") : null;
        var id = existing ? style.get_string_member_with_default ("id", "") : "";

        var name = new Gtk.Entry () { text = existing ? style.get_string_member_with_default ("name", "") : "", width_chars = 24 };
        name.sensitive = !existing || !style.get_boolean_member_with_default ("builtIn", false);
        var font = new Gtk.Entry () {
            text = format != null ? format.get_string_member_with_default ("font", "") : "",
            placeholder_text = _("Keep current"), width_chars = 24
        };
        var size = new Gtk.SpinButton.with_range (6, 96, 0.5) {
            value = format != null ? format.get_double_member_with_default ("size", 11) : 11
        };
        var bold = new Gtk.CheckButton.with_label (_("Bold")) {
            active = format != null && format.get_boolean_member_with_default ("bold", false)
        };
        var italic = new Gtk.CheckButton.with_label (_("Italic")) {
            active = format != null && format.get_boolean_member_with_default ("italic", false)
        };
        var underline = new Gtk.CheckButton.with_label (_("Underline")) {
            active = format != null && format.get_boolean_member_with_default ("underline", false)
        };
        var looks = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
        looks.append (bold);
        looks.append (italic);
        looks.append (underline);
        var color_on = new Gtk.CheckButton.with_label (_("Use colour"));
        var color = new Gtk.ColorDialogButton (new Gtk.ColorDialog ()) { rgba = { 0, 0, 0, 1 }, sensitive = false };
        var existing_color = format != null ? format.get_string_member_with_default ("color", "") : "";
        var parsed = Gdk.RGBA ();
        if (existing_color.length == 6 && parsed.parse ("#" + existing_color)) {
            color.rgba = parsed;
            color_on.active = true;
            color.sensitive = true;
        }
        color_on.bind_property ("active", color, "sensitive");
        var color_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12);
        color_box.append (color_on);
        color_box.append (color);
        var align = new Gtk.DropDown (new Gtk.StringList ({ _("Left"), _("Centre"), _("Right"), _("Justified") }), null);
        var current_align = format != null ? format.get_string_member_with_default ("align", "left") : "left";
        for (uint i = 0; i < ALIGNS.length; i++) {
            if (ALIGNS[i] == current_align) {
                align.selected = i;
            }
        }
        var before = new Gtk.SpinButton.with_range (0, 144, 1) {
            value = format != null ? format.get_double_member_with_default ("spaceBefore", 0) : 0
        };
        var after = new Gtk.SpinButton.with_range (0, 144, 1) {
            value = format != null ? format.get_double_member_with_default ("spaceAfter", 8) : 8
        };

        var form = new Form ();
        form.section (existing ? _("Modify Style") : _("New Style"));
        form.row (_("Name:"), name);
        form.section (_("Text"));
        form.row (_("Font:"), font);
        form.row (_("Size (pt):"), size);
        form.row (_("Emphasis:"), looks);
        form.row (_("Colour:"), color_box);
        form.section (_("Paragraph"));
        form.row (_("Alignment:"), align);
        form.row (_("Space before (pt):"), before);
        form.row (_("Space after (pt):"), after);
        var make_default = new Gtk.CheckButton.with_label (_("New documents based on this template"));
        if (existing) {
            form.section (_("New Documents"));
            form.option (make_default);
        }

        var panel = new Panel (existing ? _("Modify Style") : _("New Style"), form, 0, existing ? _("Save") : _("Create"));
        panel.applied.connect (() => {
            apply_style.begin (view, parent, existing, id, name.text.strip (), font.text.strip (), size.value,
                bold.active, italic.active, underline.active,
                color_on.active ? hex_of (color.get_rgba ()) : null, ALIGNS[align.selected], before.value, after.value,
                make_default.active);
        });
        panel.show_over (parent);
        form.child_focus (Gtk.DirectionType.TAB_FORWARD);
    }

    private string hex_of (Gdk.RGBA c) {
        return "%02X%02X%02X".printf ((int) Math.round (c.red * 255), (int) Math.round (c.green * 255),
                                      (int) Math.round (c.blue * 255));
    }

    private async void apply_style (DocumentView view, Gtk.Widget parent, bool existing, string id, string name,
                                    string font, double size, bool bold, bool italic, bool underline,
                                    string? color, string align, double before, double after,
                                    bool make_default) {
        if (name == "") {
            manage.begin (view, parent);
            return;
        }
        var target = id;
        if (!existing) {
            var b = new Json.Builder ();
            b.begin_object ().set_member_name ("name").add_string_value (name).end_object ();
            var made = yield view.run ("styles.create", Json.to_string (b.get_root (), false), false);
            var o = object_of (made.result);
            if (!made.ok || o == null) {
                manage.begin (view, parent);
                return;
            }
            target = o.get_string_member_with_default ("id", name);
        }
        var chr = new StringBuilder ();
        // Underline is a kind in the engine's property objects ("single", "none", …), not a flag.
        chr.append ("{\"bold\":%s,\"italic\":%s,\"underline\":\"%s\",\"size\":%s".printf (
            bold ? "true" : "false", italic ? "true" : "false", underline ? "single" : "none", num (size)));
        if (font != "") {
            chr.append (",\"font\":%s".printf (Json.to_string (new Json.Node.alloc ().init_string (font), false)));
        }
        if (color != null) {
            chr.append (",\"color\":\"%s\"".printf (color));
        }
        chr.append ("}");
        var rename = existing ? ",\"name\":%s".printf (Json.to_string (new Json.Node.alloc ().init_string (name), false)) : "";
        yield view.run ("styles.modify", "{\"style\":\"%s\",\"chr\":%s,\"para\":{\"align\":\"%s\",\"spaceBefore\":%s,\"spaceAfter\":%s}%s}".printf (
            target, chr.str, align, num (before), num (after), rename), true);
        if (make_default) {
            yield view.run ("styles.setDefault", "{\"style\":\"%s\",\"scope\":\"new\"}".printf (target), false);
        }
        view.refresh_styles ();
        manage.begin (view, parent);
    }
}
