/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// The formatting bar above the document: paragraph style, font, size, character styling, colours,
// alignment, lists, indents, line spacing. It only turns clicks into engine commands (the
// `command` signal) and shows the formatting at the caret (`sync`); DocumentView runs the commands.
// Groups sit in an Adw.WrapBox, so a narrow window wraps the bar onto a second row instead of
// cutting controls off.
public class Quill.FormatBar : Gtk.Box {
    /** An engine command to run, e.g. ("format.size", "{\"size\":14}"). */
    public signal void command (string name, string? params_json);
    /** Hands keyboard focus back to the document after a choice. */
    public signal void done ();

    private bool syncing = false;

    private Gtk.DropDown style_dropdown;
    private Gtk.StringList style_names = new Gtk.StringList (null);
    private string[] style_ids = {};

    private Gtk.DropDown font_dropdown;
    private Gtk.StringList font_names = new Gtk.StringList (null);

    private Gtk.SpinButton size_spin;
    private Gtk.ToggleButton bold_button;
    private Gtk.ToggleButton italic_button;
    private Gtk.ToggleButton underline_button;
    private Gtk.ToggleButton strike_button;
    private Gtk.ToggleButton sub_button;
    private Gtk.ToggleButton super_button;
    private Gtk.ColorDialogButton color_button;
    private Gtk.ToggleButton[] align_buttons = {};
    private const string[] ALIGNMENTS = { "left", "center", "right", "justify" };
    private Gtk.ToggleButton painter_button;
    private Gtk.MenuButton table_button;
    private Gtk.ToggleButton bullets_button;
    private Gtk.ToggleButton numbering_button;

