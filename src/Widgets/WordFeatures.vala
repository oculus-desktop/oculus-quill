/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Table styles, paragraph borders, dates, drop caps, cover pages, picture cropping, embedded files and the
// person's own templates: each gathers parameters and hands an engine command to the document view.
using OculusCraft;

namespace Quill.WordFeatures {
    private string json (Json.Builder b) {
        return Json.to_string (b.get_root (), false);
    }

    private Json.Node? parsed (string? text) {
        try {
            return text == null ? null : Json.from_string (text);
        } catch (Error e) {
            return null;
        }
    }

    private Gtk.DropDown choices (string[] names, uint selected = 0) {
        return new Gtk.DropDown.from_strings (names) { selected = selected };
    }

    private Gtk.Box column () {
        return new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
    }

    private OculusCraft.AlertDialog show (DocumentView view, Gtk.Widget parent, string heading, string confirm,
                                          Gtk.Widget body) {
        InsertDialogs.enter_confirms (body);
        var dialog = new OculusCraft.AlertDialog (heading, null) { extra_child = body, icon_name = "document-edit" };
        dialog.add_response ("cancel", _("Cancel"));
        dialog.add_response ("ok", confirm);
        dialog.set_response_appearance ("ok", OculusCraft.Appearance.SUGGESTED);
        dialog.default_response = "ok";
        dialog.close_response = "cancel";
        InsertDialogs.present_over (dialog, view, parent);
        return dialog;
    }

    /** Table Style: the style and which parts of the table it sets apart. */
    public async void table_style (DocumentView view, Gtk.Widget parent) {
        var info = yield view.run ("quill.tableInfo", null, false);
        var listed = yield view.run ("styles.list", null, false);
        var table = parsed (info.result);
        var styles = parsed (listed.result);
        if (!info.ok || table == null || styles == null) {
            return;
        }
        string[] ids = {};
        string[] names = {};
        uint current = 0;
        var chosen = table.get_object ().get_string_member_with_default ("style", "");
        foreach (var node in styles.get_array ().get_elements ()) {
            var style = node.get_object ();
            if (style.get_string_member ("kind") != "table") {
                continue;
            }
            if (style.get_string_member ("id") == chosen) {
                current = ids.length;
            }
            ids += style.get_string_member ("id");
            names += style.get_string_member ("name");
        }
        var style_choice = choices (names, current);
        var body = column ();
        body.append (InsertDialogs.labelled (_("Style"), style_choice));
        var look = table.get_object ().get_object_member ("look");
        string[] keys = { "headerRow", "totalRow", "bandedRows", "firstColumn", "lastColumn", "bandedColumns" };
        string[] labels = { _("Header row"), _("Total row"), _("Banded rows"), _("First column"), _("Last column"),
                            _("Banded columns") };
        Gtk.CheckButton[] checks = {};
        for (int i = 0; i < keys.length; i++) {
            var check = new Gtk.CheckButton.with_label (labels[i]) { active = look.get_boolean_member (keys[i]) };
            checks += check;
            body.append (check);
        }
        var dialog = show (view, parent, _("Table Style"), _("Apply"), body);
        dialog.response.connect ((response) => {
            if (response != "ok") {
                return;
            }
            var b = new Json.Builder ();
            b.begin_object ();
            for (int i = 0; i < keys.length; i++) {
                b.set_member_name (keys[i]).add_boolean_value (checks[i].active);
            }
            b.end_object ();
            var look_params = json (b);
            if (ids.length > 0) {
                var s = new Json.Builder ();
                s.begin_object ().set_member_name ("style").add_string_value (ids[style_choice.selected]).end_object ();
                view.run.begin ("table.style", json (s));
            }
            view.run.begin ("table.look", look_params);
        });
    }

