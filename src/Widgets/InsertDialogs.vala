/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// The small dialogs behind the Insert menu: link, table, bookmark, header/footer text, picture and
// symbol pickers. Each one gathers parameters and hands an engine command to the document view.
using OculusCraft;

namespace Quill.InsertDialogs {
    private OculusCraft.AlertDialog build (string heading, string? body, string confirm_label, Gtk.Widget extra,
                                     string icon = "document-edit") {
        var dialog = new OculusCraft.AlertDialog (heading, body) {
            extra_child = extra,
            icon_name = icon
        };
        dialog.add_response ("cancel", _("Cancel"));
        dialog.add_response ("ok", confirm_label);
        dialog.set_response_appearance ("ok", OculusCraft.Appearance.SUGGESTED);
        dialog.default_response = "ok";
        dialog.close_response = "cancel";
        return dialog;
    }

    /**
     * Enter anywhere in `body` takes what is typed and presses the dialog's default button, at once:
     * a spin button on its own uses the first Enter only to read its number.
     */
    internal void enter_confirms (Gtk.Widget body) {
        var keys = new Gtk.EventControllerKey () { propagation_phase = Gtk.PropagationPhase.CAPTURE };
        keys.key_pressed.connect ((keyval) => {
            if (keyval != Gdk.Key.Return && keyval != Gdk.Key.KP_Enter) {
                return false;
            }
            var root = body.get_root () as Gtk.Window;
            var focus = root != null ? root.focus_widget : null;
            if (focus == null || focus.get_ancestor (typeof (Gtk.Popover)) != null
                || (focus is Gtk.Button && focus.get_ancestor (typeof (Gtk.DropDown)) == null)) {
                return false;
            }
            var spin = focus as Gtk.SpinButton ?? focus.get_ancestor (typeof (Gtk.SpinButton)) as Gtk.SpinButton;
            if (spin != null) {
                spin.update ();
            }
            return root.default_widget != null && root.default_widget.activate ();
        });
        body.add_controller (keys);
    }

    /** Presents `dialog`; once it is answered the keyboard is back in the document. */
    internal void present_over (OculusCraft.AlertDialog dialog, DocumentView view, Gtk.Widget parent) {
        dialog.response.connect (() => {
            Idle.add (() => {
                view.grab_focus_canvas ();
                return Source.REMOVE;
            });
        });
        dialog.present (parent);
    }