    construct {
        orientation = Gtk.Orientation.VERTICAL;

        var wrap = new Adw.WrapBox () {
            margin_start = 6,
            margin_end = 6,
            margin_top = 4,
            margin_bottom = 4,
            child_spacing = 12,
            line_spacing = 4
        };

        // --- Insert and table tools ---------------------------------------------------------
        var insert = new Gtk.MenuButton () {
            css_classes = { "flat" },
            label = _("Insert"),
            tooltip_text = _("Insert"),
            menu_model = insert_menu ()
        };
        insert.update_property (Gtk.AccessibleProperty.LABEL, _("Insert"), -1);
        table_button = new Gtk.MenuButton () {
            css_classes = { "flat" },
            label = _("Table"),
            tooltip_text = _("Table Tools"),
            menu_model = table_menu (),
            visible = false
        };
        table_button.update_property (Gtk.AccessibleProperty.LABEL, _("Table Tools"), -1);
        var tools = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
        tools.append (insert);
        tools.append (table_button);
        wrap.append (tools);

        // --- Style and font ---------------------------------------------------------------
        style_dropdown = new Gtk.DropDown (style_names, null) {
            tooltip_text = _("Paragraph Style"),
            width_request = 140
        };
        style_dropdown.update_property (Gtk.AccessibleProperty.LABEL, _("Paragraph Style"), -1);
        style_dropdown.notify["selected"].connect (() => {
            var index = (int) style_dropdown.selected;
            if (!syncing && index >= 0 && index < style_ids.length) {
                command ("styles.apply", string_params ("style", style_ids[index]));
                done ();
            }
        });

        font_dropdown = new Gtk.DropDown (font_names, new Gtk.PropertyExpression (typeof (Gtk.StringObject), null, "string")) {
            tooltip_text = _("Font"),
            enable_search = true,
            width_request = 170
        };
        font_dropdown.update_property (Gtk.AccessibleProperty.LABEL, _("Font"), -1);
        font_dropdown.notify["selected"].connect (() => {
            var item = font_dropdown.selected_item as Gtk.StringObject;
            if (!syncing && item != null) {
                command ("format.font", string_params ("name", item.string));
                done ();
            }
        });

        size_spin = new Gtk.SpinButton.with_range (6, 96, 1) {
            value = 11,
            tooltip_text = _("Font Size"),
            focus_on_click = false,
            width_chars = 3
        };
        size_spin.update_property (Gtk.AccessibleProperty.LABEL, _("Font Size"), -1);
        size_spin.value_changed.connect (() => {
            if (!syncing) {
                command ("format.size", "{\"size\":%s}".printf (size_spin.value.to_string ()));
                done ();
            }
        });

        var face = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
        face.append (style_dropdown);
        face.append (font_dropdown);
        face.append (size_spin);
        wrap.append (face);
        wrap.append (separator ());

        // --- Character styling ------------------------------------------------------------
        var character = linked ();
        bold_button = toggle ("format-text-bold-symbolic", _("Bold"), "win.bold", "format.bold");
        italic_button = toggle ("format-text-italic-symbolic", _("Italic"), "win.italic", "format.italic");
        underline_button = toggle ("format-text-underline-symbolic", _("Underline"), "win.underline", "format.underline");
        strike_button = toggle ("format-text-strikethrough-symbolic", _("Strikethrough"), null, "format.strikethrough");
        character.append (bold_button);
        character.append (italic_button);
        character.append (underline_button);
        character.append (strike_button);
        wrap.append (character);
        wrap.append (separator ());

        var scripts = linked ();
        sub_button = toggle ("format-text-subscript-symbolic", _("Subscript"), null, "format.subscript");
        super_button = toggle ("format-text-superscript-symbolic", _("Superscript"), null, "format.superscript");
        scripts.append (sub_button);
        scripts.append (super_button);
        wrap.append (scripts);

        // --- Colours ------------------------------------------------------------------------
        var colors = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
        color_button = new Gtk.ColorDialogButton (new Gtk.ColorDialog () {
            title = _("Text Colour"),
            with_alpha = false
        }) {
            tooltip_text = _("Text Colour"),
            rgba = Gdk.RGBA () { red = 0, green = 0, blue = 0, alpha = 1 }
        };
        color_button.add_css_class ("quill-swatch");
        color_button.update_property (Gtk.AccessibleProperty.LABEL, _("Text Colour"), -1);
        color_button.notify["rgba"].connect (() => {
            if (!syncing) {
                Gdk.RGBA? c = color_button.get_rgba ();
                if (c == null) {
                    return;
                }
                command ("format.color", string_params ("color", "%02X%02X%02X".printf (
                    (int) Math.round (c.red * 255), (int) Math.round (c.green * 255), (int) Math.round (c.blue * 255))));
                done ();
            }
        });
        colors.append (color_button);

        var highlight = new Gtk.MenuButton () {

            css_classes = { "flat" },
            icon_name = "color-select-symbolic",
            tooltip_text = _("Highlight Colour"),
            menu_model = highlight_menu ()
        };
        highlight.update_property (Gtk.AccessibleProperty.LABEL, _("Highlight Colour"), -1);
        colors.append (highlight);
        wrap.append (colors);
        wrap.append (separator ());

        // --- Paragraph ------------------------------------------------------------------------
        var alignment = linked ();
        string[] icons = { "format-justify-left-symbolic", "format-justify-center-symbolic", "format-justify-right-symbolic", "format-justify-fill-symbolic" };
        string[] names = { _("Align Left"), _("Centre"), _("Align Right"), _("Justify") };
        string[] actions = { "win.align-left", "win.align-center", "win.align-right", "win.align-justify" };
        for (int i = 0; i < ALIGNMENTS.length; i++) {
            var button = toggle (icons[i], names[i], actions[i], null);
            var command_name = "para." + (i == 3 ? "justify" : "align" + ALIGNMENTS[i].substring (0, 1).up () + ALIGNMENTS[i].substring (1));
            button.toggled.connect (() => {
                if (!syncing && button.active) {
                    command (command_name, null);
                    done ();
                } else if (!syncing) {
                    // Clicking the active alignment must not leave nothing selected.
                    syncing = true;
                    button.active = true;
                    syncing = false;
                }
            });
            align_buttons += button;
            alignment.append (button);
        }
        wrap.append (alignment);
        wrap.append (separator ());

        var lists = linked ();
        bullets_button = toggle ("view-list-bullet-symbolic", _("Bulleted List"), "win.bullets", "para.bullets");
        numbering_button = toggle ("view-list-ordered-symbolic", _("Numbered List"), "win.numbering", "para.numbering");
        var outdent = plain ("format-indent-less-symbolic", _("Decrease Indent"), "win.outdent", "para.outdent");
        var indent = plain ("format-indent-more-symbolic", _("Increase Indent"), "win.indent", "para.indent");
        lists.append (bullets_button);
        lists.append (numbering_button);
        lists.append (outdent);
        lists.append (indent);
        wrap.append (lists);

        var spacing = new Gtk.MenuButton () {

            css_classes = { "flat" },
            icon_name = "format-line-spacing-symbolic",
            tooltip_text = _("Line Spacing"),
            menu_model = spacing_menu ()
        };
        spacing.update_property (Gtk.AccessibleProperty.LABEL, _("Line Spacing"), -1);
        wrap.append (spacing);

        painter_button = new Gtk.ToggleButton () {
            css_classes = { "flat" },
            icon_name = "applications-graphics-symbolic",
            tooltip_text = _("Copy Formatting: click it, then select the text to format"),
            focus_on_click = false
        };
        painter_button.update_property (Gtk.AccessibleProperty.LABEL, _("Copy Formatting"), -1);
        painter_button.toggled.connect (() => {
            if (!syncing) {
                command ("edit.formatPainter", null);
            }
        });

        var clean = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
        clean.append (painter_button);
        var change_case = new Gtk.MenuButton () {
            css_classes = { "flat" },
            label = _("Aa"),
            tooltip_text = _("Change Case"),
            menu_model = case_menu ()
        };
        change_case.update_property (Gtk.AccessibleProperty.LABEL, _("Change Case"), -1);
        var clear = plain ("edit-clear-all-symbolic", _("Clear Formatting"), null, "format.clear");
        clean.append (change_case);
        clean.append (clear);
        wrap.append (clean);

        append (wrap);

        // Menu choices arrive as actions on this widget's own group.
        var group = new SimpleActionGroup ();
        var highlight_action = new SimpleAction ("highlight", VariantType.STRING);
        highlight_action.activate.connect ((p) => {
            command ("format.highlight", string_params ("color", p.get_string ()));
            done ();
        });
        group.add_action (highlight_action);
        var spacing_action = new SimpleAction ("spacing", VariantType.DOUBLE);
        spacing_action.activate.connect ((p) => {
            command ("para.lineSpacing", "{\"value\":%s}".printf (p.get_double ().to_string ()));
            done ();
        });
        group.add_action (spacing_action);
        var case_action = new SimpleAction ("case", VariantType.STRING);
        case_action.activate.connect ((p) => {
            command ("format.changeCase", string_params ("mode", p.get_string ()));
            done ();
        });
        group.add_action (case_action);
        var table_action = new SimpleAction ("table", VariantType.STRING);
        table_action.activate.connect ((p) => {
            command (p.get_string (), null);
            done ();
        });
        group.add_action (table_action);
        insert_action_group ("fmt", group);
    }