    /** Sort Table: by which column, which way, and whether the first row stays put. */
    public void sort_table (DocumentView view, Gtk.Widget parent) {
        var column_number = new Gtk.SpinButton.with_range (1, 63, 1) { value = 1, activates_default = true };
        var order = choices ({ _("Ascending"), _("Descending") });
        var header = new Gtk.CheckButton.with_label (_("The first row is a header")) { active = true };
        var body = column ();
        body.append (InsertDialogs.labelled (_("Sort by column"), column_number));
        body.append (InsertDialogs.labelled (_("Order"), order));
        body.append (header);
        var dialog = show (view, parent, _("Sort Table"), _("Sort"), body);
        dialog.response.connect ((response) => {
            if (response == "ok") {
                view.run.begin ("table.sort", "{\"column\":%d,\"descending\":%s,\"header\":%s}".printf (
                    (int) column_number.value - 1, (order.selected == 1).to_string (), header.active.to_string ()));
            }
        });
    }

    /** Borders and Shading for the paragraphs at the selection. */
    public void borders (DocumentView view, Gtk.Widget parent) {
        string[] kinds = { "none", "all", "outside", "top", "bottom", "left", "right" };
        var kind = choices ({ _("No borders"), _("All borders"), _("Outside"), _("Top"), _("Bottom"), _("Left"),
                              _("Right") }, 2);
        string[] lines = { "single", "double", "dotted", "dashed", "thick" };
        var line = choices ({ _("Single"), _("Double"), _("Dotted"), _("Dashed"), _("Thick") });
        var width = new Gtk.SpinButton.with_range (0.25, 6, 0.25) { value = 0.75, digits = 2 };
        var colour = new Gtk.ColorDialogButton (new Gtk.ColorDialog () { with_alpha = false }) {
            rgba = rgba ("#000000")
        };
        var shade = new Gtk.CheckButton.with_label (_("Shade the paragraph"));
        var fill = new Gtk.ColorDialogButton (new Gtk.ColorDialog () { with_alpha = false }) {
            rgba = rgba ("#d9e2f3"), sensitive = false
        };
        shade.toggled.connect (() => fill.sensitive = shade.active);
        var clear = new Gtk.CheckButton.with_label (_("Remove shading"));
        clear.toggled.connect (() => shade.sensitive = !clear.active);
        var body = column ();
        body.append (InsertDialogs.labelled (_("Borders"), kind));
        body.append (InsertDialogs.labelled (_("Line"), line));
        body.append (InsertDialogs.labelled (_("Width in points"), width));
        body.append (InsertDialogs.labelled (_("Line colour"), colour));
        body.append (shade);
        body.append (InsertDialogs.labelled (_("Shading colour"), fill));
        body.append (clear);
        var dialog = show (view, parent, _("Borders and Shading"), _("Apply"), body);
        dialog.response.connect ((response) => {
            if (response != "ok") {
                return;
            }
            var b = new Json.Builder ();
            b.begin_object ().set_member_name ("kind").add_string_value (kinds[kind.selected])
                .set_member_name ("style").add_string_value (lines[line.selected])
                .set_member_name ("width").add_double_value (width.value)
                .set_member_name ("color").add_string_value (OculusCraft.FormatControls.hex (colour.get_rgba ())).end_object ();
            view.run.begin ("para.borders", json (b));
            if (clear.active) {
                view.run.begin ("para.shading", "{\"color\":null,\"paragraph\":true}");
            } else if (shade.active) {
                view.run.begin ("para.shading", "{\"color\":\"%s\",\"paragraph\":true}".printf (
                    OculusCraft.FormatControls.hex (fill.get_rgba ())));
            }
        });
    }

    private Gdk.RGBA rgba (string spec) {
        var colour = Gdk.RGBA ();
        colour.parse (spec);
        return colour;
    }

