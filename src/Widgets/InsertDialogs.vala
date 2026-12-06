/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// The small dialogs behind the Insert menu: link, table, bookmark, header/footer text, picture and
// symbol pickers. Each one gathers parameters and hands an engine command to the document view.
namespace Quill.InsertDialogs {
    private Adw.AlertDialog build (string heading, string? body, string confirm_label, Gtk.Widget extra) {
        var dialog = new Adw.AlertDialog (heading, body) {
            extra_child = extra
        };
        dialog.add_response ("cancel", _("Cancel"));
        dialog.add_response ("ok", confirm_label);
        dialog.set_response_appearance ("ok", Adw.ResponseAppearance.SUGGESTED);
        dialog.default_response = "ok";
        dialog.close_response = "cancel";
        return dialog;
    }

    private string json_object (string[] keys, string?[] values) {
        var b = new Json.Builder ();
        b.begin_object ();
        for (int i = 0; i < keys.length; i++) {
            if (values[i] != null && values[i] != "") {
                b.set_member_name (keys[i]).add_string_value (values[i]);
            }
        }
        b.end_object ();
        return Json.to_string (b.get_root (), false);
    }

    /** Insert Link: the address, and the text to show when nothing is selected. */
    public void link (DocumentView view, Gtk.Widget parent) {
        var url = new Gtk.Entry () {
            placeholder_text = "https://",
            activates_default = true,
            input_purpose = Gtk.InputPurpose.URL
        };
        url.update_property (Gtk.AccessibleProperty.LABEL, _("Web Address"), -1);
        var text = new Gtk.Entry () {
            placeholder_text = _("Text to display (optional)"),
            activates_default = true
        };
        text.update_property (Gtk.AccessibleProperty.LABEL, _("Text to Display"), -1);
        text.visible = !view.has_selection;

        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
        box.append (url);
        box.append (text);

        var dialog = build (_("Insert Link"), null, _("Insert"), box);
        dialog.response.connect ((response) => {
            if (response == "ok" && url.text.strip () != "") {
                view.run.begin ("insert.link", json_object ({ "url", "text" }, { url.text.strip (), text.text }));
            }
        });
        dialog.present (parent);
        url.grab_focus ();
    }

    /** Insert Table: rows and columns. */
    public void table (DocumentView view, Gtk.Widget parent) {
        var rows = new Gtk.SpinButton.with_range (1, 100, 1) { value = 3 };
        rows.update_property (Gtk.AccessibleProperty.LABEL, _("Rows"), -1);
        var columns = new Gtk.SpinButton.with_range (1, 20, 1) { value = 3 };
        columns.update_property (Gtk.AccessibleProperty.LABEL, _("Columns"), -1);

        var grid = new Gtk.Grid () { row_spacing = 6, column_spacing = 12, halign = Gtk.Align.CENTER };
        grid.attach (new Gtk.Label (_("Rows")) { halign = Gtk.Align.START }, 0, 0);
        grid.attach (rows, 1, 0);
        grid.attach (new Gtk.Label (_("Columns")) { halign = Gtk.Align.START }, 0, 1);
        grid.attach (columns, 1, 1);

        var dialog = build (_("Insert Table"), null, _("Insert"), grid);
        dialog.response.connect ((response) => {
            if (response == "ok") {
                view.run.begin ("insert.table", "{\"rows\":%d,\"cols\":%d}".printf ((int) rows.value, (int) columns.value));
            }
        });
        dialog.present (parent);
    }

    /** Insert Bookmark: a name. */
    public void bookmark (DocumentView view, Gtk.Widget parent) {
        var name = new Gtk.Entry () {
            placeholder_text = _("Bookmark name"),
            activates_default = true
        };
        name.update_property (Gtk.AccessibleProperty.LABEL, _("Bookmark Name"), -1);
        var dialog = build (_("Insert Bookmark"), _("Link to a bookmark to jump here."), _("Insert"), name);
        dialog.response.connect ((response) => {
            if (response == "ok" && name.text.strip () != "") {
                view.run.begin ("insert.bookmark", json_object ({ "name" }, { name.text.strip () }));
            }
        });
        dialog.present (parent);
        name.grab_focus ();
    }

    /** Header or footer text for the document ("insert.header" or "insert.footer"). */
    public void page_text (DocumentView view, Gtk.Widget parent, bool header) {
        var text = new Gtk.Entry () {
            placeholder_text = header ? _("Header text") : _("Footer text"),
            activates_default = true
        };
        text.update_property (Gtk.AccessibleProperty.LABEL, header ? _("Header Text") : _("Footer Text"), -1);
        var dialog = build (header ? _("Header") : _("Footer"),
            header ? _("Shown at the top of every page.") : _("Shown at the bottom of every page."),
            _("Apply"), text);
        dialog.response.connect ((response) => {
            if (response == "ok") {
                view.run.begin (header ? "insert.header" : "insert.footer", json_object ({ "text" }, { text.text }));
            }
        });
        dialog.present (parent);
        text.grab_focus ();
    }

    private const string[] SYMBOLS = {
        "©", "®", "™", "°", "±", "×", "÷", "≠", "≤", "≥", "≈", "∞",
        "§", "¶", "†", "‡", "•", "…", "–", "—", "‘", "’", "“", "”",
        "«", "»", "¿", "¡", "€", "£", "¥", "¢", "½", "¼", "¾", "²",
        "³", "µ", "π", "Ω", "α", "β", "γ", "δ", "←", "→", "↑", "↓",
        "✓", "✗", "★", "♥", "♪", "☺", "√", "∑"
    };

