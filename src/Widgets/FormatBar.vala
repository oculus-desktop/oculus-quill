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

    private OculusCraft.FormatControls controls = new OculusCraft.FormatControls ("quill");

    private Gtk.DropDown style_dropdown;
    private Gtk.StringList style_names = new Gtk.StringList (null);
    private string[] style_ids = {};

    private OculusCraft.FontPicker fonts;

    private Gtk.SpinButton size_spin;
    private Gtk.ToggleButton bold_button;
    private Gtk.ToggleButton italic_button;
    private Gtk.ToggleButton underline_button;
    private Gtk.ToggleButton strike_button;
    private Gtk.ToggleButton sub_button;
    private Gtk.ToggleButton super_button;
    private OculusCraft.ColorSplitButton color_button;
    private OculusCraft.AlignmentGroup alignment_group;
    private const string[] ALIGNMENTS = { "left", "center", "right", "justify" };
    private Gtk.ToggleButton painter_button;
    private Gtk.MenuButton table_button;
    private Gtk.ToggleButton bullets_button;
    private Gtk.ToggleButton numbering_button;

    construct {
        orientation = Gtk.Orientation.VERTICAL;
        controls.command.connect ((name, params_json) => command (name, params_json));
        controls.done.connect (() => done ());

        var wrap = controls.wrap_row ();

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
            popover = table_popover (),
            sensitive = false
        };
        table_button.update_property (Gtk.AccessibleProperty.LABEL, _("Table Tools"), -1);
        var tools = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
        var grid = table_picker ();
        tools.append (insert);
        tools.append (grid);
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
            if (!controls.syncing && index >= 0 && index < style_ids.length) {
                command ("styles.apply", string_params ("style", style_ids[index]));
                done ();
            }
        });

        fonts = controls.font_picker ("format.font");
        size_spin = controls.size_spin ("format.size");

        var face = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
        face.append (style_dropdown);
        face.append (fonts.widget);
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
        color_button = controls.color_button (_("Text Colour"), "format.color",
                                              Gdk.RGBA () { red = 0, green = 0, blue = 0, alpha = 1 });
        colors.append (color_button);

        var highlight = new Gtk.MenuButton () {

            css_classes = { "flat" },
            icon_name = "quill-highlight-symbolic",
            tooltip_text = _("Highlight Colour"),
            menu_model = highlight_menu ()
        };
        highlight.update_property (Gtk.AccessibleProperty.LABEL, _("Highlight Colour"), -1);
        colors.append (highlight);
        wrap.append (colors);
        wrap.append (separator ());

        // --- Paragraph ------------------------------------------------------------------------
        string[] icons = { "format-justify-left-symbolic", "format-justify-center-symbolic", "format-justify-right-symbolic", "format-justify-fill-symbolic" };
        string[] names = { _("Align Left"), _("Centre"), _("Align Right"), _("Justify") };
        string?[] actions = { "win.align-left", "win.align-center", "win.align-right", "win.align-justify" };
        string[] commands = { "para.alignLeft", "para.alignCenter", "para.alignRight", "para.justify" };
        alignment_group = controls.alignment (ALIGNMENTS, icons, names, actions, commands);
        var alignment = alignment_group.widget;
        for (var child = alignment.get_first_child (); child != null; child = child.get_next_sibling ()) {
            mark_toggle (child);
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
            if (!controls.syncing) {
                command ("edit.formatPainter", null);
            }
        });

        mark_toggle (painter_button);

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

        foreach (var menu_button in new Gtk.MenuButton[] { insert, grid, table_button, highlight, spacing, change_case }) {
            return_focus (menu_button);
        }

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
        var borders_action = new SimpleAction ("borders", VariantType.STRING);
        borders_action.activate.connect ((p) => {
            command ("table.borders", string_params ("kind", p.get_string ()));
            done ();
        });
        group.add_action (borders_action);
        insert_action_group ("fmt", group);
    }

    // --- Content set by the document -------------------------------------------------------

    /** The paragraph styles to offer, as parallel arrays of ids and display names. */
    public void set_styles (string[] ids, string[] names) {
        controls.syncing = true;
        style_ids = ids;
        style_names.splice (0, style_names.get_n_items (), names);
        style_dropdown.selected = Gtk.INVALID_LIST_POSITION;
        controls.syncing = false;
    }

    public void set_fonts (string[] families) {
        fonts.set_families (families);
    }

    /** Shows whether the format painter is armed. */
    public void set_painter (bool armed) {
        controls.syncing = true;
        painter_button.active = armed;
        controls.syncing = false;
    }

    /** Shows the formatting at the caret. */
    public void sync (Engine.EditState state) {
        controls.syncing = true;
        table_button.sensitive = state.in_table;
        bold_button.active = state.bold;
        italic_button.active = state.italic;
        underline_button.active = state.underline;
        strike_button.active = state.strike;
        sub_button.active = state.subscript;
        super_button.active = state.superscript;
        if (state.size > 0) {
            size_spin.value = state.size;
        }

        fonts.show (state.font);

        var style_index = Gtk.INVALID_LIST_POSITION;
        for (int i = 0; i < style_ids.length; i++) {
            if (style_ids[i] == state.paragraph_style) {
                style_index = i;
            }
        }
        style_dropdown.selected = style_index;

        alignment_group.show (state.paragraph_align);
        bullets_button.active = state.in_list && state.list_kind == "bullet";
        numbering_button.active = state.in_list && state.list_kind == "number";
        controls.syncing = false;
    }

    // --- Building blocks -------------------------------------------------------------------

    // When a menu of the bar closes, the keyboard goes back to the document, not to its button.
    private void return_focus (Gtk.MenuButton button) {
        button.notify["active"].connect (() => {
            if (!button.active) {
                Idle.add (() => {
                    done ();
                    return Source.REMOVE;
                });
            }
        });
    }

    private const int GRID_ROWS = 8;
    private const int GRID_COLUMNS = 10;

    /** Insert Table in two clicks: a grid to pick the size from, as in Word and Writer. */
    private Gtk.MenuButton table_picker () {
        var button = new Gtk.MenuButton () {
            css_classes = { "flat" },
            icon_name = "view-grid-symbolic",
            tooltip_text = _("Insert Table")
        };
        button.update_property (Gtk.AccessibleProperty.LABEL, _("Insert Table"), -1);
        var caption = new Gtk.Label (_("Insert Table"));
        var grid = new Gtk.Grid () { row_spacing = 2, column_spacing = 2 };
        Gtk.Button[] cells = {};
        for (int r = 0; r < GRID_ROWS; r++) {
            for (int c = 0; c < GRID_COLUMNS; c++) {
                var rows = r + 1;
                var columns = c + 1;
                var cell = new Gtk.Button () { css_classes = { "quill-cell" } };
                cell.update_property (Gtk.AccessibleProperty.LABEL,
                    _("%d rows, %d columns").printf (rows, columns), -1);
                cell.clicked.connect (() => {
                    button.popdown ();
                    command ("insert.table", "{\"rows\":%d,\"cols\":%d}".printf (rows, columns));
                });
                var motion = new Gtk.EventControllerMotion ();
                motion.enter.connect (() => {
                    caption.label = _("%d × %d Table").printf (rows, columns);
                    for (int i = 0; i < cells.length; i++) {
                        if (i / GRID_COLUMNS < rows && i % GRID_COLUMNS < columns) {
                            cells[i].add_css_class ("picked");
                        } else {
                            cells[i].remove_css_class ("picked");
                        }
                    }
                });
                cell.add_controller (motion);
                cells += cell;
                grid.attach (cell, c, r);
            }
        }
        var more = new Gtk.Button.with_label (_("Insert Table…")) { css_classes = { "flat" }, action_name = "win.insert-table" };
        more.clicked.connect (() => button.popdown ());
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6) {
            margin_top = 6, margin_bottom = 6, margin_start = 6, margin_end = 6
        };
        box.append (caption);
        box.append (grid);
        box.append (more);
        button.popover = new Gtk.Popover () { child = box };
        return button;
    }

    private Gtk.Separator separator () {
        return controls.separator ();
    }

    private Gtk.Box linked () {
        return controls.group ();
    }

    private Gtk.ToggleButton toggle (string? icon, string label, string? action, string? engine_command, string? text = null) {
        var button = controls.toggle (icon, label, action, engine_command, text);
        mark_toggle (button);
        return button;
    }

    // Setting `css_classes` drops the "toggle" class a toggle button starts with, and the accent colour of
    // a checked one is styled through it.
    private static void mark_toggle (Gtk.Widget button) {
        button.add_css_class ("toggle");
    }

    private Gtk.Button plain (string icon, string label, string? action, string engine_command) {
        return controls.plain (icon, label, action, engine_command);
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
        var references = new Menu ();
        references.append (_("Footnote"), "win.insert-footnote");
        references.append (_("Caption…"), "win.insert-caption");
        menu.append_section (null, references);
        var page = new Menu ();
        page.append (_("Page Break"), "win.insert-page-break");
        page.append (_("Page Number"), "win.insert-page-number");
        page.append (_("Page X of Y"), "win.insert-page-x-of-y");
        page.append (_("Edit Header"), "win.insert-header");
        page.append (_("Edit Footer"), "win.insert-footer");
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

        string[] cell_ids = { "table.merge" };
        string[] cell_names = { _("Merge Cells") };
        var cells = new Menu ();
        for (int i = 0; i < cell_ids.length; i++) {
            var item = new MenuItem (cell_names[i], null);
            item.set_action_and_target_value ("fmt.table", new Variant.string (cell_ids[i]));
            cells.append_item (item);
        }
        cells.append (_("Split Cells…"), "win.split-cells");
        menu.append_section (null, cells);

        string[] border_ids = { "all", "outside", "inside", "top", "bottom", "left", "right", "none" };
        string[] border_names = { _("All Borders"), _("Outside Borders"), _("Inside Borders"), _("Top Border"),
                                  _("Bottom Border"), _("Left Border"), _("Right Border"), _("No Border") };
        var borders = new Menu ();
        for (int i = 0; i < border_ids.length; i++) {
            var item = new MenuItem (border_names[i], null);
            item.set_action_and_target_value ("fmt.borders", new Variant.string (border_ids[i]));
            borders.append_item (item);
        }
        var look = new Menu ();
        look.append_submenu (_("Borders"), borders);
        var swatches = new MenuItem (null, null);
        swatches.set_attribute ("custom", "s", "shading");
        look.append_item (swatches);
        look.append (_("More Shading Colours…"), "win.cell-shading");
        menu.append_section (null, look);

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

    // The table menu, with cell shading colours one click away.
    private Gtk.Popover table_popover () {
        var popover = new Gtk.PopoverMenu.from_model (table_menu ());
        string?[] colours = { "D9D9D9", "BDD7EE", "C6EFCE", "FFF2CC", "F8CBAD", "E2D0F0", null };
        string[] names = { _("Grey"), _("Blue"), _("Green"), _("Yellow"), _("Orange"), _("Purple"), _("No Shading") };
        var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 4) { margin_start = 12, margin_end = 12, margin_top = 4 };
        for (int i = 0; i < colours.length; i++) {
            var colour = colours[i];
            var button = new Gtk.Button () {
                css_classes = { "quill-swatch", "quill-swatch-%s".printf (colour ?? "none") },
                tooltip_text = _("Cell Shading: %s").printf (names[i])
            };
            button.update_property (Gtk.AccessibleProperty.LABEL, _("Cell Shading: %s").printf (names[i]), -1);
            button.clicked.connect (() => {
                popover.popdown ();
                command ("table.shading", colour != null ? string_params ("color", colour) : "{\"color\":null}");
                done ();
            });
            row.append (button);
        }
        popover.add_child (row, "shading");
        return popover;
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
            var item = new MenuItem ("%g".printf (value), null);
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
        return OculusCraft.FormatControls.string_params (name, value);
    }
}