    /** Date and Time, written as chosen, optionally kept up to date. */
    public void date_time (DocumentView view, Gtk.Widget parent) {
        string[] formats = { "M/d/yyyy", "MMMM d, yyyy", "d MMMM yyyy", "yyyy-MM-dd", "dddd, MMMM d, yyyy", "h:mm am/pm",
                             "HH:mm" };
        var now = new DateTime.now_local ();
        var shown = new string[] {
            now.format ("%-m/%-d/%Y"), now.format ("%B %-d, %Y"), now.format ("%-d %B %Y"), now.format ("%Y-%m-%d"),
            now.format ("%A, %B %-d, %Y"), now.format ("%-l:%M %P"), now.format ("%H:%M")
        };
        var format = choices (shown);
        var update = new Gtk.CheckButton.with_label (_("Update automatically"));
        var body = column ();
        body.append (InsertDialogs.labelled (_("Format"), format));
        body.append (update);
        var dialog = show (view, parent, _("Date and Time"), _("Insert"), body);
        dialog.response.connect ((response) => {
            if (response == "ok") {
                view.run.begin ("insert.dateTime", "{\"format\":\"%s\",\"update\":%s}".printf (
                    formats[format.selected], update.active.to_string ()));
            }
        });
    }

    /** Drop Cap for the paragraph at the caret. */
    public void drop_cap (DocumentView view, Gtk.Widget parent) {
        string[] positions = { "dropped", "margin", "none" };
        var position = choices ({ _("Dropped"), _("In the margin"), _("None") });
        var lines = new Gtk.SpinButton.with_range (1, 10, 1) { value = 3, activates_default = true };
        var distance = new Gtk.SpinButton.with_range (0, 72, 1) { value = 0, activates_default = true };
        var body = column ();
        body.append (InsertDialogs.labelled (_("Position"), position));
        body.append (InsertDialogs.labelled (_("Lines to drop"), lines));
        body.append (InsertDialogs.labelled (_("Distance from the text in points"), distance));
        var dialog = show (view, parent, _("Drop Cap"), _("Apply"), body);
        dialog.response.connect ((response) => {
            if (response == "ok") {
                view.run.begin ("insert.dropCap", "{\"position\":\"%s\",\"lines\":%d,\"distance\":%d}".printf (
                    positions[position.selected], (int) lines.value, (int) distance.value));
            }
        });
    }

    /** Cover Page with a title, subtitle and author. */
    public void cover_page (DocumentView view, Gtk.Widget parent) {
        var title = new Gtk.Entry () { activates_default = true };
        var subtitle = new Gtk.Entry () { activates_default = true };
        var author = new Gtk.Entry () { activates_default = true, text = Environment.get_real_name () };
        var body = column ();
        body.append (InsertDialogs.labelled (_("Title"), title));
        body.append (InsertDialogs.labelled (_("Subtitle"), subtitle));
        body.append (InsertDialogs.labelled (_("Author"), author));
        var dialog = show (view, parent, _("Cover Page"), _("Insert"), body);
        dialog.response.connect ((response) => {
            if (response == "ok") {
                var b = new Json.Builder ();
                b.begin_object ().set_member_name ("title").add_string_value (title.text)
                    .set_member_name ("subtitle").add_string_value (subtitle.text)
                    .set_member_name ("author").add_string_value (author.text).end_object ();
                view.run.begin ("insert.coverPage", json (b));
            }
        });
        title.grab_focus ();
    }

    /** Crop the selected picture: how much to take off each side, as a percentage. */
    public async void crop (DocumentView view, Gtk.Widget parent) {
        var current = parsed ((yield view.run ("quill.pictureCrop", null, false)).result);
        string[] keys = { "left", "top", "right", "bottom" };
        string[] labels = { _("Left (%)"), _("Top (%)"), _("Right (%)"), _("Bottom (%)") };
        Gtk.SpinButton[] sides = {};
        var body = column ();
        for (int i = 0; i < keys.length; i++) {
            var side = new Gtk.SpinButton.with_range (0, 90, 1) { activates_default = true };
            if (current != null) {
                side.value = Math.round (current.get_object ().get_double_member (keys[i]) * 100);
            }
            sides += side;
            body.append (InsertDialogs.labelled (labels[i], side));
        }
        var dialog = show (view, parent, _("Crop Picture"), _("Crop"), body);
        dialog.response.connect ((response) => {
            if (response != "ok") {
                return;
            }
            var b = new Json.Builder ();
            b.begin_object ();
            for (int i = 0; i < keys.length; i++) {
                b.set_member_name (keys[i]).add_double_value (sides[i].value / 100.0);
            }
            b.end_object ();
            view.run.begin ("picture.crop", json (b));
        });
    }

