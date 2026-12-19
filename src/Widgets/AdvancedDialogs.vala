/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Dialogs for the less common parts of a document: content controls, the source list and tables
// of authorities, version history, password encryption, envelopes and labels, and merge rules.
// Each gathers parameters and hands an engine command to the document view.
using OculusCraft;

namespace Quill.AdvancedDialogs {
    private Json.Object? parse_object (string? text) {
        if (text == null || text == "") {
            return null;
        }
        try {
            var parser = new Json.Parser ();
            parser.load_from_data (text);
            var root = parser.get_root ();
            return root != null && root.get_node_type () == Json.NodeType.OBJECT ? root.get_object () : null;
        } catch (Error e) {
            return null;
        }
    }

    private Json.Array? parse_array (string? text) {
        if (text == null || text == "") {
            return null;
        }
        try {
            var parser = new Json.Parser ();
            parser.load_from_data (text);
            var root = parser.get_root ();
            return root != null && root.get_node_type () == Json.NodeType.ARRAY ? root.get_array () : null;
        } catch (Error e) {
            return null;
        }
    }

    private async bool run_reporting (DocumentView view, Gtk.Widget parent, string command, string? params) {
        var result = yield view.run (command, params);
        if (!result.ok) {
            var failed = new OculusCraft.AlertDialog (_("That didn’t work"), result.error ?? _("Unknown error"));
            failed.add_response ("close", _("Close"));
            failed.present (parent);
        }
        return result.ok;
    }