    /** A field with its name above it: a placeholder alone is gone as soon as something is typed. */
    internal Gtk.Box labelled (string label, Gtk.Widget field) {
        var name = new Gtk.Label (label) { halign = Gtk.Align.START, mnemonic_widget = field };
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 3);
        box.append (name);
        box.append (field);
        field.update_property (Gtk.AccessibleProperty.LABEL, label, -1);
        return box;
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
            placeholder_text = _("Optional"),
            activates_default = true
        };
        text.update_property (Gtk.AccessibleProperty.LABEL, _("Text to Display"), -1);
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
        box.append (labelled (_("Web address"), url));
        var display = labelled (_("Text to display"), text);
        display.visible = !view.has_selection;
        box.append (display);

        var dialog = build (_("Insert Link"), null, _("Insert"), box, "insert-link");
        dialog.response.connect ((response) => {
            if (response == "ok" && url.text.strip () != "") {
                view.run.begin ("insert.link", json_object ({ "url", "text" }, { url.text.strip (), text.text }));
            }
        });
        present_over (dialog, view, parent);
        url.grab_focus ();
    }

    /** Insert Table: rows and columns. */
    public void table (DocumentView view, Gtk.Widget parent) {
        var rows = new Gtk.SpinButton.with_range (1, 100, 1) { value = 3, activates_default = true };
        rows.update_property (Gtk.AccessibleProperty.LABEL, _("Rows"), -1);
        var columns = new Gtk.SpinButton.with_range (1, 20, 1) { value = 3, activates_default = true };
        columns.update_property (Gtk.AccessibleProperty.LABEL, _("Columns"), -1);

        var grid = new Gtk.Grid () { row_spacing = 6, column_spacing = 12, halign = Gtk.Align.CENTER };
        grid.attach (new Gtk.Label (_("Rows")) { halign = Gtk.Align.START }, 0, 0);
        grid.attach (rows, 1, 0);
        grid.attach (new Gtk.Label (_("Columns")) { halign = Gtk.Align.START }, 0, 1);
        grid.attach (columns, 1, 1);

        enter_confirms (grid);
        var dialog = build (_("Insert Table"), null, _("Insert"), grid, "quill-insert-table");
        dialog.response.connect ((response) => {
            if (response == "ok") {
                view.run.begin ("insert.table", "{\"rows\":%d,\"cols\":%d}".printf ((int) rows.value, (int) columns.value));
            }
        });
        present_over (dialog, view, parent);
        rows.grab_focus ();
    }

    /** Split Cells: into how many columns and rows. */
    public void split_cells (DocumentView view, Gtk.Widget parent) {
        var columns = new Gtk.SpinButton.with_range (1, 20, 1) { value = 2, activates_default = true };
        var rows = new Gtk.SpinButton.with_range (1, 50, 1) { value = 1, activates_default = true };
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
        box.append (labelled (_("Number of columns"), columns));
        box.append (labelled (_("Number of rows"), rows));
        enter_confirms (box);
        var dialog = build (_("Split Cells"), null, _("Split"), box, "quill-insert-table");
        dialog.response.connect ((response) => {
            if (response == "ok") {
                view.run.begin ("table.split", "{\"columns\":%d,\"rows\":%d}".printf ((int) columns.value, (int) rows.value));
            }
        });
        present_over (dialog, view, parent);
        columns.grab_focus ();
    }

    public async void cell_shading (DocumentView view, Gtk.Window parent) {
        var chooser = new Gtk.ColorDialog () { title = _("Cell Shading"), with_alpha = false };
        try {
            var colour = yield chooser.choose_rgba (parent, null, null);
            yield view.run ("table.shading", "{\"color\":\"%s\"}".printf (hex_of (colour)), false);
        } catch (Error e) {
            if (!(e is Gtk.DialogError.DISMISSED)) {
                warning ("Cell shading: %s", e.message);
            }
        }
        view.grab_focus_canvas ();
    }

    /** Insert Bookmark: a name. */
    public void bookmark (DocumentView view, Gtk.Widget parent) {
        var name = new Gtk.Entry () {
            activates_default = true
        };
        var dialog = build (_("Insert Bookmark"), _("Link to a bookmark to jump here."), _("Insert"),
                            labelled (_("Bookmark name"), name), "bookmark-new");
        dialog.response.connect ((response) => {
            if (response == "ok" && name.text.strip () != "") {
                view.run.begin ("insert.bookmark", json_object ({ "name" }, { name.text.strip () }));
            }
        });
        present_over (dialog, view, parent);
        name.grab_focus ();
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
        Panel? dialog = null;
        foreach (var symbol in SYMBOLS) {
            var button = new Gtk.Button.with_label (symbol) { tooltip_text = symbol };
            button.add_css_class ("flat");
            button.update_property (Gtk.AccessibleProperty.LABEL, symbol, -1);
            button.clicked.connect (() => {
                view.run.begin ("insert.symbol", json_object ({ "char" }, { symbol }));
                dialog.destroy ();
            });
            flow.append (button);
        }
        // Never scrolled sideways: the dialog is as wide as its twelve columns need.
        var scroll = new Gtk.ScrolledWindow () {
            child = flow,
            hscrollbar_policy = Gtk.PolicyType.NEVER,
            propagate_natural_height = true,
            max_content_height = 320
        };
        dialog = new Panel (_("Insert Symbol"), scroll, 420);
        dialog.show_over (parent);
        flow.get_child_at_index (0).child.grab_focus ();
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

        var dialog = build (_("Table of Contents"), _("Built from the document’s headings."), _("Insert"), grid, "quill-insert-toc");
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
        present_over (dialog, view, parent);
        title.grab_focus ();
    }

    /** Insert Caption: a label (Figure, Table, Equation) and its text. */
    public void caption (DocumentView view, Gtk.Widget parent) {
        string[] labels = { "Figure", "Table", "Equation" };
        var label = new Gtk.DropDown.from_strings ({ _("Figure"), _("Table"), _("Equation") });
        var text = new Gtk.Entry () { activates_default = true };
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
        box.append (labelled (_("Label"), label));
        box.append (labelled (_("Caption text"), text));
        var dialog = build (_("Insert Caption"), null, _("Insert"), box, "image-x-generic");
        dialog.response.connect ((response) => {
            if (response == "ok") {
                view.run.begin ("references.caption",
                    json_object ({ "label", "text" }, { labels[label.selected], text.text }));
            }
        });
        present_over (dialog, view, parent);
        text.grab_focus ();
    }

    /** Equation: LaTeX or linear text, or one of the built-in examples. */
    public void equation (DocumentView view, Gtk.Widget parent) {
        string[] builtins = { "", "pythagoras", "quadratic", "binomial", "euler", "derivative", "gaussian", "fourier", "bayes" };
        var example = new Gtk.DropDown.from_strings ({ _("Type below"), _("Pythagorean theorem"), _("Quadratic formula"),
            _("Binomial theorem"), _("Euler’s identity"), _("Derivative"), _("Gaussian integral"),
            _("Fourier series"), _("Bayes’ theorem") });
        var format = new Gtk.DropDown.from_strings ({ "LaTeX", _("Linear") });
        var text = new Gtk.Entry () { placeholder_text = "\\frac{a}{b} + x^2", activates_default = true };
        var display = new Gtk.CheckButton.with_label (_("On its own line"));

        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
        box.append (labelled (_("Example"), example));
        box.append (labelled (_("Input format"), format));
        box.append (labelled (_("Equation"), text));
        box.append (display);
        var dialog = build (_("Insert Equation"), null, _("Insert"), box, "accessories-calculator");
        dialog.response.connect ((response) => {
            if (response != "ok") {
                return;
            }
            var b = new Json.Builder ();
            b.begin_object ();
            if (example.selected > 0) {
                b.set_member_name ("builtin").add_string_value (builtins[example.selected]);
            } else if (text.text.strip () != "") {
                b.set_member_name (format.selected == 0 ? "latex" : "linear").add_string_value (text.text.strip ());
            } else {
                return;
            }
            b.set_member_name ("display").add_boolean_value (display.active);
            b.set_member_name ("edit").add_boolean_value (false);
            b.end_object ();
            view.run.begin ("insert.equation", Json.to_string (b.get_root (), false));
        });
        present_over (dialog, view, parent);
        text.grab_focus ();
    }

    /** Text Box: its text and size. */
    public void text_box (DocumentView view, Gtk.Widget parent) {
        var text = new Gtk.Entry () { activates_default = true };
        var width = new Gtk.SpinButton.with_range (40, 600, 10) { value = 180, activates_default = true };
        width.update_property (Gtk.AccessibleProperty.LABEL, _("Width (points)"), -1);
        var height = new Gtk.SpinButton.with_range (20, 800, 10) { value = 80, activates_default = true };
        height.update_property (Gtk.AccessibleProperty.LABEL, _("Height (points)"), -1);
        var grid = new Gtk.Grid () { row_spacing = 6, column_spacing = 12, halign = Gtk.Align.CENTER };
        grid.attach (labelled (_("Text"), text), 0, 0, 2);
        grid.attach (new Gtk.Label (_("Width")) { halign = Gtk.Align.START }, 0, 1);
        grid.attach (width, 1, 1);
        grid.attach (new Gtk.Label (_("Height")) { halign = Gtk.Align.START }, 0, 2);
        grid.attach (height, 1, 2);
        var dialog = build (_("Insert Text Box"), null, _("Insert"), grid, "accessories-text-editor");
        dialog.response.connect ((response) => {
            if (response == "ok") {
                var b = new Json.Builder ();
                b.begin_object ()
                    .set_member_name ("text").add_string_value (text.text)
                    .set_member_name ("width").add_double_value (width.value)
                    .set_member_name ("height").add_double_value (height.value)
                    .end_object ();
                view.run.begin ("insert.textBox", Json.to_string (b.get_root (), false));
            }
        });
        present_over (dialog, view, parent);
        text.grab_focus ();
    }

    private string hex_of (Gdk.RGBA c) {
        return "%02X%02X%02X".printf ((int) Math.round (c.red * 255), (int) Math.round (c.green * 255),
                                      (int) Math.round (c.blue * 255));
    }

    /** Shape: the kind, size and colours. */
    public void shape (DocumentView view, Gtk.Widget parent) {
        string[] kinds = { "rectangle", "roundedRectangle", "ellipse", "triangle", "diamond", "line", "arrow", "star", "heart" };
        var kind = new Gtk.DropDown.from_strings ({ _("Rectangle"), _("Rounded Rectangle"), _("Ellipse"), _("Triangle"),
            _("Diamond"), _("Line"), _("Arrow"), _("Star"), _("Heart") });
        kind.update_property (Gtk.AccessibleProperty.LABEL, _("Shape"), -1);
        var width = new Gtk.SpinButton.with_range (10, 600, 10) { value = 120, activates_default = true };
        width.update_property (Gtk.AccessibleProperty.LABEL, _("Width (points)"), -1);
        var height = new Gtk.SpinButton.with_range (10, 800, 10) { value = 80, activates_default = true };
        height.update_property (Gtk.AccessibleProperty.LABEL, _("Height (points)"), -1);
        var fill = new Gtk.ColorDialogButton (new Gtk.ColorDialog ()) { rgba = { 0.21f, 0.52f, 0.89f, 1 } };
        fill.update_property (Gtk.AccessibleProperty.LABEL, _("Fill Colour"), -1);
        var stroke = new Gtk.ColorDialogButton (new Gtk.ColorDialog ()) { rgba = { 0.1f, 0.1f, 0.1f, 1 } };
        stroke.update_property (Gtk.AccessibleProperty.LABEL, _("Outline Colour"), -1);

        var grid = new Gtk.Grid () { row_spacing = 6, column_spacing = 12, halign = Gtk.Align.CENTER };
        grid.attach (kind, 0, 0, 2);
        grid.attach (new Gtk.Label (_("Width")) { halign = Gtk.Align.START }, 0, 1);
        grid.attach (width, 1, 1);
        grid.attach (new Gtk.Label (_("Height")) { halign = Gtk.Align.START }, 0, 2);
        grid.attach (height, 1, 2);
        grid.attach (new Gtk.Label (_("Fill")) { halign = Gtk.Align.START }, 0, 3);
        grid.attach (fill, 1, 3);
        grid.attach (new Gtk.Label (_("Outline")) { halign = Gtk.Align.START }, 0, 4);
        grid.attach (stroke, 1, 4);
        var dialog = build (_("Insert Shape"), null, _("Insert"), grid, "draw-rectangle");
        dialog.response.connect ((response) => {
            if (response == "ok") {
                var b = new Json.Builder ();
                b.begin_object ()
                    .set_member_name ("kind").add_string_value (kinds[kind.selected])
                    .set_member_name ("width").add_double_value (width.value)
                    .set_member_name ("height").add_double_value (height.value)
                    .set_member_name ("fill").add_string_value (hex_of (fill.get_rgba ()))
                    .set_member_name ("stroke").add_string_value (hex_of (stroke.get_rgba ()))
                    .end_object ();
                view.run.begin ("insert.shape", Json.to_string (b.get_root (), false));
            }
        });
        present_over (dialog, view, parent);
        kind.grab_focus ();
    }

    /** Chart: a type, a title and the data as comma-separated rows (a header row names the series). */
    public void chart (DocumentView view, Gtk.Widget parent) {
        string[] types = { "column", "columnStacked", "bar", "barStacked", "line", "area", "pie", "doughnut", "scatter" };
        var type = new Gtk.DropDown.from_strings ({ _("Column"), _("Stacked Column"), _("Bar"), _("Stacked Bar"),
            _("Line"), _("Area"), _("Pie"), _("Doughnut"), _("Scatter") });
        var title = new Gtk.Entry () { activates_default = true };
        var data = new Gtk.TextView () { monospace = true, top_margin = 6, bottom_margin = 6, left_margin = 6, right_margin = 6 };
        data.update_property (Gtk.AccessibleProperty.LABEL, _("Chart Data"), -1);
        data.buffer.text = ",Series 1,Series 2\nQ1,4,2\nQ2,6,3\nQ3,5,5\nQ4,8,4";
        var scroll = new Gtk.ScrolledWindow () { child = data, min_content_height = 120, min_content_width = 320 };
        scroll.add_css_class ("card");
        var hint = new Gtk.Label (_("One row per category. The first row names the series.")) { halign = Gtk.Align.START };
        hint.add_css_class ("dim-label");
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
        box.append (labelled (_("Chart type"), type));
        box.append (labelled (_("Title"), title));
        box.append (labelled (_("Data"), scroll));
        box.append (hint);
        var dialog = build (_("Insert Chart"), null, _("Insert"), box, "application-vnd.oasis.opendocument.chart");
        dialog.response.connect ((response) => {
            if (response != "ok") {
                return;
            }
            var rows = data.buffer.text.strip ().split ("\n");
            if (rows.length < 2) {
                return;
            }
            var header = rows[0].split (",");
            var b = new Json.Builder ();
            b.begin_object ()
                .set_member_name ("type").add_string_value (types[type.selected])
                .set_member_name ("title").add_string_value (title.text)
                .set_member_name ("data").begin_object ()
                .set_member_name ("categories").begin_array ();
            for (int r = 1; r < rows.length; r++) {
                b.add_string_value (rows[r].split (",")[0].strip ());
            }
            b.end_array ().set_member_name ("series").begin_array ();
            for (int c = 1; c < header.length; c++) {
                b.begin_object ().set_member_name ("name").add_string_value (header[c].strip ())
                    .set_member_name ("values").begin_array ();
                for (int r = 1; r < rows.length; r++) {
                    var cells = rows[r].split (",");
                    double number = 0;
                    var valid = c < cells.length;
                    if (valid) {
                        valid = double.try_parse (cells[c].strip (), out number);
                    }
                    if (valid) {
                        b.add_double_value (number);
                    } else {
                        b.add_null_value ();
                    }
                }
                b.end_array ().end_object ();
            }
            b.end_array ().end_object ().end_object ();
            view.run.begin ("insert.chart", Json.to_string (b.get_root (), false));
        });
        present_over (dialog, view, parent);
        type.grab_focus ();
    }

    private Gtk.Entry labelled_entry (Gtk.Grid grid, int row, string label, string placeholder = "") {
        var entry = new Gtk.Entry () { placeholder_text = placeholder, hexpand = true, activates_default = true };
        entry.update_property (Gtk.AccessibleProperty.LABEL, label, -1);
        grid.attach (new Gtk.Label (label) { halign = Gtk.Align.START }, 0, row);
        grid.attach (entry, 1, row);
        return entry;
    }

    /** Citation: cite a source already in the document, or describe a new one. */
    public async void citation (DocumentView view, Gtk.Widget parent) {
        string[] tags = {};
        string[] names = {};
        var sources = yield view.run ("references.sources", null, false);
        if (sources.ok && sources.result != null) {
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (sources.result);
                foreach (var node in parser.get_root ().get_array ().get_elements ()) {
                    var o = node.get_object ();
                    tags += o.get_string_member_with_default ("tag", "");
                    names += "%s — %s".printf (o.get_string_member_with_default ("author", ""),
                        o.get_string_member_with_default ("title", ""));
                }
            } catch (Error e) {
                debug ("bad sources: %s", e.message);
            }
        }
        var existing = new Gtk.StringList (null);
        existing.append (_("New Source"));
        foreach (var name in names) {
            existing.append (name);
        }
        var which = new Gtk.DropDown (existing, null);
        which.update_property (Gtk.AccessibleProperty.LABEL, _("Source"), -1);

        var grid = new Gtk.Grid () { row_spacing = 6, column_spacing = 12 };
        var kind = new Gtk.DropDown.from_strings ({ _("Book"), _("Journal Article"), _("Website"), _("Report"), _("Other") });
        kind.update_property (Gtk.AccessibleProperty.LABEL, _("Type"), -1);
        grid.attach (new Gtk.Label (_("Type")) { halign = Gtk.Align.START }, 0, 0);
        grid.attach (kind, 1, 0);
        var author = labelled_entry (grid, 1, _("Author"), _("Last, First"));
        var title = labelled_entry (grid, 2, _("Title"));
        var year = labelled_entry (grid, 3, _("Year"));
        var publisher = labelled_entry (grid, 4, _("Publisher"));
        var url = labelled_entry (grid, 5, _("Web Address"));
        var pages = labelled_entry (grid, 6, _("Pages"), _("Optional"));
        which.notify["selected"].connect (() => grid.sensitive = which.selected == 0);

        var style = new Gtk.DropDown.from_strings ({ "APA", "MLA", "Chicago" });
        style.update_property (Gtk.AccessibleProperty.LABEL, _("Citation Style"), -1);
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
        box.append (which);
        box.append (grid);
        box.append (style);

        var dialog = build (_("Insert Citation"), null, _("Insert"), box, "quill-insert-citation");
        dialog.response.connect ((response) => {
            if (response != "ok") {
                return;
            }
            string[] kinds = { "book", "article", "website", "report", "other" };
            var styles = new string[] { "APA", "MLA", "Chicago" };
            send_citation.begin (view, styles[style.selected], which.selected > 0 ? tags[which.selected - 1] : null,
                kinds[kind.selected], author.text.strip (), title.text.strip (), year.text.strip (),
                publisher.text.strip (), url.text.strip (), pages.text.strip ());
        });
        present_over (dialog, view, parent);
        which.grab_focus ();
    }

    private async void send_citation (DocumentView view, string style, string? tag, string kind, string author,
                                      string title, string year, string publisher, string url, string pages) {
        yield view.run ("references.citationStyle", json_object ({ "style" }, { style }), false);
        var b = new Json.Builder ();
        b.begin_object ();
        if (tag != null) {
            b.set_member_name ("tag").add_string_value (tag);
        } else {
            if (author == "" && title == "") {
                return;
            }
            b.set_member_name ("source").begin_object ()
                .set_member_name ("kind").add_string_value (kind)
                .set_member_name ("author").add_string_value (author)
                .set_member_name ("title").add_string_value (title)
                .set_member_name ("year").add_string_value (year)
                .set_member_name ("publisher").add_string_value (publisher)
                .set_member_name ("url").add_string_value (url)
                .end_object ();
        }
        if (pages != "") {
            b.set_member_name ("pages").add_string_value (pages);
        }
        b.end_object ();
        yield view.run ("references.citation", Json.to_string (b.get_root (), false));
    }

    /** Mark Entry (the selection, or typed) and Insert Index. */
    public void index_entry (DocumentView view, Gtk.Widget parent) {
        var grid = new Gtk.Grid () { row_spacing = 6, column_spacing = 12 };
        var entry = labelled_entry (grid, 0, _("Entry"), _("Uses the selected text when empty"));
        var sub = labelled_entry (grid, 1, _("Subentry"));
        var all = new Gtk.CheckButton.with_label (_("Mark every occurrence"));
        grid.attach (all, 0, 2, 2);
        var dialog = build (_("Mark Index Entry"), null, _("Mark"), grid, "tag-new");
        dialog.response.connect ((response) => {
            if (response != "ok") {
                return;
            }
            var b = new Json.Builder ();
            b.begin_object ();
            if (entry.text.strip () != "") {
                b.set_member_name ("entry").add_string_value (entry.text.strip ());
            }
            if (sub.text.strip () != "") {
                b.set_member_name ("subentry").add_string_value (sub.text.strip ());
            }
            b.set_member_name ("all").add_boolean_value (all.active).end_object ();
            view.run.begin ("references.markEntry", Json.to_string (b.get_root (), false));
        });
        present_over (dialog, view, parent);
        entry.grab_focus ();
    }

    public void index (DocumentView view, Gtk.Widget parent) {
        var columns = new Gtk.SpinButton.with_range (1, 4, 1) { value = 2, activates_default = true };
        columns.update_property (Gtk.AccessibleProperty.LABEL, _("Columns"), -1);
        var kind = new Gtk.DropDown.from_strings ({ _("Indented"), _("Run-in") });
        kind.update_property (Gtk.AccessibleProperty.LABEL, _("Layout"), -1);
        var grid = new Gtk.Grid () { row_spacing = 6, column_spacing = 12, halign = Gtk.Align.CENTER };
        grid.attach (new Gtk.Label (_("Layout")) { halign = Gtk.Align.START }, 0, 0);
        grid.attach (kind, 1, 0);
        grid.attach (new Gtk.Label (_("Columns")) { halign = Gtk.Align.START }, 0, 1);
        grid.attach (columns, 1, 1);
        var dialog = build (_("Insert Index"), _("Lists the entries you marked."), _("Insert"), grid, "tag");
        dialog.response.connect ((response) => {
            if (response == "ok") {
                view.run.begin ("references.index", "{\"type\":\"%s\",\"columns\":%d}".printf (
                    kind.selected == 0 ? "indented" : "runIn", (int) columns.value));
            }
        });
        present_over (dialog, view, parent);
        kind.grab_focus ();
    }

    /** Cross-reference to a heading, bookmark, figure, table or equation. */
    public void cross_reference (DocumentView view, Gtk.Widget parent) {
        string[] types = { "heading", "bookmark", "figure", "table", "equation" };
        var to = new Gtk.DropDown.from_strings ({ _("Heading"), _("Bookmark"), _("Figure"), _("Table"), _("Equation") });
        var names = new Gtk.StringList (null);
        var target = new Gtk.DropDown (names, null) { enable_search = true,
            expression = new Gtk.PropertyExpression (typeof (Gtk.StringObject), null, "string") };
        ulong listed = to.notify["selected"].connect (() => list_targets.begin (view, types[to.selected], names));
        list_targets.begin (view, types[0], names);
        string[] shows = { "text", "page", "number", "aboveBelow" };
        var show = new Gtk.DropDown.from_strings ({ _("Text"), _("Page Number"), _("Number"), _("Above/Below") });
        var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
        box.append (labelled (_("Reference type"), to));
        box.append (labelled (_("Target"), target));
        box.append (labelled (_("Insert reference to"), show));
        var dialog = build (_("Cross-reference"), null, _("Insert"), box, "go-jump");
        dialog.response.connect ((response) => {
            var chosen = target.selected_item as Gtk.StringObject;
            to.disconnect (listed);
            if (response == "ok" && chosen != null) {
                view.run.begin ("insert.crossReference", "{\"to\":\"%s\",\"target\":%s,\"show\":\"%s\"}".printf (
                    types[to.selected],
                    Json.to_string (new Json.Node.alloc ().init_string (chosen.string), false),
                    shows[show.selected]));
            }
        });
        present_over (dialog, view, parent);
        to.grab_focus ();
    }

    private async void list_targets (DocumentView view, string type, Gtk.StringList names) {
        var result = yield view.run ("insert.crossReference", "{\"to\":\"%s\"}".printf (type), false);
        string[] found = {};
        if (result.ok && result.result != null) {
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (result.result);
                foreach (var node in parser.get_root ().get_array ().get_elements ()) {
                    found += node.get_string ();
                }
            } catch (Error e) {
                debug ("bad targets: %s", e.message);
            }
        }
        names.splice (0, names.get_n_items (), found);
    }

    private WordArtStyle[] word_art_styles () {
        return {
            new WordArtStyle ("solid", _("Solid")) { fill = "#1f4e9c" },
            new WordArtStyle ("outlined", _("Outlined")) { fill = "#ffffff", outline = "#1f4e9c", outline_width = 1.5 },
            new WordArtStyle ("hollow", _("Hollow")) { fill = "#ffffff", outline = "#444444", outline_width = 1 },
            new WordArtStyle ("gradient", _("Gradient")) { fill = "#64baff", fill2 = "#12246b" },
            new WordArtStyle ("shadowed", _("Shadowed")) { fill = "#2f3a4f", shadow = "#9aa0a8" },
            new WordArtStyle ("glowing", _("Glowing")) { fill = "#f5c211", outline = "#f9a825", outline_width = 0.75 },
            new WordArtStyle ("reflected", _("Reflected")) { fill = "#1a2f6b", shadow = "#c4cbd8" },
            new WordArtStyle ("sunset", _("Sunset")) { fill = "#ffc107", fill2 = "#c2185b" }
        };
    }

    private WordArtTransform[] word_art_warps () {
        return {
            new WordArtTransform ("textArchUp", _("Arch Up")),
            new WordArtTransform ("textArchDown", _("Arch Down")),
            new WordArtTransform ("textCircle", _("Circle")),
            new WordArtTransform ("textWave1", _("Wave")),
            new WordArtTransform ("textSlantUp", _("Slant Up")),
            new WordArtTransform ("textSlantDown", _("Slant Down")),
            new WordArtTransform ("textInflate", _("Inflate")),
            new WordArtTransform ("textDeflate", _("Deflate")),
            new WordArtTransform ("textChevron", _("Chevron")),
            new WordArtTransform ("textTriangle", _("Triangle"))
        };
    }

    /** Insert › WordArt: the shared gallery, with WordCraft's text effects and text warps. */
    public void word_art (DocumentView view, Gtk.Widget parent) {
        WordArtDialog.choose (parent, _("Insert WordArt"), word_art_styles (), word_art_warps (), _("Your text here"), (text, style, transform) => {
            var b = new Json.Builder ();
            b.begin_object ();
            b.set_member_name ("text").add_string_value (text);
            b.set_member_name ("style").add_string_value (style);
            if (transform != null) {
                b.set_member_name ("transform").add_string_value (transform);
            }
            b.end_object ();
            view.run.begin ("insert.wordArt", Json.to_string (b.get_root (), false));
        });
    }

    /** Format WordArt: a new style or text warp for the selected WordArt (or the text box the caret is in). */
    public void format_word_art (DocumentView view, Gtk.Widget parent) {
        WordArtDialog.choose (parent, _("Format WordArt"), word_art_styles (), word_art_warps (), "", (text, style, transform) => {
            if (style != null) {
                view.run.begin ("wordArt.style", "{\"style\":\"%s\"}".printf (style));
            }
            if (transform != null) {
                view.run.begin ("wordArt.transform", "{\"preset\":\"%s\"}".printf (transform));
            }
        }, true, false, _("Apply"));
    }
}