    /** The name of the file the selected object holds, or null when it holds none. */
    public async string? embedded_name (DocumentView view) {
        var result = yield view.run ("object.saveEmbedded", null, false);
        var node = parsed (result.result);
        return result.ok && node != null ? node.get_object ().get_string_member_with_default ("name", "") : null;
    }

    /** Writes the selected object's file to `path`; false with the engine's reason when it cannot. */
    public async bool save_embedded_to (DocumentView view, string path, out string? why) {
        var b = new Json.Builder ();
        b.begin_object ().set_member_name ("path").add_string_value (path).end_object ();
        var result = yield view.run ("object.saveEmbedded", json (b), false);
        why = result.error;
        return result.ok;
    }

    /** Save the embedded file where the person says, or (`open`) open a copy in its own app. */
    public async void embedded (DocumentView view, Gtk.Window parent, bool open) {
        var name = yield embedded_name (view);
        if (name == null) {
            return;
        }
        // The name comes from the document: only its last part is used
        name = Path.get_basename (name);
        try {
            string path;
            if (open) {
                var folder = DirUtils.make_tmp ("quill-embedded-XXXXXX");
                path = Path.build_filename (folder, name);
            } else {
                var chooser = new Gtk.FileDialog () { title = _("Save Embedded File"), initial_name = name };
                var file = yield chooser.save (parent, null);
                path = file.get_path ();
            }
            string? why;
            if (!(yield save_embedded_to (view, path, out why))) {
                problem (parent, why);
                return;
            }
            if (open) {
                // Which app opens a file out of a document is the person's to say
                var launcher = new Gtk.FileLauncher (File.new_for_path (path)) { always_ask = true };
                yield launcher.launch (parent, null);
            }
        } catch (Error e) {
            if (!(e is Gtk.DialogError.DISMISSED)) {
                problem (parent, e.message);
            }
        }
    }

    private void problem (Gtk.Window parent, string? why) {
        var dialog = new OculusCraft.AlertDialog (_("Couldn’t open the embedded file"), why);
        dialog.add_response ("ok", _("OK"));
        dialog.present (parent);
    }

    /** Where the person's own templates are kept. */
    public string templates_folder () {
        return Path.build_filename (Environment.get_user_data_dir (), "quill", "templates");
    }

    /** The person's templates, as `engine` lists them: names and paths, in step. */
    public async void list_templates (Engine.Session session, out string[] names, out string[] paths) {
        string[] found_names = {};
        string[] found_paths = {};
        names = {};
        paths = {};
        if (!FileUtils.test (templates_folder (), FileTest.IS_DIR)) {
            return;
        }
        var b = new Json.Builder ();
        b.begin_object ().set_member_name ("dir").add_string_value (templates_folder ()).end_object ();
        var result = yield session.execute ("file.listTemplates", json (b));
        var node = parsed (result.result);
        if (!result.ok || node == null) {
            return;
        }
        foreach (var item in node.get_object ().get_array_member ("templates").get_elements ()) {
            found_names += item.get_object ().get_string_member ("label");
            found_paths += item.get_object ().get_string_member ("path");
        }
        names = found_names;
        paths = found_paths;
    }

    /** Save as Template: under a name, among the person's templates. */
    public void save_template (DocumentView view, Gtk.Widget parent, string suggested) {
        var name = new Gtk.Entry () { activates_default = true, text = suggested };
        var body = column ();
        body.append (InsertDialogs.labelled (_("Template name"), name));
        var dialog = show (view, parent, _("Save as Template"), _("Save"), body);
        dialog.response.connect ((response) => {
            var given = name.text.strip ().replace ("/", "-");
            if (response != "ok" || given == "" || given.has_prefix (".")) {
                return;
            }
            DirUtils.create_with_parents (templates_folder (), 0700);
            var b = new Json.Builder ();
            b.begin_object ().set_member_name ("path")
                .add_string_value (Path.build_filename (templates_folder (), given)).end_object ();
            view.run.begin ("file.saveTemplate", json (b), false);
        });
        name.grab_focus ();
    }
}