    // --- Content set by the document -------------------------------------------------------

    /** The paragraph styles to offer, as parallel arrays of ids and display names. */
    public void set_styles (string[] ids, string[] names) {
        syncing = true;
        style_ids = ids;
        style_names.splice (0, style_names.get_n_items (), names);
        style_dropdown.selected = Gtk.INVALID_LIST_POSITION;
        syncing = false;
    }

    public void set_fonts (string[] families) {
        syncing = true;
        font_names.splice (0, font_names.get_n_items (), families);
        font_dropdown.selected = Gtk.INVALID_LIST_POSITION;
        syncing = false;
    }

    /** Shows whether the format painter is armed. */
    public void set_painter (bool armed) {
        syncing = true;
        painter_button.active = armed;
        syncing = false;
    }

    /** Shows the formatting at the caret. */
    public void sync (Engine.EditState state) {
        syncing = true;
        table_button.visible = state.in_table;
        bold_button.active = state.bold;
        italic_button.active = state.italic;
        underline_button.active = state.underline;
        strike_button.active = state.strike;
        sub_button.active = state.subscript;
        super_button.active = state.superscript;
        if (state.size > 0) {
            size_spin.value = state.size;
        }

        if (state.font != null) {
            select_font (state.font);
        } else {
            font_dropdown.selected = Gtk.INVALID_LIST_POSITION;
        }

        var style_index = Gtk.INVALID_LIST_POSITION;
        for (int i = 0; i < style_ids.length; i++) {
            if (style_ids[i] == state.paragraph_style) {
                style_index = i;
            }
        }
        style_dropdown.selected = style_index;

        for (int i = 0; i < ALIGNMENTS.length; i++) {
            align_buttons[i].active = ALIGNMENTS[i] == state.paragraph_align;
        }
        bullets_button.active = state.in_list && state.list_kind == "bullet";
        numbering_button.active = state.in_list && state.list_kind == "number";

        var rgba = Gdk.RGBA ();
        if (state.color != null && state.color.length == 6 && rgba.parse ("#" + state.color)) {
            color_button.rgba = rgba;
        } else {
            color_button.rgba = Gdk.RGBA () { red = 0, green = 0, blue = 0, alpha = 1 };
        }
        syncing = false;
    }