    private string object_of (string[] keys, string?[] values) {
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

    private delegate void Reload ();

    // --- Content controls ------------------------------------------------------------------

    private const string[] CONTROL_COMMANDS = {
        "developer.richText", "developer.plainText", "developer.checkBox", "developer.dropDown",
        "developer.comboBox", "developer.datePicker", "developer.picture", "developer.repeatingSection"
    };

    /** Content Control: a form field of one of the usual kinds, at the caret. */
    public void content_control (DocumentView view, Gtk.Widget parent) {
        var kind = new Gtk.DropDown.from_strings ({
            _("Rich Text"), _("Plain Text"), _("Check Box"), _("Drop-Down List"),
            _("Combo Box"), _("Date Picker"), _("Picture"), _("Repeating Section")
        });
        kind.update_property (Gtk.AccessibleProperty.LABEL, _("Kind of content control"), -1);
        var title = new Gtk.Entry () { hexpand = true, activates_default = true };
        title.update_property (Gtk.AccessibleProperty.LABEL, _("Title"), -1);
        var tag = new Gtk.Entry () { hexpand = true, activates_default = true };
        tag.update_property (Gtk.AccessibleProperty.LABEL, _("Tag"), -1);
        var items = new Gtk.Entry () {
            hexpand = true,
            placeholder_text = _("Choices, separated by commas")
        };
        items.update_property (Gtk.AccessibleProperty.LABEL, _("Choices"), -1);
        kind.notify["selected"].connect (() => items.sensitive = kind.selected == 3 || kind.selected == 4);
        items.sensitive = false;

        var form = new Form ();
        form.row (_("Kind:"), kind);
        form.row (_("Title:"), title);
        form.row (_("Tag:"), tag);
        form.row (_("Choices:"), items);

        var dialog = new Panel (_("Content Control"), form, 420, _("Insert"));
        dialog.applied.connect (() => {
            var b = new Json.Builder ();
            b.begin_object ();
            if (title.text.strip () != "") {
                b.set_member_name ("title").add_string_value (title.text.strip ());
            }
            if (tag.text.strip () != "") {
                b.set_member_name ("tag").add_string_value (tag.text.strip ());
            }
            if ((kind.selected == 3 || kind.selected == 4) && items.text.strip () != "") {
                b.set_member_name ("items").begin_array ();
                foreach (var item in items.text.split (",")) {
                    if (item.strip () != "") {
                        b.add_string_value (item.strip ());
                    }
                }
                b.end_array ();
            }
            b.end_object ();
            run_reporting.begin (view, parent, CONTROL_COMMANDS[kind.selected], Json.to_string (b.get_root (), false));
        });
        dialog.show_over (parent);
        form.child_focus (Gtk.DirectionType.TAB_FORWARD);
    }

    // --- Sources and authorities -----------------------------------------------------------

    /** Manage Sources: the document's list of sources, with add and remove. */
    public async void manage_sources (DocumentView view, Gtk.Widget parent) {
        var result = yield view.run ("references.sources", null, false);
        var list = new Gtk.ListBox () { selection_mode = Gtk.SelectionMode.NONE };
        list.add_css_class ("rich-list");
        list.update_property (Gtk.AccessibleProperty.LABEL, _("Sources"), -1);
        var scroller = new Gtk.ScrolledWindow () {
            child = list,
            min_content_height = 160,
            min_content_width = 420,
            hscrollbar_policy = Gtk.PolicyType.NEVER
        };
        var empty = new Gtk.Label (_("No sources yet. Add one to cite it.")) { margin_top = 12, margin_bottom = 12 };
        empty.add_css_class ("dim-label");

        var stack = new Gtk.Stack ();
        stack.add_named (scroller, "list");
        stack.add_named (empty, "empty");

        var panel_holder = new Gtk.Box (Gtk.Orientation.VERTICAL, 6);
        panel_holder.append (stack);
        var add = new Gtk.Button.with_label (_("Add Source…")) { halign = Gtk.Align.START };
        panel_holder.append (add);

        var panel = new Panel (_("Manage Sources"), panel_holder, 460);

        Reload reload = null;
        void load (Json.Array? sources) {
            Gtk.Widget? child;
            while ((child = list.get_first_child ()) != null) {
                list.remove (child);
            }
            if (sources == null || sources.get_length () == 0) {
                stack.visible_child_name = "empty";
                return;
            }
            stack.visible_child_name = "list";
            foreach (var node in sources.get_elements ()) {
                var o = node.get_object ();
                var tag = o.get_string_member_with_default ("tag", "");
                var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
                var text = new Gtk.Label ("%s — %s".printf (
                    o.get_string_member_with_default ("author", _("Unknown author")),
                    o.get_string_member_with_default ("title", _("Untitled")))) {
                    hexpand = true,
                    halign = Gtk.Align.START,
                    ellipsize = Pango.EllipsizeMode.END
                };
                var remove = new Gtk.Button.from_icon_name ("edit-delete-symbolic") {
                    tooltip_text = _("Remove Source"),
                    valign = Gtk.Align.CENTER
                };
                remove.add_css_class ("flat");
                remove.update_property (Gtk.AccessibleProperty.LABEL, _("Remove %s").printf (tag), -1);
                remove.clicked.connect (() => {
                    view.run.begin ("references.sources", object_of ({ "remove" }, { tag }), false, (obj, res) => {
                        var done = view.run.end (res);
                        reload ();
                    });
                });
                row.append (text);
                row.append (remove);
                list.append (row);
            }
        }
        reload = () => {
            view.run.begin ("references.sources", null, false, (o, r) => {
                var again = view.run.end (r);
                load (again.ok ? parse_array (again.result) : null);
            });
        };
        load (result.ok ? parse_array (result.result) : null);

        add.clicked.connect (() => add_source (view, panel, () => reload ()));
        panel.show_over (parent);
    }

    private void add_source (DocumentView view, Gtk.Widget parent, Reload done) {
        var kind = new Gtk.DropDown.from_strings ({ _("Book"), _("Journal Article"), _("Website"), _("Report"), _("Other") });
        var author = new Gtk.Entry () { placeholder_text = _("Last, First"), hexpand = true };
        var title = new Gtk.Entry () { hexpand = true };
        var year = new Gtk.Entry ();
        var publisher = new Gtk.Entry ();
        var url = new Gtk.Entry ();
        kind.update_property (Gtk.AccessibleProperty.LABEL, _("Type"), -1);
        author.update_property (Gtk.AccessibleProperty.LABEL, _("Author"), -1);
        title.update_property (Gtk.AccessibleProperty.LABEL, _("Title"), -1);
        year.update_property (Gtk.AccessibleProperty.LABEL, _("Year"), -1);
        publisher.update_property (Gtk.AccessibleProperty.LABEL, _("Publisher"), -1);
        url.update_property (Gtk.AccessibleProperty.LABEL, _("Web Address"), -1);
        var form = new Form ();
        form.row (_("Type:"), kind);
        form.row (_("Author:"), author);
        form.row (_("Title:"), title);
        form.row (_("Year:"), year);
        form.row (_("Publisher:"), publisher);
        form.row (_("Web address:"), url);
        string[] kinds = { "book", "article", "website", "report", "other" };
        var panel = new Panel (_("Add Source"), form, 420, _("Add"));
        panel.applied.connect (() => {
            if (author.text.strip () == "" && title.text.strip () == "") {
                return;
            }
            var b = new Json.Builder ();
            b.begin_object ().set_member_name ("add").begin_object ()
                .set_member_name ("kind").add_string_value (kinds[kind.selected])
                .set_member_name ("author").add_string_value (author.text.strip ())
                .set_member_name ("title").add_string_value (title.text.strip ())
                .set_member_name ("year").add_string_value (year.text.strip ())
                .set_member_name ("publisher").add_string_value (publisher.text.strip ())
                .set_member_name ("url").add_string_value (url.text.strip ())
                .end_object ().end_object ();
            view.run.begin ("references.sources", Json.to_string (b.get_root (), false), false, (obj, res) => {
                view.run.end (res);
                done ();
            });
        });
        panel.show_over (parent);
        form.child_focus (Gtk.DirectionType.TAB_FORWARD);
    }

    /** Mark Citation: flags the selected legal citation (or one typed here) for the table of authorities. */
    public void mark_authority (DocumentView view, Gtk.Widget parent) {
        var entry = new Gtk.Entry () {
            hexpand = true,
            placeholder_text = _("Uses the selected text when empty"),
            activates_default = true
        };
        entry.update_property (Gtk.AccessibleProperty.LABEL, _("Citation"), -1);
        var form = new Form ();
        form.row (_("Citation:"), entry);
        var dialog = new Panel (_("Mark Citation"), form, 420, _("Mark"));
        dialog.applied.connect (() => {
            run_reporting.begin (view, parent, "references.markCitation",
                entry.text.strip () != "" ? object_of ({ "entry" }, { entry.text.strip () }) : null);
        });
        dialog.show_over (parent);
        form.child_focus (Gtk.DirectionType.TAB_FORWARD);
    }

    // --- Version history -------------------------------------------------------------------

    /** Where the saved versions of the document at `path` are kept. */
    public string versions_directory (string path) {
        return Path.build_filename (Environment.get_user_data_dir (), "quill", "versions",
                                    Checksum.compute_for_string (ChecksumType.SHA256, path));
    }

    private class Version : Object {
        public string file;
        public string name;
        public int64 time;
    }

    private GenericArray<Version> list_versions (string directory) {
        var found = new GenericArray<Version> ();
        try {
            var dir = Dir.open (directory);
            string? entry;
            while ((entry = dir.read_name ()) != null) {
                var space = entry.index_of_char (' ');
                if (space < 1 || !entry.has_suffix (".docx")) {
                    continue;
                }
                found.add (new Version () {
                    file = Path.build_filename (directory, entry),
                    name = entry.substring (space + 1, entry.length - space - 6),
                    time = int64.parse (entry.substring (0, space))
                });
            }
        } catch (FileError e) {
            debug ("no versions: %s", e.message);
        }
        found.sort ((a, b) => a.time > b.time ? -1 : (a.time < b.time ? 1 : 0));
        return found;
    }

    /** Keeps a copy of the document as it is now, without changing where it is saved. */
    public async bool save_version (DocumentView view, string name) {
        var path = view.edit_state.path;
        if (path == null) {
            return false;
        }
        var directory = versions_directory (path);
        if (DirUtils.create_with_parents (directory, 0700) != 0) {
            return false;
        }
        var file = Path.build_filename (directory, "%lld %s.docx".printf (
            get_real_time () / 1000, name.replace ("/", "-")));
        var b = new Json.Builder ();
        b.begin_object ().set_member_name ("path").add_string_value (file)
            .set_member_name ("copy").add_boolean_value (true).end_object ();
        var result = yield view.run ("file.saveAs", Json.to_string (b.get_root (), false), false);
        return result.ok;
    }

    /** Version History: copies kept beside the app's data; one can be opened in a new window. */
    public async void version_history (DocumentView view, Gtk.Widget parent) {
        var path = view.edit_state.path;
        var list = new Gtk.ListBox () { selection_mode = Gtk.SelectionMode.SINGLE };
        list.add_css_class ("rich-list");
        list.update_property (Gtk.AccessibleProperty.LABEL, _("Versions"), -1);
        var versions = new GenericArray<Version> ();
        void fill () {
            Gtk.Widget? child;
            while ((child = list.get_first_child ()) != null) {
                list.remove (child);
            }
            versions = path != null ? list_versions (versions_directory (path)) : new GenericArray<Version> ();
            if (versions.length == 0) {
                var none = new Gtk.Label (path != null ? _("No saved versions yet.")
                                                       : _("Save the document first to keep versions of it.")) {
                    margin_top = 24, margin_bottom = 24
                };
                none.add_css_class ("dim-label");
                list.append (new Gtk.ListBoxRow () { child = none, selectable = false, activatable = false });
                return;
            }
            for (int i = 0; i < versions.length; i++) {
                var row = new Gtk.Box (Gtk.Orientation.VERTICAL, 2) { margin_top = 4, margin_bottom = 4 };
                row.append (new Gtk.Label (versions[i].name) { halign = Gtk.Align.START });
                var when = new Gtk.Label (new DateTime.from_unix_local (versions[i].time / 1000).format ("%x %X")) {
                    halign = Gtk.Align.START
                };
                when.add_css_class ("dim-label");
                row.append (when);
                list.append (row);
            }
        }
        fill ();

        var scroller = new Gtk.ScrolledWindow () {
            child = list,
            min_content_height = 160,
            min_content_width = 420,
            hscrollbar_policy = Gtk.PolicyType.NEVER
        };
        var label = new Gtk.Entry () { hexpand = true, placeholder_text = _("Optional") };
        label.update_property (Gtk.AccessibleProperty.LABEL, _("Version name"), -1);
        var save = new Gtk.Button.with_label (_("Save Version")) { sensitive = path != null };
        var save_row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
        save_row.append (new Gtk.Label (_("New version:")) { mnemonic_widget = label });
        save_row.append (label);
        save_row.append (save);

        var body = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
        body.append (scroller);
        body.append (save_row);

        var panel = new Panel (_("Version History"), body, 460, _("Open"));
        save.clicked.connect (() => {
            var name = label.text.strip () != "" ? label.text.strip () : _("Version");
            save_version.begin (view, name, (obj, res) => {
                if (save_version.end (res)) {
                    fill ();
                    label.text = "";
                }
            });
        });
        var window = parent as MainWindow;
        panel.applied.connect (() => {
            var row = list.get_selected_row ();
            if (window != null && row != null && row.get_index () < versions.length) {
                var version = versions[row.get_index ()];
                window.open_version (File.new_for_path (version.file), _("%s (earlier version)").printf (version.name));
            }
        });
        panel.show_over (parent);
    }

    // --- Encryption ------------------------------------------------------------------------

    /** Encrypt with Password: Word and OpenDocument files are saved encrypted; an empty one removes it. */
    public void encrypt (DocumentView view, Gtk.Widget parent) {
        var password = new Gtk.PasswordEntry () { show_peek_icon = true, hexpand = true, activates_default = true };
        password.update_property (Gtk.AccessibleProperty.LABEL, _("Password"), -1);
        var again = new Gtk.PasswordEntry () { show_peek_icon = true, hexpand = true, activates_default = true };
        again.update_property (Gtk.AccessibleProperty.LABEL, _("Password again"), -1);
        var mismatch = new Gtk.Label (_("The passwords don’t match.")) { halign = Gtk.Align.START, visible = false };
        mismatch.add_css_class ("error");
        var note = new Gtk.Label (_("Anyone opening this document will need the password. If you lose it, the document can’t be recovered. Leave both fields empty to remove encryption.")) {
            wrap = true,
            xalign = 0,
            max_width_chars = 44
        };
        note.add_css_class ("dim-label");

        var form = new Form ();
        form.row (_("Password:"), password);
        form.row (_("Repeat:"), again);
        form.attach (note, 0, 99, 2, 1);
        form.attach (mismatch, 0, 100, 2, 1);

        var dialog = new Panel (_("Encrypt with Password"), form, 420, _("Encrypt"));
        dialog.applied.connect (() => {
            if (password.text != again.text) {
                // Reopen with the explanation: the panel closes itself on apply.
                var failed = new OculusCraft.AlertDialog (_("The passwords don’t match"), _("Type the same password twice."));
                failed.add_response ("close", _("Close"));
                failed.present (parent);
                return;
            }
            var b = new Json.Builder ();
            b.begin_object ().set_member_name ("password").add_string_value (password.text).end_object ();
            var protecting = password.text != "";
            run_reporting.begin (view, parent, "file.encrypt", Json.to_string (b.get_root (), false), (obj, res) => {
                // A recovery copy written before there was a password is readable: drop it, and the
                // next autosave writes an encrypted one.
                if (run_reporting.end (res) && protecting) {
                    ((MainWindow) parent).forget_recovery_copy ();
                }
            });
        });
        dialog.show_over (parent);
        form.child_focus (Gtk.DirectionType.TAB_FORWARD);
    }

    // --- Envelopes, labels, merge rules ----------------------------------------------------

    private const string[] ENVELOPE_SIZES = { "Envelope #10", "#9", "Monarch", "DL", "C4", "C5", "C6", "B5" };

    /** Envelopes: delivery and return address, added to this document as a page of its own. */
    public void envelopes (DocumentView view, Gtk.Widget parent) {
        var delivery = new Gtk.TextView () { wrap_mode = Gtk.WrapMode.WORD, height_request = 70, accepts_tab = false };
        delivery.update_property (Gtk.AccessibleProperty.LABEL, _("Delivery address"), -1);
        var sender = new Gtk.TextView () { wrap_mode = Gtk.WrapMode.WORD, height_request = 70, accepts_tab = false };
        sender.update_property (Gtk.AccessibleProperty.LABEL, _("Return address"), -1);
        var size = new Gtk.DropDown.from_strings ({ _("#10"), _("#9"), _("Monarch"), _("DL"), _("C4"), _("C5"), _("C6"), _("B5") });
        size.update_property (Gtk.AccessibleProperty.LABEL, _("Envelope size"), -1);
        Gtk.Widget frame (Gtk.TextView t) {
            return new Gtk.ScrolledWindow () {
                child = t, min_content_width = 280, min_content_height = 72, hscrollbar_policy = Gtk.PolicyType.NEVER, has_frame = true
            };
        }
        var form = new Form ();
        form.row (_("Delivery address:"), frame (delivery));
        form.row (_("Return address:"), frame (sender));
        form.row (_("Size:"), size);

        var dialog = new Panel (_("Envelopes"), form, 460, _("Add to Document"));
        dialog.applied.connect (() => {
            var b = new Json.Builder ();
            b.begin_object ();
            b.set_member_name ("delivery").add_string_value (delivery.buffer.text);
            if (sender.buffer.text.strip () != "") {
                b.set_member_name ("return").add_string_value (sender.buffer.text);
            }
            b.set_member_name ("size").add_string_value (size.selected == 0 ? ENVELOPE_SIZES[0] : ENVELOPE_SIZES[size.selected]);
            b.set_member_name ("add").add_boolean_value (true);
            b.end_object ();
            run_reporting.begin (view, parent, "mailings.envelopes", Json.to_string (b.get_root (), false));
        });
        dialog.show_over (parent);
        form.child_focus (Gtk.DirectionType.TAB_FORWARD);
    }

    private const string[] LABEL_PRODUCTS = {
        "letter-3x10", "letter-2x10", "letter-2x7", "letter-2x5", "letter-4x20",
        "a4-3x7", "a4-2x7", "a4-3x8", "a4-2x4"
    };

    /** Labels: a sheet of address labels. This replaces the document with the sheet, so it asks first. */
    public void labels (DocumentView view, Gtk.Widget parent) {
        var text = new Gtk.TextView () { wrap_mode = Gtk.WrapMode.WORD, height_request = 90, accepts_tab = false };
        text.update_property (Gtk.AccessibleProperty.LABEL, _("Label text"), -1);
        var product = new Gtk.DropDown.from_strings ({
            _("Letter, 3 × 10 (30 per sheet)"), _("Letter, 2 × 10 (20 per sheet)"), _("Letter, 2 × 7 (14 per sheet)"),
            _("Letter, 2 × 5 (10 per sheet)"), _("Letter, 4 × 20 (80 per sheet)"), _("A4, 3 × 7 (21 per sheet)"),
            _("A4, 2 × 7 (14 per sheet)"), _("A4, 3 × 8 (24 per sheet)"), _("A4, 2 × 4 (8 per sheet)")
        });
        product.update_property (Gtk.AccessibleProperty.LABEL, _("Label sheet"), -1);
        var frame = new Gtk.ScrolledWindow () {
            child = text, min_content_width = 280, min_content_height = 90, hscrollbar_policy = Gtk.PolicyType.NEVER, has_frame = true
        };
        var note = new Gtk.Label (_("This makes a new sheet of labels in place of the current document. Save your work first.")) {
            wrap = true, xalign = 0, max_width_chars = 44
        };
        note.add_css_class ("dim-label");
        var form = new Form ();
        form.row (_("Address:"), frame);
        form.row (_("Sheet:"), product);
        form.attach (note, 0, 99, 2, 1);

        var dialog = new Panel (_("Labels"), form, 460, _("Create Labels"));
        dialog.applied.connect (() => {
            var b = new Json.Builder ();
            b.begin_object ()
                .set_member_name ("text").add_string_value (text.buffer.text)
                .set_member_name ("product").add_string_value (LABEL_PRODUCTS[product.selected])
                .end_object ();
            run_reporting.begin (view, parent, "mailings.labels", Json.to_string (b.get_root (), false));
        });
        dialog.show_over (parent);
        form.child_focus (Gtk.DirectionType.TAB_FORWARD);
    }

    /** Rules: If…Then…Else, Skip Record If, Next Record and similar merge fields. */
    public void merge_rule (DocumentView view, Gtk.Widget parent) {
        string[] rules = { "IF", "SKIPIF", "NEXTIF", "NEXT", "MERGEREC" };
        var rule = new Gtk.DropDown.from_strings ({
            _("If… Then… Else…"), _("Skip Record If…"), _("Next Record If…"), _("Next Record"), _("Merge Record #")
        });
        rule.update_property (Gtk.AccessibleProperty.LABEL, _("Rule"), -1);
        var field = new Gtk.Entry () { hexpand = true, placeholder_text = _("Field name") };
        var value = new Gtk.Entry () { hexpand = true, placeholder_text = _("Compare to") };
        var then = new Gtk.Entry () { hexpand = true, placeholder_text = _("Insert this text") };
        var otherwise = new Gtk.Entry () { hexpand = true, placeholder_text = _("Otherwise insert this text") };
        field.update_property (Gtk.AccessibleProperty.LABEL, _("Field name"), -1);
        value.update_property (Gtk.AccessibleProperty.LABEL, _("Compare to"), -1);
        then.update_property (Gtk.AccessibleProperty.LABEL, _("Then text"), -1);
        otherwise.update_property (Gtk.AccessibleProperty.LABEL, _("Else text"), -1);
        void sync () {
            var s = rule.selected;
            field.sensitive = s <= 2;
            value.sensitive = s <= 2;
            then.sensitive = s == 0;
            otherwise.sensitive = s == 0;
        }
        rule.notify["selected"].connect (() => sync ());
        sync ();

        var form = new Form ();
        form.row (_("Rule:"), rule);
        form.row (_("Field:"), field);
        form.row (_("Equal to:"), value);
        form.row (_("Then:"), then);
        form.row (_("Otherwise:"), otherwise);
        var dialog = new Panel (_("Merge Rule"), form, 440, _("Insert"));
        dialog.applied.connect (() => {
            run_reporting.begin (view, parent, "mailings.rules", object_of (
                { "rule", "field", "value", "then", "else" },
                { rules[rule.selected], field.text.strip (), value.text, then.text, otherwise.text }));
        });
        dialog.show_over (parent);
        form.child_focus (Gtk.DirectionType.TAB_FORWARD);
    }
}