    /** Insert Symbol: a grid of common characters. */
    public void symbol (DocumentView view, Gtk.Widget parent) {
        var flow = new Gtk.FlowBox () {
            selection_mode = Gtk.SelectionMode.NONE,
            max_children_per_line = 12,
            min_children_per_line = 12,
            homogeneous = true,
            row_spacing = 2,
            column_spacing = 2
        };
        var dialog = new Adw.Dialog () {
            title = _("Insert Symbol"),
            content_width = 420
        };
        foreach (var symbol in SYMBOLS) {
            var button = new Gtk.Button.with_label (symbol) { tooltip_text = symbol };
            button.add_css_class ("flat");
            button.update_property (Gtk.AccessibleProperty.LABEL, symbol, -1);
            button.clicked.connect (() => {
                view.run.begin ("insert.symbol", json_object ({ "char" }, { symbol }));
                dialog.close ();
            });
            flow.append (button);
        }
        var scroll = new Gtk.ScrolledWindow () {
            child = flow,
            propagate_natural_height = true,
            max_content_height = 320
        };
        flow.margin_top = flow.margin_bottom = flow.margin_start = flow.margin_end = 12;
        var toolbar = new Adw.ToolbarView () { content = scroll };
        toolbar.add_top_bar (new Adw.HeaderBar ());
        dialog.child = toolbar;
        dialog.present (parent);
    }

    /** Insert Picture: choose an image file; its bytes go to the engine, so any location works. */
    public async void picture (DocumentView view, Gtk.Window parent) {
        var filter = new Gtk.FileFilter () { name = _("Images") };
        filter.add_mime_type ("image/*");
        var filters = new ListStore (typeof (Gtk.FileFilter));
        filters.append (filter);
        var chooser = new Gtk.FileDialog () {
            title = _("Insert Picture"),
            filters = filters,
            default_filter = filter
        };
        try {
            var file = yield chooser.open (parent, null);
            yield view.insert_picture_file (file);
        } catch (Error e) {
            if (!(e is Gtk.DialogError.DISMISSED)) {
                warning ("Insert picture: %s", e.message);
            }
        }
    }

    /** Footnote or endnote: the note's text. */
    public void note (DocumentView view, Gtk.Widget parent, bool endnote) {
        var text = new Gtk.Entry () {
            placeholder_text = endnote ? _("Endnote text") : _("Footnote text"),
            activates_default = true
        };
        text.update_property (Gtk.AccessibleProperty.LABEL, endnote ? _("Endnote Text") : _("Footnote Text"), -1);
        var dialog = build (endnote ? _("Insert Endnote") : _("Insert Footnote"), null, _("Insert"), text);
        dialog.response.connect ((response) => {
            if (response == "ok") {
                view.run.begin (endnote ? "references.endnote" : "references.footnote",
                    json_object ({ "text" }, { text.text }));
            }
        });
        dialog.present (parent);
        text.grab_focus ();
    }

    /** Table of Contents: depth and title; inserting again replaces an existing table. */
    public void table_of_contents (DocumentView view, Gtk.Widget parent) {
        var levels = new Gtk.SpinButton.with_range (1, 9, 1) { value = 3 };
        levels.update_property (Gtk.AccessibleProperty.LABEL, _("Heading Levels"), -1);
        var title = new Gtk.Entry () { text = _("Contents"), activates_default = true };
        title.update_property (Gtk.AccessibleProperty.LABEL, _("Title"), -1);
        var numbers = new Gtk.CheckButton.with_label (_("Show page numbers")) { active = true };

        var grid = new Gtk.Grid () { row_spacing = 6, column_spacing = 12, halign = Gtk.Align.CENTER };
        grid.attach (new Gtk.Label (_("Title")) { halign = Gtk.Align.START }, 0, 0);
        grid.attach (title, 1, 0);
        grid.attach (new Gtk.Label (_("Levels")) { halign = Gtk.Align.START }, 0, 1);
        grid.attach (levels, 1, 1);
        grid.attach (numbers, 0, 2, 2);

        var dialog = build (_("Table of Contents"), _("Built from the document’s headings."), _("Insert"), grid);
        dialog.response.connect ((response) => {
            if (response == "ok") {
                var b = new Json.Builder ();
                b.begin_object ()
                    .set_member_name ("levels").add_int_value ((int) levels.value)
                    .set_member_name ("title").add_string_value (title.text)
                    .set_member_name ("pageNumbers").add_boolean_value (numbers.active)
                    .end_object ();
                view.run.begin ("references.toc", Json.to_string (b.get_root (), false));
            }
        });
        dialog.present (parent);
    }

    /** Insert Caption: a label (Figure, Table, Equation) and its text. */
    public void caption (DocumentView view, Gtk.Widget parent) {
        string[] labels = { "Figure", "Table", "Equation" };
        var label = new Gtk.DropDown.from_strings ({ _("Figure"), _("Table"), _("Equation") });
        label.update_property (Gtk.AccessibleProperty.LABEL, _("Label"), -1);
        var text = new Gtk.Entry () { placeholder_text = _("Caption text"), activates_default = true };
        text.update_property (Gtk.AccessibleProperty.LABEL, _("Caption Text"), -1);
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
        box.append (label);
        box.append (text);
        var dialog = build (_("Insert Caption"), null, _("Insert"), box);
        dialog.response.connect ((response) => {
            if (response == "ok") {
                view.run.begin ("references.caption",
                    json_object ({ "label", "text" }, { labels[label.selected], text.text }));
            }
        });
        dialog.present (parent);
        text.grab_focus ();
    }
}