    private void select_font (string family) {
        for (uint i = 0; i < font_names.get_n_items (); i++) {
            if (font_names.get_string (i) == family) {
                font_dropdown.selected = i;
                return;
            }
        }
        // A font the picker does not list (it came with the document): add it so it shows.
        font_names.append (family);
        font_dropdown.selected = font_names.get_n_items () - 1;
    }

    // --- Building blocks -------------------------------------------------------------------

    private static Gtk.Separator separator () {
        return new Gtk.Separator (Gtk.Orientation.VERTICAL) { margin_top = 4, margin_bottom = 4 };
    }

    private static Gtk.Box linked () {
        // Flat buttons side by side: an active toggle is the only one with a background.
        return new Gtk.Box (Gtk.Orientation.HORIZONTAL, 2);
    }

    private Gtk.ToggleButton toggle (string? icon, string label, string? action, string? engine_command, string? text = null) {
        var button = new Gtk.ToggleButton () {
            css_classes = { "flat" },
            focus_on_click = false,
            tooltip_markup = action != null ? OculusCraft.Application.accel_tooltip (action, label) : label
        };
        if (icon != null) {
            button.icon_name = icon;
        } else {
            button.child = new Gtk.Label (text);
        }
        button.update_property (Gtk.AccessibleProperty.LABEL, label, -1);
        if (engine_command != null) {
            button.toggled.connect (() => {
                if (!syncing) {
                    command (engine_command, null);
                }
            });
        }
        return button;
    }

    private Gtk.Button plain (string icon, string label, string? action, string engine_command) {
        var button = new Gtk.Button.from_icon_name (icon) {
            css_classes = { "flat" },
            focus_on_click = false,
            tooltip_markup = action != null ? OculusCraft.Application.accel_tooltip (action, label) : label
        };
        button.update_property (Gtk.AccessibleProperty.LABEL, label, -1);
        button.clicked.connect (() => command (engine_command, null));
        return button;
    }

    private static MenuModel insert_menu () {
        var menu = new Menu ();
        var objects = new Menu ();
        objects.append (_("Picture…"), "win.insert-picture");
        objects.append (_("Table…"), "win.insert-table");
        objects.append (_("Link…"), "win.insert-link");
        objects.append (_("Symbol…"), "win.insert-symbol");
        objects.append (_("Equation…"), "win.insert-equation");
        objects.append (_("Text Box…"), "win.insert-text-box");
        objects.append (_("Shape…"), "win.insert-shape");
        objects.append (_("WordArt…"), "win.insert-word-art");
        objects.append (_("Format WordArt…"), "win.format-word-art");
        objects.append (_("Chart…"), "win.insert-chart");
        objects.append (_("Bookmark…"), "win.insert-bookmark");
        menu.append_section (null, objects);
        var page = new Menu ();
        page.append (_("Page Break"), "win.insert-page-break");
        page.append (_("Page Number"), "win.insert-page-number");
        page.append (_("Header…"), "win.insert-header");
        page.append (_("Footer…"), "win.insert-footer");
        menu.append_section (null, page);
        return menu;
    }

    private static MenuModel table_menu () {
        var menu = new Menu ();
        string[] ids = { "table.insertRowAbove", "table.insertRowBelow", "table.insertColumnLeft", "table.insertColumnRight" };
        string[] names = { _("Insert Row Above"), _("Insert Row Below"), _("Insert Column Left"), _("Insert Column Right") };
        var insert = new Menu ();
        for (int i = 0; i < ids.length; i++) {
            var item = new MenuItem (names[i], null);
            item.set_action_and_target_value ("fmt.table", new Variant.string (ids[i]));
            insert.append_item (item);
        }
        menu.append_section (null, insert);

        string[] cell_ids = { "table.merge", "table.split" };
        string[] cell_names = { _("Merge Cells"), _("Split Cells") };
        var cells = new Menu ();
        for (int i = 0; i < cell_ids.length; i++) {
            var item = new MenuItem (cell_names[i], null);
            item.set_action_and_target_value ("fmt.table", new Variant.string (cell_ids[i]));
            cells.append_item (item);
        }
        menu.append_section (null, cells);

        string[] delete_ids = { "table.deleteRow", "table.deleteColumn", "table.deleteTable" };
        string[] delete_names = { _("Delete Row"), _("Delete Column"), _("Delete Table") };
        var delete = new Menu ();
        for (int i = 0; i < delete_ids.length; i++) {
            var item = new MenuItem (delete_names[i], null);
            item.set_action_and_target_value ("fmt.table", new Variant.string (delete_ids[i]));
            delete.append_item (item);
        }
        menu.append_section (null, delete);
        var properties = new Menu ();
        properties.append (_("Table Properties…"), "win.table-properties");
        menu.append_section (null, properties);
        return menu;
    }

    private static MenuModel highlight_menu () {
        var menu = new Menu ();
        string[] ids = { "yellow", "brightGreen", "turquoise", "pink", "blue", "red", "darkBlue", "teal", "green", "violet", "darkRed", "darkYellow", "gray50", "gray25", "black" };
        string[] names = { _("Yellow"), _("Bright Green"), _("Turquoise"), _("Pink"), _("Blue"), _("Red"), _("Dark Blue"), _("Teal"), _("Green"), _("Violet"), _("Dark Red"), _("Dark Yellow"), _("Gray 50%"), _("Gray 25%"), _("Black") };
        for (int i = 0; i < ids.length; i++) {
            var item = new MenuItem (names[i], null);
            item.set_action_and_target_value ("fmt.highlight", new Variant.string (ids[i]));
            menu.append_item (item);
        }
        var none = new Menu ();
        var remove = new MenuItem (_("No Highlight"), null);
        remove.set_action_and_target_value ("fmt.highlight", new Variant.string ("none"));
        none.append_item (remove);
        menu.append_section (null, none);
        return menu;
    }

    private static MenuModel spacing_menu () {
        var menu = new Menu ();
        double[] values = { 1.0, 1.15, 1.5, 2.0, 2.5, 3.0 };
        foreach (var value in values) {
            var item = new MenuItem (value.to_string (), null);
            item.set_action_and_target_value ("fmt.spacing", new Variant.double (value));
            menu.append_item (item);
        }
        return menu;
    }

    private static MenuModel case_menu () {
        var menu = new Menu ();
        string[] ids = { "sentence", "lower", "upper", "title", "toggle" };
        string[] names = { _("Sentence case"), _("lowercase"), _("UPPERCASE"), _("Capitalize Each Word"), _("tOGGLE cASE") };
        for (int i = 0; i < ids.length; i++) {
            var item = new MenuItem (names[i], null);
            item.set_action_and_target_value ("fmt.case", new Variant.string (ids[i]));
            menu.append_item (item);
        }
        return menu;
    }

    private static string string_params (string name, string value) {
        var b = new Json.Builder ();
        b.begin_object ().set_member_name (name).add_string_value (value).end_object ();
        return Json.to_string (b.get_root (), false);
    }
}
