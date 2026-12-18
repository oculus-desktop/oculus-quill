/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

public class Quill.MainWindow : OculusCraft.AppWindow {
    private Engine.Session session;
    public DocumentView document_view { get; private set; }
    private NavigationPane navigation_pane;
    private ReadAloud read_aloud;
    private Adw.OverlaySplitView split_view;
    private Gtk.Paned document_paned;
    internal MirrorPane? mirror = null;
    private SimpleAction format_object_action;
    // Header bar buttons use the full-colour 24px icons, as the other Oculus apps do.
    private static Gtk.Button toolbar_button (string icon, string action, string label) {
        var button = new Gtk.Button () {
            child = new Gtk.Image.from_icon_name (icon) { icon_size = Gtk.IconSize.LARGE },
            tooltip_markup = OculusCraft.Application.accel_tooltip (action, label),
            action_name = action
        };
        button.update_property (Gtk.AccessibleProperty.LABEL, label, -1);
        return button;
    }

    private bool reading = false;
    private bool focused = false;

    // The formatting bar has no place in focus mode or when only reading.
    internal void show_comments_tab () {
        split_view.show_sidebar = true;
        navigation_pane.show_comments ();
        navigation_pane.refresh_now ();
    }

    private void update_format_bar () {
        document_view.set_format_bar_visible (!focused && !reading);
    }
    private Gtk.HeaderBar header;
    private Gtk.Stack stack;
    private Adw.ToastOverlay toast_overlay;
    private Gtk.Label title_label;
    private bool opening = false;
    private string document_name = "";
    private Gtk.Button undo_button;
    private Gtk.Button redo_button;
    private Gtk.Button save_button;
    private SimpleAction undo_action;
    private SimpleAction redo_action;
    private Gtk.Button zoom_percent;
    private Menu recent_section;
    private SimpleAction save_action;
    private SimpleAction save_as_action;
    private SimpleAction export_action;
    private bool close_confirmed = false;
    private string recovery_id = Application.recovery.new_id ();
    private uint autosave_source = 0;
    private uint64 autosaved_revision = 0;
    private OculusCraft.Recovery.Entry? pending_recovery = null;
    private string? recovered_name = null;
    private string? lossy_confirmed_path = null;
    private bool busy_saving = false;

    /** Extensions the engine can write. Anything else (a legacy .doc, say) is saved under a new name. */
    private const string[] OPENABLE = { "docx", "docm", "dotx", "dotm", "doc", "odt", "ott", "rtf", "md", "markdown", "txt", "html", "htm" };
    private const string[] SAVE_FORMATS = { "docx", "odt", "rtf", "md", "txt", "html" };
    private const string[] SAVE_FORMAT_NAMES = { "Word Document (.docx)", "OpenDocument Text (.odt)", "Rich Text (.rtf)", "Markdown (.md)", "Plain Text (.txt)", "HTML (.html)" };
    private const string[] WRITABLE = { "docx", "docm", "dotx", "dotm", "odt", "ott", "rtf", "md", "markdown", "txt", "html", "htm" };

    public MainWindow (Gtk.Application app) {
        Object (application: app, title: _("Quill"));
    }

    construct {
        session = new Engine.Session ();
        document_view = new DocumentView (session);
        document_view.run.begin ("quill.setUserDictionary", user_dictionary_params (), false);
        autosave_source = Timeout.add_seconds (30, () => {
            autosave.begin ();
            return Source.CONTINUE;
        });

        default_width = Application.settings.get_int ("window-width");
        default_height = Application.settings.get_int ("window-height");
        if (Application.settings.get_boolean ("window-maximized")) {
            maximize ();
        }

        add_zoom_actions ();

        var new_button = toolbar_button ("document-new", "win.new", _("New Document"));
        var open_button = toolbar_button ("document-open", "win.open", _("Open…"));
        save_button = toolbar_button ("document-save", "win.save", _("Save"));

        undo_button = toolbar_button ("edit-undo", "win.undo", _("Undo"));
        redo_button = toolbar_button ("edit-redo", "win.redo", _("Redo"));
        var history = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
        history.add_css_class ("linked");
        history.append (undo_button);
        history.append (redo_button);

        var menu_button = new Gtk.MenuButton () {
            child = new Gtk.Image.from_icon_name ("open-menu") { icon_size = Gtk.IconSize.LARGE },
            popover = build_menu (),
            tooltip_text = _("Main Menu"),
            primary = true
        };

        var find_button = new Gtk.Button.from_icon_name ("edit-find-symbolic") {
            tooltip_markup = OculusCraft.Application.accel_tooltip ("win.find", _("Find…")),
            action_name = "win.find"
        };

        title_label = new Gtk.Label (_("Quill")) {
            ellipsize = Pango.EllipsizeMode.END,
            single_line_mode = true
        };
        title_label.add_css_class ("title");

        header = new Gtk.HeaderBar () {
            title_widget = title_label
        };
        header.add_css_class (Granite.STYLE_CLASS_FLAT);
        header.pack_start (new_button);
        header.pack_start (open_button);
        header.pack_start (save_button);
        header.pack_start (history);
        header.pack_end (menu_button);
        header.pack_end (find_button);
        set_titlebar (header);

        var welcome = new Granite.Placeholder (_("Write Something")) {
            description = _("Start a new document or open an existing one. Quill works with DOCX, ODT, RTF, Markdown and plain text."),
            icon = new ThemedIcon ("com.oculusdesktop.quill")
        };
        var welcome_new = welcome.append_button (
            new ThemedIcon ("document-new"),
            _("New Document"),
            _("Start with a blank page")
        );
        welcome_new.clicked.connect (() => on_new ());
        var welcome_open = welcome.append_button (
            new ThemedIcon ("document-open"),
            _("Open a Document…"),
            _("Choose a file from your computer")
        );
        welcome_open.clicked.connect (on_open);
        var welcome_template = welcome.append_button (
            new ThemedIcon ("document-new"),
            _("New from Template…"),
            _("Start from a letter, résumé or report")
        );
        welcome_template.clicked.connect (() => on_new_from_template.begin ());

        document_view.edit_state_changed.connect (on_edit_state_changed);

        stack = new Gtk.Stack ();
        // The placeholder's natural height is large; scrolling lets the window shrink below it.
        stack.add_named (new Gtk.ScrolledWindow () {
            child = welcome,
            hscrollbar_policy = Gtk.PolicyType.NEVER
        }, "welcome");
        // The editing view, with room for a second view of the same document beside or below it.
        document_paned = new Gtk.Paned (Gtk.Orientation.VERTICAL) {
            start_child = document_view,
            resize_start_child = true,
            resize_end_child = true,
            shrink_start_child = false,
            shrink_end_child = false,
            wide_handle = true
        };
        stack.add_named (document_paned, "document");

        // Documents dropped on the window open, as if chosen in Open.
        var file_drop = new Gtk.DropTarget (typeof (Gdk.FileList), Gdk.DragAction.COPY);
        file_drop.drop.connect ((value, x, y) => {
            var list = (Gdk.FileList) value.get_boxed ();
            var files = list != null ? list.get_files () : null;
            if (files == null || files.data == null) {
                return false;
            }
            var dropped = files.data;
            var name = (dropped.get_basename () ?? "").down ();
            foreach (var extension in new string[] { ".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp", ".tif", ".tiff" }) {
                if (name.has_suffix (extension) && document_view.page_count > 0) {
                    document_view.insert_picture_file.begin (dropped);
                    return true;
                }
            }
            open_file (dropped);
            return true;
        });
        stack.add_controller (file_drop);

        navigation_pane = new NavigationPane (document_view);
        split_view = new Adw.OverlaySplitView () {
            content = stack,
            sidebar = navigation_pane,
            show_sidebar = false,
            sidebar_width_fraction = 0.25,
            min_sidebar_width = 200,
            max_sidebar_width = 360
        };
        split_view.notify["show-sidebar"].connect (() => {
            if (split_view.show_sidebar) {
                navigation_pane.refresh_now ();
            }
        });
        toast_overlay = new Adw.ToastOverlay () {
            child = split_view
        };
        child = toast_overlay;

        close_request.connect (() => {
            if (!close_confirmed && has_unsaved_changes ()) {
                confirm_close.begin ();
                return true;
            }
            if (autosave_source != 0) {
                Source.remove (autosave_source);
                autosave_source = 0;
            }
            Application.recovery.discard (recovery_id);
            Application.settings.set_boolean ("window-maximized", maximized);
            if (!maximized) {
                Application.settings.set_int ("window-width", default_width);
                Application.settings.set_int ("window-height", default_height);
            }
            return false;
        });
    }

    private void add_zoom_actions () {
        var zoom_in = new SimpleAction ("zoom-in", null);
        zoom_in.activate.connect (() => document_view.zoom_in ());
        add_action (zoom_in);

        var zoom_out = new SimpleAction ("zoom-out", null);
        zoom_out.activate.connect (() => document_view.zoom_out ());
        add_action (zoom_out);

        var zoom_reset = new SimpleAction ("zoom-reset", null);
        zoom_reset.activate.connect (() => document_view.zoom_reset ());
        add_action (zoom_reset);

        var zoom_fit = new SimpleAction ("zoom-fit-width", null);
        zoom_fit.activate.connect (() => document_view.zoom_fit_width ());
        add_action (zoom_fit);

        save_action = new SimpleAction ("save", null);
        save_action.activate.connect (() => save.begin ());
        add_action (save_action);

        save_as_action = new SimpleAction ("save-as", null);
        save_as_action.activate.connect (() => save_as.begin ());
        add_action (save_as_action);

        var print_action = new SimpleAction ("print", null);
        print_action.activate.connect (() => print_document.begin ());
        add_action (print_action);
        export_action = new SimpleAction ("export-pdf", null);
        export_action.activate.connect (() => export_pdf.begin ());
        add_action (export_action);
        save_action.set_enabled (false);
        save_as_action.set_enabled (false);
        export_action.set_enabled (false);

        var about = new SimpleAction ("about", null);
        about.activate.connect (show_about);
        add_action (about);

        var open = new SimpleAction ("open", null);
        open.activate.connect (on_open);
        add_action (open);

        var open_recent = new SimpleAction ("open-recent", VariantType.STRING);
        open_recent.activate.connect ((parameter) => open_file (File.new_for_uri (parameter.get_string ())));
        add_action (open_recent);

        // Undo and Redo belong to the document, unless a text field (the find bar) has focus.
        undo_action = new SimpleAction ("undo", null);
        undo_action.activate.connect (() => {
            if (!forward_to_editable ("text.undo")) document_view.undo ();
        });
        add_action (undo_action);
        redo_action = new SimpleAction ("redo", null);
        redo_action.activate.connect (() => {
            if (!forward_to_editable ("text.redo")) document_view.redo ();
        });
        add_action (redo_action);
        undo_action.set_enabled (false);
        redo_action.set_enabled (false);

        var find = new SimpleAction ("find", null);
        find.activate.connect (() => document_view.show_find ());
        add_action (find);
        var find_next = new SimpleAction ("find-next", null);
        find_next.activate.connect (() => document_view.find_next (true));
        add_action (find_next);
        var find_previous = new SimpleAction ("find-previous", null);
        find_previous.activate.connect (() => document_view.find_next (false));
        add_action (find_previous);

        // Insert menu.
        var insert_link = new SimpleAction ("insert-link", null);
        insert_link.activate.connect (() => InsertDialogs.link (document_view, this));
        add_action (insert_link);
        var insert_table = new SimpleAction ("insert-table", null);
        insert_table.activate.connect (() => InsertDialogs.table (document_view, this));
        add_action (insert_table);
        var insert_bookmark = new SimpleAction ("insert-bookmark", null);
        insert_bookmark.activate.connect (() => InsertDialogs.bookmark (document_view, this));
        add_action (insert_bookmark);
        var insert_equation = new SimpleAction ("insert-equation", null);
        insert_equation.activate.connect (() => InsertDialogs.equation (document_view, this));
        add_action (insert_equation);
        var insert_text_box = new SimpleAction ("insert-text-box", null);
        insert_text_box.activate.connect (() => InsertDialogs.text_box (document_view, this));
        add_action (insert_text_box);
        var insert_shape = new SimpleAction ("insert-shape", null);
        insert_shape.activate.connect (() => InsertDialogs.shape (document_view, this));
        add_action (insert_shape);
        var insert_word_art = new SimpleAction ("insert-word-art", null);
        insert_word_art.activate.connect (() => InsertDialogs.word_art (document_view, this));
        add_action (insert_word_art);
        var format_word_art = new SimpleAction ("format-word-art", null);
        format_word_art.activate.connect (() => InsertDialogs.format_word_art (document_view, this));
        add_action (format_word_art);
        var insert_chart = new SimpleAction ("insert-chart", null);
        insert_chart.activate.connect (() => InsertDialogs.chart (document_view, this));
        add_action (insert_chart);
        var insert_symbol = new SimpleAction ("insert-symbol", null);
        insert_symbol.activate.connect (() => InsertDialogs.symbol (document_view, this));
        add_action (insert_symbol);
        var insert_picture = new SimpleAction ("insert-picture", null);
        insert_picture.activate.connect (() => InsertDialogs.picture.begin (document_view, this));
        add_action (insert_picture);
        var insert_header = new SimpleAction ("insert-header", null);
        insert_header.activate.connect (() => InsertDialogs.page_text (document_view, this, true));
        add_action (insert_header);
        var insert_footer = new SimpleAction ("insert-footer", null);
        insert_footer.activate.connect (() => InsertDialogs.page_text (document_view, this, false));
        add_action (insert_footer);
        var page_break = new SimpleAction ("insert-page-break", null);
        page_break.activate.connect (() => document_view.run.begin ("insert.pageBreak"));
        add_action (page_break);
        var page_number = new SimpleAction ("insert-page-number", null);
        page_number.activate.connect (() =>
            document_view.run.begin ("insert.pageNumber", "{\"position\":\"bottom\",\"align\":\"center\"}"));
        add_action (page_number);

        var replace = new SimpleAction ("replace", null);
        replace.activate.connect (() => document_view.show_find (true));
        add_action (replace);
        var page_setup = new SimpleAction ("page-setup", null);
        page_setup.activate.connect (() => PageDialogs.page_setup.begin (document_view, this));
        add_action (page_setup);
        add_view_actions ();
        format_object_action = new SimpleAction ("format-object", null);
        format_object_action.set_enabled (false);
        format_object_action.activate.connect (() => ObjectDialogs.format_object (document_view, this));
        add_action (format_object_action);
        var manage_styles = new SimpleAction ("manage-styles", null);
        manage_styles.activate.connect (() => StylesDialog.manage.begin (document_view, this));
        add_action (manage_styles);
        var word_count = new SimpleAction ("word-count", null);
        word_count.activate.connect (() => PageDialogs.word_count.begin (document_view, this));
        add_action (word_count);
        var navigation = new SimpleAction.stateful ("navigation", null, new Variant.boolean (false));
        navigation.change_state.connect ((value) => {
            split_view.show_sidebar = value.get_boolean ();
            navigation.set_state (value);
        });
        add_action (navigation);
        var ruler = new SimpleAction.stateful ("ruler", null, new Variant.boolean (Application.settings.get_boolean ("show-ruler")));
        ruler.change_state.connect ((value) => {
            ruler.set_state (value);
            Application.settings.set_boolean ("show-ruler", value.get_boolean ());
            document_view.set_ruler_visible (value.get_boolean ());
        });
        add_action (ruler);
        document_view.set_ruler_visible (Application.settings.get_boolean ("show-ruler"));
        var marks = new SimpleAction.stateful ("paragraph-marks", null, new Variant.boolean (false));
        marks.change_state.connect ((value) => {
            marks.set_state (value);
            document_view.run.begin ("view.marks", "{\"value\":%s}".printf (value.get_boolean () ? "true" : "false"), false);
        });
        add_action (marks);
        var track = new SimpleAction.stateful ("track-changes", null, new Variant.boolean (false));
        track.change_state.connect ((value) => {
            track.set_state (value);
            document_view.run.begin ("review.trackChanges",
                "{\"value\":%s}".printf (value.get_boolean () ? "true" : "false"), false);
        });
        add_action (track);
        var proofing = new SimpleAction.stateful ("check-spelling", null, new Variant.boolean (true));
        proofing.change_state.connect ((value) => {
            proofing.set_state (value);
            document_view.run.begin ("review.proofing",
                "{\"value\":%s}".printf (value.get_boolean () ? "true" : "false"), false);
        });
        add_action (proofing);
        add_review_action ("accept-change", "review.accept");
        add_review_action ("reject-change", "review.reject");
        add_review_action ("accept-all", "review.acceptAll");
        add_review_action ("reject-all", "review.rejectAll");
        add_review_action ("next-change", "review.nextChange");
        add_review_action ("previous-change", "review.previousChange");
        add_review_action ("next-comment", "review.nextComment");
        add_review_action ("previous-comment", "review.previousComment");
        var new_comment = new SimpleAction ("new-comment", null);
        new_comment.activate.connect (show_new_comment);
        add_action (new_comment);
        var view_mode = new SimpleAction.stateful ("view-mode", VariantType.STRING, new Variant.string ("print"));
        view_mode.change_state.connect ((value) => {
            var mode = value.get_string ();
            string[] known = { "print", "web", "draft", "outline", "read" };
            string[] commands = { "view.printLayout", "view.webLayout", "view.draft", "view.outline", "view.readMode" };
            for (int i = 0; i < known.length; i++) {
                if (known[i] == mode) {
                    view_mode.set_state (value);
                    reading = mode == "read";
                    update_format_bar ();
                    document_view.run.begin (commands[i], null, false);
                }
            }
        });
        add_action (view_mode);
        var focus_mode = new SimpleAction.stateful ("focus-mode", null, new Variant.boolean (false));
        focus_mode.change_state.connect ((value) => {
            focus_mode.set_state (value);
            header.visible = !value.get_boolean ();
            focused = value.get_boolean ();
            update_format_bar ();
            fullscreened = value.get_boolean ();
        });
        add_action (focus_mode);
        var full_screen = new SimpleAction ("full-screen", null);
        full_screen.activate.connect (() => { fullscreened = !fullscreened; });
        add_action (full_screen);
        var design = new SimpleAction ("design", null);
        design.activate.connect (() => DesignDialog.show.begin (document_view, this));
        add_action (design);
        var content_control = new SimpleAction ("content-control", null);
        content_control.activate.connect (() => AdvancedDialogs.content_control (document_view, this));
        add_action (content_control);
        var manage_sources = new SimpleAction ("manage-sources", null);
        manage_sources.activate.connect (() => AdvancedDialogs.manage_sources.begin (document_view, this));
        add_action (manage_sources);
        var mark_authority = new SimpleAction ("mark-authority", null);
        mark_authority.activate.connect (() => AdvancedDialogs.mark_authority (document_view, this));
        add_action (mark_authority);
        var insert_authorities = new SimpleAction ("insert-authorities", null);
        insert_authorities.activate.connect (() => document_view.run.begin ("references.tableOfAuthorities"));
        add_action (insert_authorities);
        var update_authorities = new SimpleAction ("update-authorities", null);
        update_authorities.activate.connect (() => document_view.run.begin ("references.updateAuthorities"));
        add_action (update_authorities);
        var version_history = new SimpleAction ("version-history", null);
        version_history.activate.connect (() => AdvancedDialogs.version_history.begin (document_view, this));
        add_action (version_history);
        var encrypt = new SimpleAction ("encrypt", null);
        encrypt.activate.connect (() => AdvancedDialogs.encrypt (document_view, this));
        add_action (encrypt);
        var envelopes = new SimpleAction ("envelopes", null);
        envelopes.activate.connect (() => AdvancedDialogs.envelopes (document_view, this));
        add_action (envelopes);
        var labels = new SimpleAction ("labels", null);
        labels.activate.connect (() => AdvancedDialogs.labels (document_view, this));
        add_action (labels);
        var merge_rule = new SimpleAction ("merge-rule", null);
        merge_rule.activate.connect (() => AdvancedDialogs.merge_rule (document_view, this));
        add_action (merge_rule);
        var citation = new SimpleAction ("insert-citation", null);
        citation.activate.connect (() => InsertDialogs.citation.begin (document_view, this));
        add_action (citation);
        var bibliography = new SimpleAction ("insert-bibliography", null);
        bibliography.activate.connect (() => document_view.run.begin ("references.bibliography"));
        add_action (bibliography);
        var mark_entry = new SimpleAction ("mark-entry", null);
        mark_entry.activate.connect (() => InsertDialogs.index_entry (document_view, this));
        add_action (mark_entry);
        var insert_index = new SimpleAction ("insert-index", null);
        insert_index.activate.connect (() => InsertDialogs.index (document_view, this));
        add_action (insert_index);
        add_review_action ("update-index", "references.updateIndex");
        var cross_ref = new SimpleAction ("cross-reference", null);
        cross_ref.activate.connect (() => InsertDialogs.cross_reference (document_view, this));
        add_action (cross_ref);
        var figures = new SimpleAction ("table-of-figures", null);
        figures.activate.connect (() => document_view.run.begin ("references.tableOfFigures", "{\"label\":\"Figure\"}"));
        add_action (figures);
        var restrict_action = new SimpleAction ("restrict-editing", null);
        restrict_action.activate.connect (() => ReviewDialogs.restrict_editing (document_view, this));
        add_action (restrict_action);
        var compare_action = new SimpleAction ("compare", null);
        compare_action.activate.connect (() => ReviewDialogs.compare.begin (document_view, this, false));
        add_action (compare_action);
        var combine_action = new SimpleAction ("combine", null);
        combine_action.activate.connect (() => ReviewDialogs.compare.begin (document_view, this, true));
        add_action (combine_action);
        var table_properties = new SimpleAction ("table-properties", null);
        table_properties.activate.connect (() => ObjectDialogs.table_properties.begin (document_view, this));
        add_action (table_properties);

        var accessibility_action = new SimpleAction ("check-accessibility", null);
        accessibility_action.activate.connect (() => ReviewDialogs.accessibility.begin (document_view, this));
        add_action (accessibility_action);
        var inspect_action = new SimpleAction ("inspect-document", null);
        inspect_action.activate.connect (() => ReviewDialogs.inspect.begin (document_view, this));
        add_action (inspect_action);
        var mail_merge = new SimpleAction ("mail-merge", null);
        mail_merge.activate.connect (() => {
            navigation_pane.show_merge ();
            split_view.show_sidebar = true;
        });
        add_action (mail_merge);
        read_aloud = new ReadAloud (document_view);
        read_aloud.problem.connect ((message) => toast_overlay.add_toast (new Adw.Toast (message)));
        var read_toggle = new SimpleAction ("read-aloud", null);
        read_toggle.activate.connect (() => read_aloud.toggle.begin ());
        add_action (read_toggle);
        var read_stop = new SimpleAction ("read-aloud-stop", null);
        read_stop.activate.connect (() => read_aloud.stop.begin ());
        add_action (read_stop);
        var read_next = new SimpleAction ("read-aloud-next", null);
        read_next.activate.connect (() => read_aloud.skip.begin (true));
        add_action (read_next);
        var read_previous = new SimpleAction ("read-aloud-previous", null);
        read_previous.activate.connect (() => read_aloud.skip.begin (false));
        add_action (read_previous);
        var read_speed = new SimpleAction ("read-aloud-speed", VariantType.STRING);
        read_speed.activate.connect ((value) => read_aloud.set_speed.begin (double.parse (value.get_string ())));
        add_action (read_speed);
        var footnote = new SimpleAction ("insert-footnote", null);
        footnote.activate.connect (() => InsertDialogs.note (document_view, this, false));
        add_action (footnote);
        var endnote = new SimpleAction ("insert-endnote", null);
        endnote.activate.connect (() => InsertDialogs.note (document_view, this, true));
        add_action (endnote);
        var toc = new SimpleAction ("insert-toc", null);
        toc.activate.connect (() => InsertDialogs.table_of_contents (document_view, this));
        add_action (toc);
        var caption = new SimpleAction ("insert-caption", null);
        caption.activate.connect (() => InsertDialogs.caption (document_view, this));
        add_action (caption);
        add_review_action ("update-toc", "references.updateToc");
        add_review_action ("remove-toc", "references.removeToc");
        add_review_action ("update-fields", "references.updateFields");
        add_review_action ("next-footnote", "references.nextFootnote");
        var goto_page = new SimpleAction ("goto-page", null);
        goto_page.activate.connect (show_goto_page);
        add_action (goto_page);

        var bold = new SimpleAction ("bold", null);
        bold.activate.connect (() => { if (!in_editable ()) document_view.toggle_bold (); });
        add_action (bold);
        var italic = new SimpleAction ("italic", null);
        italic.activate.connect (() => { if (!in_editable ()) document_view.toggle_italic (); });
        add_action (italic);
        var underline = new SimpleAction ("underline", null);
        underline.activate.connect (() => { if (!in_editable ()) document_view.toggle_underline (); });
        add_action (underline);

        // Paragraph formatting shortcuts; each is the engine command of the same name.
        add_engine_action ("align-left", "para.alignLeft");
        add_engine_action ("align-center", "para.alignCenter");
        add_engine_action ("align-right", "para.alignRight");
        add_engine_action ("align-justify", "para.justify");
        add_engine_action ("bullets", "para.bullets");
        add_engine_action ("numbering", "para.numbering");
        add_engine_action ("indent", "para.indent");
        add_engine_action ("outdent", "para.outdent");

        var preferences = new SimpleAction ("preferences", null);
        preferences.activate.connect (show_preferences);
        add_action (preferences);
        var shortcuts = new SimpleAction ("shortcuts", null);
        shortcuts.activate.connect (show_shortcuts);
        add_action (shortcuts);

        var new_action = new SimpleAction ("new", null);
        new_action.activate.connect (() => on_new ());
        add_action (new_action);
        var from_template = new SimpleAction ("new-from-template", null);
        from_template.activate.connect (() => on_new_from_template.begin ());
        add_action (from_template);

        // Zoom is meaningless until a document is showing.
        var has_pages = false;
        document_view.state_changed.connect (() => {
            var now = document_view.page_count > 0;
            if (now != has_pages) {
                has_pages = now;
                zoom_in.set_enabled (now);
                zoom_out.set_enabled (now);
                zoom_reset.set_enabled (now);
                zoom_fit.set_enabled (now);
            }
        });
        zoom_in.set_enabled (false);
        zoom_out.set_enabled (false);
        zoom_reset.set_enabled (false);
        zoom_fit.set_enabled (false);
    }

    private static string user_dictionary_params () {
        var b = new Json.Builder ();
        b.begin_object ().set_member_name ("path").add_string_value (
            Path.build_filename (Environment.get_user_data_dir (), "quill", "custom-dictionary.txt")).end_object ();
        return Json.to_string (b.get_root (), false);
    }

    private string display_name () {
        return document_name != "" ? document_name : _("Untitled Document");
    }

    private void add_review_action (string name, string engine_command) {
        var action = new SimpleAction (name, null);
        action.activate.connect (() => document_view.run.begin (engine_command, null, true));
        add_action (action);
    }

    private void show_new_comment () {
        var text = new Gtk.Entry () { placeholder_text = _("Comment"), activates_default = true };
        text.update_property (Gtk.AccessibleProperty.LABEL, _("Comment"), -1);
        var dialog = new OculusCraft.AlertDialog (_("New Comment"), null) { extra_child = text, icon_name = "internet-chat" };
        dialog.add_response ("cancel", _("Cancel"));
        dialog.add_response ("add", _("Add"));
        dialog.set_response_appearance ("add", OculusCraft.Appearance.SUGGESTED);
        dialog.default_response = "add";
        dialog.close_response = "cancel";
        dialog.response.connect ((response) => {
            if (response == "add" && text.text.strip () != "") {
                var b = new Json.Builder ();
                b.begin_object ().set_member_name ("text").add_string_value (text.text.strip ()).end_object ();
                document_view.run.begin ("review.newComment", Json.to_string (b.get_root (), false), false);
            }
        });
        dialog.present (this);
        text.grab_focus ();
    }

    private void add_engine_action (string name, string engine_command) {
        var action = new SimpleAction (name, null);
        action.activate.connect (() => {
            if (!in_editable ()) {
                document_view.run.begin (engine_command, null, false);
            }
        });
        add_action (action);
    }

    private bool in_editable () {
        return focus_widget is Gtk.Editable;
    }

    /** Hands a text-field command to the focused entry; false if no entry has focus. */
    private bool forward_to_editable (string action) {
        if (!in_editable ()) {
            return false;
        }
        focus_widget.activate_action (action, null);
        return true;
    }

    private Gtk.Popover build_menu () {
        var menu = new Menu ();

        // Zoom is a row of linked buttons, built below and slotted in by id.
        var zoom_section = new Menu ();
        var zoom_item = new MenuItem (null, null);
        zoom_item.set_attribute ("custom", "s", "zoom");
        zoom_section.append_item (zoom_item);
        menu.append_section (null, zoom_section);

        var modes = new Menu ();
        var print_item = new MenuItem (_("Print Layout"), null);
        print_item.set_action_and_target_value ("win.view-mode", new Variant.string ("print"));
        modes.append_item (print_item);
        var web_item = new MenuItem (_("Web Layout"), null);
        web_item.set_action_and_target_value ("win.view-mode", new Variant.string ("web"));
        modes.append_item (web_item);
        var draft_item = new MenuItem (_("Draft"), null);
        draft_item.set_action_and_target_value ("win.view-mode", new Variant.string ("draft"));
        modes.append_item (draft_item);
        var outline_item = new MenuItem (_("Outline"), null);
        outline_item.set_action_and_target_value ("win.view-mode", new Variant.string ("outline"));
        modes.append_item (outline_item);
        var read_item = new MenuItem (_("Read Mode"), null);
        read_item.set_action_and_target_value ("win.view-mode", new Variant.string ("read"));
        modes.append_item (read_item);
        var modes_section = new Menu ();
        modes_section.append_submenu (_("View"), modes);
        modes_section.append (_("Focus Mode"), "win.focus-mode");
        modes_section.append (_("Full Screen"), "win.full-screen");
        menu.append_section (null, modes_section);

        var view_section = new Menu ();
        view_section.append (_("Navigation Pane"), "win.navigation");
        view_section.append (_("Split"), "win.split");
        view_section.append (_("View Side by Side"), "win.side-by-side");
        view_section.append (_("Synchronous Scrolling"), "win.sync-scroll");
        view_section.append (_("New Window"), "win.new-window");
        view_section.append (_("Show Ruler"), "win.ruler");
        view_section.append (_("Show Paragraph Marks"), "win.paragraph-marks");
        view_section.append (_("Page Setup…"), "win.page-setup");
        view_section.append (_("Design…"), "win.design");
        view_section.append (_("Manage Styles…"), "win.manage-styles");
        view_section.append (_("Format Object…"), "win.format-object");
        view_section.append (_("Mail Merge"), "win.mail-merge");
        view_section.append (_("Word Count"), "win.word-count");
        menu.append_section (null, view_section);

        var references_section = new Menu ();
        var references = new Menu ();
        references.append (_("Insert Footnote…"), "win.insert-footnote");
        references.append (_("Insert Endnote…"), "win.insert-endnote");
        references.append (_("Next Footnote"), "win.next-footnote");
        references.append (_("Insert Table of Contents…"), "win.insert-toc");
        references.append (_("Update Table of Contents"), "win.update-toc");
        references.append (_("Remove Table of Contents"), "win.remove-toc");
        references.append (_("Insert Caption…"), "win.insert-caption");
        references.append (_("Update Fields"), "win.update-fields");
        references.append (_("Insert Citation…"), "win.insert-citation");
        references.append (_("Manage Sources…"), "win.manage-sources");
        references.append (_("Mark Citation for Authorities…"), "win.mark-authority");
        references.append (_("Insert Table of Authorities"), "win.insert-authorities");
        references.append (_("Update Table of Authorities"), "win.update-authorities");
        references.append (_("Content Control…"), "win.content-control");
        references.append (_("Envelopes…"), "win.envelopes");
        references.append (_("Labels…"), "win.labels");
        references.append (_("Merge Rule…"), "win.merge-rule");
        references.append (_("Insert Bibliography"), "win.insert-bibliography");
        references.append (_("Mark Index Entry…"), "win.mark-entry");
        references.append (_("Insert Index…"), "win.insert-index");
        references.append (_("Update Index"), "win.update-index");
        references.append (_("Cross-reference…"), "win.cross-reference");
        references.append (_("Insert Table of Figures"), "win.table-of-figures");
        references_section.append_submenu (_("References"), references);
        menu.append_section (null, references_section);

        var review_section = new Menu ();
        var review = new Menu ();
        review.append (_("Track Changes"), "win.track-changes");
        review.append (_("Accept Change"), "win.accept-change");
        review.append (_("Reject Change"), "win.reject-change");
        review.append (_("Accept All Changes"), "win.accept-all");
        review.append (_("Reject All Changes"), "win.reject-all");
        review.append (_("Next Change"), "win.next-change");
        review.append (_("Previous Change"), "win.previous-change");
        review.append (_("New Comment…"), "win.new-comment");
        review.append (_("Next Comment"), "win.next-comment");
        review.append (_("Previous Comment"), "win.previous-comment");
        review.append (_("Check Spelling as You Type"), "win.check-spelling");
        var speech_menu = new Menu ();
        speech_menu.append (_("Read Aloud / Pause"), "win.read-aloud");
        speech_menu.append (_("Stop Reading"), "win.read-aloud-stop");
        speech_menu.append (_("Next Sentence"), "win.read-aloud-next");
        speech_menu.append (_("Previous Sentence"), "win.read-aloud-previous");
        var slow = new MenuItem (_("Slow"), null);
        slow.set_action_and_target_value ("win.read-aloud-speed", new Variant.string ("0.75"));
        speech_menu.append_item (slow);
        var normal = new MenuItem (_("Normal Speed"), null);
        normal.set_action_and_target_value ("win.read-aloud-speed", new Variant.string ("1.0"));
        speech_menu.append_item (normal);
        var fast = new MenuItem (_("Fast"), null);
        fast.set_action_and_target_value ("win.read-aloud-speed", new Variant.string ("1.5"));
        speech_menu.append_item (fast);
        review.append_submenu (_("Read Aloud"), speech_menu);
        review.append (_("Compare Documents…"), "win.compare");
        review.append (_("Combine Documents…"), "win.combine");
        review.append (_("Restrict Editing…"), "win.restrict-editing");
        review.append (_("Check Accessibility…"), "win.check-accessibility");
        review.append (_("Inspect Document…"), "win.inspect-document");
        review_section.append_submenu (_("Review"), review);
        menu.append_section (null, review_section);

        var file_section = new Menu ();
        file_section.append (_("New from Template…"), "win.new-from-template");
        file_section.append (_("Save As…"), "win.save-as");
        file_section.append (_("Export to PDF…"), "win.export-pdf");
        file_section.append (_("Print…"), "win.print");
        file_section.append (_("Version History…"), "win.version-history");
        file_section.append (_("Encrypt with Password…"), "win.encrypt");
        recent_section = new Menu ();
        file_section.append_submenu (_("Open Recent"), recent_section);
        menu.append_section (null, file_section);

        var app_section = new Menu ();
        app_section.append (_("Preferences"), "win.preferences");
        app_section.append (_("Keyboard Shortcuts"), "win.shortcuts");
        app_section.append (_("About Quill"), "win.about");
        menu.append_section (null, app_section);

        var zoom_out = new Gtk.Button.from_icon_name ("zoom-out-symbolic") {
            action_name = "win.zoom-out",
            tooltip_markup = OculusCraft.Application.accel_tooltip ("win.zoom-out", _("Zoom Out"))
        };
        zoom_percent = new Gtk.Button.with_label ("100%") {
            action_name = "win.zoom-reset",
            tooltip_markup = OculusCraft.Application.accel_tooltip ("win.zoom-reset", _("Reset Zoom"))
        };
        zoom_percent.add_css_class (Granite.CssClass.NUMERIC);
        var zoom_in = new Gtk.Button.from_icon_name ("zoom-in-symbolic") {
            action_name = "win.zoom-in",
            tooltip_markup = OculusCraft.Application.accel_tooltip ("win.zoom-in", _("Zoom In"))
        };
        var fit_width = new Gtk.Button.from_icon_name ("zoom-fit-best-symbolic") {
            action_name = "win.zoom-fit-width",
            tooltip_text = _("Fit Page Width")
        };
        zoom_out.update_property (Gtk.AccessibleProperty.LABEL, _("Zoom Out"), -1);
        zoom_in.update_property (Gtk.AccessibleProperty.LABEL, _("Zoom In"), -1);
        fit_width.update_property (Gtk.AccessibleProperty.LABEL, _("Fit Page Width"), -1);

        var zoom_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0) {
            homogeneous = false,
            margin_start = 12,
            margin_end = 12,
            margin_top = 6,
            margin_bottom = 6
        };
        zoom_box.add_css_class ("linked");
        zoom_percent.hexpand = true;
        zoom_box.append (zoom_out);
        zoom_box.append (zoom_percent);
        zoom_box.append (zoom_in);
        zoom_box.append (fit_width);

        var popover = new Gtk.PopoverMenu.from_model (menu);
        popover.add_child (zoom_box, "zoom");
        popover.notify["visible"].connect (() => {
            if (popover.visible) {
                refresh_recent ();
            }
        });
        document_view.state_changed.connect (() => {
            zoom_percent.label = "%d%%".printf ((int) Math.round (document_view.zoom * 100));
        });
        return popover;
    }

    /** The newest few documents Quill opened or saved, from the desktop's recent files. */
    private void refresh_recent () {
        recent_section.remove_all ();
        var manager = Gtk.RecentManager.get_default ();
        var items = manager.get_items ();
        items.sort ((a, b) => b.get_modified ().compare (a.get_modified ()));
        var shown = 0;
        foreach (var item in items) {
            if (!item.has_application (Environment.get_application_name () ?? "Quill") || !item.exists ()) {
                continue;
            }
            var menu_item = new MenuItem (item.get_display_name (), null);
            menu_item.set_action_and_target_value ("win.open-recent", new Variant.string (item.get_uri ()));
            recent_section.append_item (menu_item);
            if (++shown >= 6) {
                break;
            }
        }
        if (shown == 0) {
            var none = new MenuItem (_("No Recent Documents"), "win.none");
            recent_section.append_item (none);
        }
    }

    private void remember (string path) {
        Gtk.RecentManager.get_default ().add_item (File.new_for_path (path).get_uri ());
    }

    /** True while the window shows the welcome screen and nothing is loading. */
    public override bool is_blank {
        get { return document_view.page_count == 0 && !opening && stack.visible_child_name == "welcome"; }
    }

    /** One document per window: a window that already has one opens the new document in another. */
    private void on_new (string? template = null) {
        if (is_blank) {
            start_new (template);
            return;
        }
        var window = new MainWindow (application);
        window.start_new (template);
        window.present ();
    }

    /** File › New from Template…: pick a starting point, then open it as New does. */
    private async void on_new_from_template () {
        if (opening) {
            return;
        }
        var chooser = new OculusCraft.TemplateChooser () {
            title = _("New from Template"),
            accept_label = _("Create"),
            icon_name = "x-office-document"
        };
        // Each preview is the template's first page, rendered by the engine on a session of its own.
        chooser.add ("blank", _("Blank Document"), _("An empty page"), yield make_preview (null));
        chooser.add ("letter", _("Letter"), _("A formal letter with sender, date and recipient"),
                     yield make_preview ("letter"));
        chooser.add ("resume", _("Résumé"), _("A one-page résumé with headings for experience and education"),
                     yield make_preview ("resume"));
        chooser.add ("report", _("Report"), _("A report with a title, headings and a table of contents"),
                     yield make_preview ("report"));
        chooser.add ("sample", _("Sample Document"), _("A tour of the formatting Quill offers"),
                     yield make_preview ("sample"));
        var template = yield chooser.choose (this);
        if (template != null) {
            on_new (template == "blank" ? null : template);
        }
    }

    /** The first page of a new document made from `template` (null: blank) as a small picture; null on failure. */
    private async Gtk.Widget? make_preview (string? template) {
        const int PREVIEW_WIDTH = 110;
        var preview_session = new Engine.Session ();
        var created = yield preview_session.new_document (template);
        if (!created.ok || created.sizes.length == 0) {
            return null;
        }
        var page = created.sizes[0];
        if (page.width <= 0 || page.height <= 0) {
            return null;
        }
        // Rendered at the display's pixel density so the thumbnail is sharp.
        var scale = (double) PREVIEW_WIDTH / page.width;
        var rendered = yield preview_session.render (0, scale * scale_factor);
        if (rendered == null) {
            return null;
        }
        return new Gtk.Picture.for_paintable (rendered.texture) {
            content_fit = Gtk.ContentFit.CONTAIN,
            can_shrink = false,
            width_request = PREVIEW_WIDTH,
            height_request = (int) Math.ceil ((double) page.height * PREVIEW_WIDTH / page.width)
        };
    }

    /** Starts an untitled document in this window (null template: blank). */
    public override void start_blank () {
        start_new ();
    }

    public void start_new (string? template = null) {
        if (opening) {
            return;
        }
        opening = true;
        stack.visible_child_name = "document";
        document_view.new_document.begin (template, (obj, res) => {
            var error = document_view.new_document.end (res);
            opening = false;
            if (error != null) {
                if (document_view.page_count == 0) {
                    stack.visible_child_name = "welcome";
                }
                toast_overlay.add_toast (new Adw.Toast (_("Couldn’t create a new document")));
                message ("New document failed: %s", error);
                return;
            }
            apply_open_zoom ();
            document_name = _("Untitled Document");
            update_title ();
        });
    }

    private void on_open () {
        var filter = new Gtk.FileFilter () { name = _("Documents") };
        foreach (var extension in OPENABLE) {
            filter.add_suffix (extension);
        }
        var all = new Gtk.FileFilter () { name = _("All Files") };
        all.add_pattern ("*");

        var filters = new ListStore (typeof (Gtk.FileFilter));
        filters.append (filter);
        filters.append (all);

        var dialog = new Gtk.FileDialog () {
            title = _("Open a Document"),
            filters = filters,
            default_filter = filter
        };
        dialog.open.begin (this, null, (obj, res) => {
            try {
                open_file (dialog.open.end (res));
            } catch (Error e) {
                if (!(e is Gtk.DialogError.DISMISSED)) {
                    warning ("Open failed: %s", e.message);
                }
            }
        });
    }

    /**
     * Shows a second pane on the same document: below the first for Split, beside it for Side by
     * Side. Choosing the same arrangement again, or View ▸ Split when it is on, closes the pane.
     */
    private void set_second_view (bool show, Gtk.Orientation orientation) {
        if (mirror != null) {
            document_paned.end_child = null;
            mirror = null;
        }
        ((SimpleAction) lookup_action ("split")).set_state (new Variant.boolean (false));
        ((SimpleAction) lookup_action ("side-by-side")).set_state (new Variant.boolean (false));
        ((SimpleAction) lookup_action ("sync-scroll")).set_enabled (false);
        if (!show || document_view.page_count == 0) {
            return;
        }
        document_paned.orientation = orientation;
        mirror = new MirrorPane (document_view);
        document_paned.end_child = mirror;
        mirror.synchronous = ((SimpleAction) lookup_action ("sync-scroll")).get_state ().get_boolean ();
        var name = orientation == Gtk.Orientation.VERTICAL ? "split" : "side-by-side";
        ((SimpleAction) lookup_action (name)).set_state (new Variant.boolean (true));
        ((SimpleAction) lookup_action ("sync-scroll")).set_enabled (true);
        Idle.add (() => {
            var extent = orientation == Gtk.Orientation.VERTICAL
                ? document_paned.get_height () : document_paned.get_width ();
            document_paned.position = extent / 2;
            return Source.REMOVE;
        });
    }

    private void add_view_actions () {
        var split = new SimpleAction.stateful ("split", null, new Variant.boolean (false));
        split.change_state.connect ((value) =>
            set_second_view (value.get_boolean (), Gtk.Orientation.VERTICAL));
        add_action (split);
        var side = new SimpleAction.stateful ("side-by-side", null, new Variant.boolean (false));
        side.change_state.connect ((value) =>
            set_second_view (value.get_boolean (), Gtk.Orientation.HORIZONTAL));
        add_action (side);
        var sync = new SimpleAction.stateful ("sync-scroll", null, new Variant.boolean (false));
        sync.set_enabled (false);
        sync.change_state.connect ((value) => {
            sync.set_state (value);
            if (mirror != null) {
                mirror.synchronous = value.get_boolean ();
            }
        });
        add_action (sync);
        var new_window = new SimpleAction ("new-window", null);
        new_window.activate.connect (() => {
            var path = document_view.edit_state != null ? document_view.edit_state.path : null;
            if (path == null) {
                toast_overlay.add_toast (new Adw.Toast (_("Save the document first to open it in a new window")));
                return;
            }
            var win = new MainWindow (application);
            win.open_file (File.new_for_path (path));
            win.present ();
        });
        add_action (new_window);
    }

    public override void open_file (File file) {
        open_checked.begin (file);
    }

    /** Opens `file`, first offering to save changes to the document being replaced. */
    private async void open_checked (File file) {
        if (opening) {
            return;
        }
        if (has_unsaved_changes ()) {
            var choice = yield ask_unsaved (
                _("Save changes to “%s” before opening another document?").printf (display_name ()), _("Discard"));
            if (choice == UnsavedChoice.CANCEL || (choice == UnsavedChoice.SAVE && !(yield save ()))) {
                return;
            }
        }
        start_open (file);
    }

    private void start_open (File file) {
        var path = file.get_path ();
        var name = file.get_basename () ?? "";
        if (path == null) {
            show_open_error (
                name,
                _("Quill can’t read files straight from an online account. Open it from Files, or choose it with Open…")
            );
            return;
        }
        if (opening) {
            return;
        }

        opening = true;
        // With no document yet, show the view so its loading spinner is visible while opening.
        if (document_view.page_count == 0) {
            stack.visible_child_name = "document";
        }

        document_view.open.begin (path, (obj, res) => {
            var error = document_view.open.end (res);
            opening = false;

            if (error != null) {
                if (document_view.page_count == 0) {
                    stack.visible_child_name = "welcome";
                }
                show_open_error (name, error);
                return;
            }

            apply_open_zoom ();
            if (pending_recovery != null) {
                document_name = pending_recovery.name;
                recovered_name = pending_recovery.name;
                pending_recovery = null;
            } else {
                document_name = name;
                remember (path);
            }
            update_title ();
            stack.visible_child_name = "document";
        });
    }

    private void on_edit_state_changed () {
        var state = document_view.edit_state;
        undo_action.set_enabled (state != null && state.can_undo);
        redo_action.set_enabled (state != null && state.can_redo);
        undo_button.tooltip_markup = OculusCraft.Application.accel_tooltip ("win.undo",
            state != null && state.undo_label != null ? _("Undo %s").printf (state.undo_label) : _("Undo"));
        redo_button.tooltip_markup = OculusCraft.Application.accel_tooltip ("win.redo",
            state != null && state.redo_label != null ? _("Redo %s").printf (state.redo_label) : _("Redo"));
        save_action.set_enabled (state != null);
        save_as_action.set_enabled (state != null);
        export_action.set_enabled (state != null);
        format_object_action.set_enabled (state != null && state.object_selected);
        update_title ();
    }

    // A bullet before the name marks changes that are not saved; the label also says so to screen readers.
    private void update_title () {
        if (document_name == "") {
            return;
        }
        var state = document_view.edit_state;
        var text = state != null && state.dirty ? "• " + document_name : document_name;
        title_label.label = text;
        title = text;
        title_label.update_property (Gtk.AccessibleProperty.DESCRIPTION,
            state != null && state.dirty ? _("Unsaved changes") : "", -1);
    }

    private void show_goto_page () {
        if (document_view.page_count == 0) {
            return;
        }
        var spin = new Gtk.SpinButton.with_range (1, document_view.page_count, 1) {
            value = document_view.current_page + 1,
            activates_default = true
        };
        spin.update_property (Gtk.AccessibleProperty.LABEL, _("Page Number"), -1);
        var dialog = new OculusCraft.AlertDialog (_("Go to Page"),
            ngettext ("This document has %d page.", "This document has %d pages.", document_view.page_count)
                .printf (document_view.page_count)) {
            extra_child = spin,
            icon_name = "go-jump"
        };
        dialog.add_response ("cancel", _("Cancel"));
        dialog.add_response ("go", _("Go"));
        dialog.set_response_appearance ("go", OculusCraft.Appearance.SUGGESTED);
        dialog.default_response = "go";
        dialog.close_response = "cancel";
        dialog.response.connect ((response) => {
            if (response == "go") {
                document_view.go_to_page ((int) spin.value);
            }
        });
        dialog.present (this);
    }

    /** Forgets the formatting saved with Set As Default: new documents use the built-in formatting again. */
    private async void confirm_reset_defaults () {
        var dialog = new OculusCraft.AlertDialog (_("Reset Default Formatting?"),
            _("New documents will use Quill’s built-in fonts, styles and page setup again. Documents that are already open don’t change.")) {
            icon_name = "edit-undo"
        };
        dialog.add_response ("cancel", _("Cancel"));
        dialog.add_response ("reset", _("Reset"));
        dialog.set_response_appearance ("reset", OculusCraft.Appearance.DESTRUCTIVE);
        dialog.default_response = "cancel";
        dialog.close_response = "cancel";
        if ((yield dialog.choose (this)) != "reset") {
            return;
        }
        var done = yield document_view.run ("defaults.reset", "{}", false);
        toast_overlay.add_toast (new Adw.Toast (done.ok ? _("New documents use the built-in formatting again")
                                                        : _("Couldn’t reset the default formatting")));
    }

    /** Set As Default (Font): the typeface and size new documents start with. */
    private void default_font_dialog () {
        var families = new Gtk.StringList (null);
        string[] names = {};
        Pango.FontFamily[] found;
        get_pango_context ().get_font_map ().list_families (out found);
        foreach (var family in found) {
            names += family.get_name ();
        }
        qsort_with_data<string> (names, sizeof (string), (a, b) => strcmp (a, b));
        uint inter = 0;
        for (uint i = 0; i < names.length; i++) {
            families.append (names[i]);
            if (names[i] == "Inter") {
                inter = i;
            }
        }
        var family = new Gtk.DropDown (families, null) { selected = inter, enable_search = true };
        var size = new Gtk.SpinButton.with_range (6, 96, 1) { value = 12 };
        var form = new OculusCraft.Form ();
        form.section (_("Font"));
        form.row (_("Font:"), family);
        form.row (_("Size:"), size);
        var picked_family = names.length > 0 ? names[inter] : "Inter";
        var picked_size = 12.0;
        family.notify["selected"].connect (() => { picked_family = names[family.selected]; });
        size.value_changed.connect (() => { picked_size = size.value; });
        var dialog = new OculusCraft.Panel (_("Default Font"), form, 0, _("Set As Default"));
        dialog.applied.connect (() => {
            var b = new Json.Builder ();
            b.begin_object ().set_member_name ("scope").add_string_value ("new");
            b.set_member_name ("props").begin_object ();
            b.set_member_name ("font").add_string_value (picked_family);
            b.set_member_name ("size").add_double_value (picked_size);
            b.end_object ().end_object ();
            document_view.run.begin ("format.setDefault", Json.to_string (b.get_root (), false), false, (obj, res) => {
                var done = document_view.run.end (res);
                toast_overlay.add_toast (new Adw.Toast (done.ok ? _("New documents will use this font")
                                                                : _("Couldn’t set the default font")));
            });
        });
        dialog.show_over (this);
    }

    /** Set As Default (Paragraph): alignment and spacing for new documents. */
    private void default_paragraph_dialog () {
        var align = new Gtk.DropDown.from_strings ({ _("Left"), _("Centered"), _("Right"), _("Justified") });
        var before = new Gtk.SpinButton.with_range (0, 72, 1) { value = 0 };
        var after = new Gtk.SpinButton.with_range (0, 72, 1) { value = 8 };
        var form = new OculusCraft.Form ();
        form.section (_("Paragraph"));
        form.row (_("Alignment:"), align);
        form.row (_("Space before (pt):"), before);
        form.row (_("Space after (pt):"), after);
        string[] kinds = { "left", "center", "right", "justify" };
        var picked_align = 0u;
        var picked_before = 0.0;
        var picked_after = 8.0;
        align.notify["selected"].connect (() => { picked_align = align.selected; });
        before.value_changed.connect (() => { picked_before = before.value; });
        after.value_changed.connect (() => { picked_after = after.value; });
        var dialog = new OculusCraft.Panel (_("Default Paragraph"), form, 0, _("Set As Default"));
        dialog.applied.connect (() => {
            var b = new Json.Builder ();
            b.begin_object ().set_member_name ("scope").add_string_value ("new");
            b.set_member_name ("props").begin_object ();
            b.set_member_name ("align").add_string_value (kinds[picked_align]);
            b.set_member_name ("spaceBefore").add_double_value (picked_before);
            b.set_member_name ("spaceAfter").add_double_value (picked_after);
            b.end_object ().end_object ();
            document_view.run.begin ("para.setDefault", Json.to_string (b.get_root (), false), false, (obj, res) => {
                var done = document_view.run.end (res);
                toast_overlay.add_toast (new Adw.Toast (done.ok ? _("New documents will use this paragraph formatting")
                                                                : _("Couldn’t set the default paragraph formatting")));
            });
        });
        dialog.show_over (this);
    }

    private void show_preferences () {
        var formats = new Gtk.StringList (null);
        foreach (var name in SAVE_FORMAT_NAMES) {
            formats.append (_(name));
        }
        var format_row = new Gtk.DropDown (formats, null);
        var current = default_format ();
        for (uint i = 0; i < SAVE_FORMATS.length; i++) {
            if (SAVE_FORMATS[i] == current) {
                format_row.selected = i;
            }
        }
        format_row.notify["selected"].connect (() => {
            Application.settings.set_string ("default-format", SAVE_FORMATS[format_row.selected]);
        });

        var zooms = new Gtk.StringList (null);
        zooms.append (_("Actual Size"));
        zooms.append (_("Fit Page Width"));
        var zoom_row = new Gtk.DropDown (zooms, null) {
            selected = Application.settings.get_string ("open-zoom") == "fit-width" ? 1 : 0
        };
        zoom_row.notify["selected"].connect (() => {
            Application.settings.set_string ("open-zoom", zoom_row.selected == 1 ? "fit-width" : "actual");
        });

        var form = new OculusCraft.Form ();
        form.section (_("Saving"));
        form.row (_("Default file format:"), format_row);
        form.section (_("View"));
        form.row (_("Zoom when opening:"), zoom_row);
        form.section (_("New Documents"));
        var default_font = new Gtk.Button.with_label (_("Default Font…"));
        default_font.clicked.connect (() => default_font_dialog ());
        form.option (default_font);
        var default_paragraph = new Gtk.Button.with_label (_("Default Paragraph…"));
        default_paragraph.clicked.connect (() => default_paragraph_dialog ());
        form.option (default_paragraph);
        var reset = new Gtk.Button.with_label (_("Reset Default Formatting…"));
        reset.clicked.connect (() => confirm_reset_defaults.begin ());
        form.option (reset);
        new OculusCraft.Panel (_("Preferences"), form).show_over (this);
    }

    private void show_shortcuts () {
        var grid = new OculusCraft.Form ();
        grid.section (_("Documents"));
        grid.shortcut (_("New Document"), "win.new", null);
        grid.shortcut (_("New from Template…"), "win.new-from-template", null);
        grid.shortcut (_("Open…"), "win.open", null);
        grid.shortcut (_("Save"), "win.save", null);
        grid.shortcut (_("Save As…"), "win.save-as", null);
        grid.shortcut (_("Quit"), "app.quit", null);
        grid.section (_("Editing"));
        grid.shortcut (_("Undo"), "win.undo", null);
        grid.shortcut (_("Redo"), "win.redo", null);
        grid.shortcut (_("Cut"), null, "<Control>x");
        grid.shortcut (_("Copy"), null, "<Control>c");
        grid.shortcut (_("Paste"), null, "<Control>v");
        grid.shortcut (_("Paste Text Only"), null, "<Control><Shift>v");
        grid.shortcut (_("Select All"), null, "<Control>a");
        grid.shortcut (_("Bold"), "win.bold", null);
        grid.shortcut (_("Italic"), "win.italic", null);
        grid.shortcut (_("Underline"), "win.underline", null);
        grid.section (_("Paragraphs"));
        grid.shortcut (_("Align Left"), "win.align-left", null);
        grid.shortcut (_("Centre"), "win.align-center", null);
        grid.shortcut (_("Align Right"), "win.align-right", null);
        grid.shortcut (_("Justify"), "win.align-justify", null);
        grid.shortcut (_("Bulleted List"), "win.bullets", null);
        grid.shortcut (_("Numbered List"), "win.numbering", null);
        grid.shortcut (_("Increase Indent"), "win.indent", null);
        grid.shortcut (_("Decrease Indent"), "win.outdent", null);
        grid.section (_("Find and View"));
        grid.shortcut (_("Find…"), "win.find", null);
        grid.shortcut (_("Find and Replace"), "win.replace", null);
        grid.shortcut (_("Insert Link…"), "win.insert-link", null);
        grid.shortcut (_("Go to Page…"), "win.goto-page", null);
        grid.shortcut (_("Navigation Pane"), "win.navigation", null);
        grid.shortcut (_("Word Count"), "win.word-count", null);
        grid.shortcut (_("Find Next"), "win.find-next", null);
        grid.shortcut (_("Find Previous"), "win.find-previous", null);
        grid.shortcut (_("Zoom In"), "win.zoom-in", null);
        grid.shortcut (_("Zoom Out"), "win.zoom-out", null);
        grid.shortcut (_("Reset Zoom"), "win.zoom-reset", null);
        grid.shortcut (_("Move Focus out of the Document"), null, "<Control>Tab");
        grid.section (_("General"));
        grid.shortcut (_("Preferences"), "win.preferences", null);
        grid.shortcut (_("Keyboard Shortcuts"), "win.shortcuts", null);
        var scroll = new Gtk.ScrolledWindow () {
            child = grid,
            hscrollbar_policy = Gtk.PolicyType.NEVER,
            propagate_natural_height = true,
            max_content_height = 520,
            min_content_width = 420
        };
        new OculusCraft.Panel (_("Keyboard Shortcuts"), scroll).show_over (this);
    }

    private void apply_open_zoom () {
        if (Application.settings.get_string ("open-zoom") == "fit-width") {
            document_view.zoom_fit_width ();
        }
    }

    private void show_about () {
        var dialog = new Gtk.AboutDialog () {
            transient_for = this,
            modal = true,
            program_name = _("Quill"),
            logo_icon_name = "com.oculusdesktop.quill",
            version = VERSION,
            comments = _("Write and edit documents. Quill is not affiliated with or endorsed by Microsoft."),
            website = "https://oculusdesktop.com/",
            copyright = "© 2026 Oculus Desktop Project",
            license_type = Gtk.License.GPL_3_0,
            authors = { "Oculus Desktop Project" },
            translator_credits = _("translator-credits")
        };
        dialog.add_credit_section (_("Document engine"), { "WordCraft https://github.com/storytold/wordcraft" });
        dialog.present ();
    }

    // --- Saving ----------------------------------------------------------------------------

    private enum UnsavedChoice {
        CANCEL,
        DISCARD,
        SAVE
    }

    /** Closes without asking about unsaved changes (tests, and after the user chose Discard). */
    public void force_close () {
        close_confirmed = true;
        close ();
    }

    public bool has_unsaved_changes () {
        var state = document_view.edit_state;
        return recovered_name != null || (state != null && state.dirty);
    }

    /** Keeps a recovery copy of unsaved changes, so a crash does not lose them. */
    private async void autosave () {
        var state = document_view.edit_state;
        if (state == null || !state.dirty || busy_saving || opening || state.revision == autosaved_revision) {
            return;
        }
        var revision = state.revision;
        var b = new Json.Builder ();
        b.begin_object ()
            .set_member_name ("path").add_string_value (Application.recovery.document_path (recovery_id))
            .set_member_name ("copy").add_boolean_value (true)
            .end_object ();
        var result = yield document_view.run ("file.saveAs", Json.to_string (b.get_root (), false), false);
        if (result.ok) {
            autosaved_revision = revision;
            Application.recovery.write_info (recovery_id, display_name ());
        } else {
            debug ("Autosave failed: %s", result.error ?? "unknown error");
        }
    }

    /** Opens a document left behind by a session that did not finish; Save asks where to keep it. */
    public void recover (OculusCraft.Recovery.Entry entry) {
        pending_recovery = entry;
        recovery_id = entry.id;
        start_open (File.new_for_path (entry.path));
    }

    /** Offers back documents from a session that did not finish. */
    public override void offer_recovery () {
        var entries = Application.recovery.pending ();
        if (entries.length == 0) {
            return;
        }
        var names = new StringBuilder ();
        foreach (var entry in entries) {
            names.append ("• ").append (entry.name).append ("\n");
        }
        var dialog = new OculusCraft.AlertDialog (_("Recover Unsaved Documents?"),
            _("Quill closed before these documents were saved:\n\n%s").printf (names.str.strip ()));
        dialog.add_response ("discard", _("Discard"));
        dialog.add_response ("later", _("Ask Later"));
        dialog.add_response ("recover", _("Recover"));
        dialog.set_response_appearance ("discard", OculusCraft.Appearance.DESTRUCTIVE);
        dialog.set_response_appearance ("recover", OculusCraft.Appearance.SUGGESTED);
        dialog.default_response = "recover";
        dialog.close_response = "later";
        dialog.response.connect ((response) => {
            if (response == "discard") {
                foreach (var entry in entries) {
                    Application.recovery.discard (entry.id);
                }
            } else if (response == "recover") {
                var first = true;
                foreach (var entry in entries) {
                    if (first && document_view.page_count == 0) {
                        recover (entry);
                    } else {
                        var window = new MainWindow (application as Application);
                        window.recover (entry);
                        window.present ();
                    }
                    first = false;
                }
            }
        });
        dialog.present (this);
    }

    /** Saving as text, Markdown or HTML drops formatting; make sure that is what was meant. */
    internal async bool confirm_lossy (string path) {
        var dot = path.last_index_of_char ('.');
        var extension = dot >= 0 ? path.substring (dot + 1).down () : "";
        string? format = null;
        switch (extension) {
            case "txt": format = _("plain text"); break;
            case "md": format = "Markdown"; break;
            case "html": format = "HTML"; break;
            default: return true;
        }
        if (lossy_confirmed_path == path) {
            return true;
        }
        var dialog = new OculusCraft.AlertDialog (_("Save as %s?").printf (format),
            _("Fonts, colours, tables, pictures and page layout may be lost. Save a copy as DOCX or ODT to keep everything.")) {
            icon_name = "dialog-warning"
        };
        dialog.add_response ("cancel", _("Cancel"));
        dialog.add_response ("save", _("Save Anyway"));
        dialog.default_response = "cancel";
        dialog.close_response = "cancel";
        var response = yield dialog.choose (this, null);
        if (response != "save") {
            return false;
        }
        lossy_confirmed_path = path;
        return true;
    }

    /** Asks what to do with unsaved changes. `discard` names the button that drops them. */
    private async UnsavedChoice ask_unsaved (string primary, string discard) {
        var dialog = new Granite.MessageDialog.with_image_from_icon_name (
            primary,
            _("If you don’t save, your changes will be permanently lost."),
            "dialog-question",
            Gtk.ButtonsType.NONE
        ) {
            transient_for = this,
            modal = true
        };
        dialog.add_button (_("Cancel"), Gtk.ResponseType.CANCEL);
        var discard_button = dialog.add_button (discard, Gtk.ResponseType.REJECT);
        discard_button.add_css_class (Granite.CssClass.DESTRUCTIVE);
        var save_button = dialog.add_button (_("Save"), Gtk.ResponseType.ACCEPT);
        save_button.add_css_class (Granite.CssClass.SUGGESTED);
        dialog.set_default_response (Gtk.ResponseType.ACCEPT);

        var choice = UnsavedChoice.CANCEL;
        var answered = false;
        SourceFunc resume = ask_unsaved.callback;
        dialog.response.connect ((response) => {
            if (answered) {
                return;
            }
            answered = true;
            choice = response == Gtk.ResponseType.ACCEPT ? UnsavedChoice.SAVE
                : response == Gtk.ResponseType.REJECT ? UnsavedChoice.DISCARD : UnsavedChoice.CANCEL;
            Idle.add ((owned) resume);
        });
        dialog.present ();
        yield;
        dialog.destroy ();
        return choice;
    }

    private async void confirm_close () {
        var choice = yield ask_unsaved (
            _("Save changes to “%s” before closing?").printf (display_name ()), _("Close Without Saving"));
        if (choice == UnsavedChoice.CANCEL || (choice == UnsavedChoice.SAVE && !(yield save ()))) {
            return;
        }
        close_confirmed = true;
        close ();
    }

    private static bool is_writable_path (string path) {
        var dot = path.last_index_of_char ('.');
        if (dot < 0) {
            return false;
        }
        var extension = path.substring (dot + 1).down ();
        foreach (var known in WRITABLE) {
            if (known == extension) {
                return true;
            }
        }
        return false;
    }

    /** Saves the document. Returns true if its changes are now on disk. */
    public async bool save () {
        var state = document_view.edit_state;
        if (state == null || busy_saving) {
            return false;
        }
        if (recovered_name != null || state.path == null || !is_writable_path (state.path)) {
            return yield save_as ();
        }
        if (!(yield confirm_lossy (state.path))) {
            return false;
        }
        busy_saving = true;
        var result = yield document_view.save_in_place ();
        busy_saving = false;
        if (!result.ok) {
            show_save_error (document_name, result.error);
            return false;
        }
        Application.recovery.discard (recovery_id);
        return true;
    }

    /** Asks where to save, then saves there. Returns true on success. */
    public async bool save_as () {
        if (document_view.edit_state == null || busy_saving) {
            return false;
        }
        var path = yield choose_file (_("Save As"), suggested_name (default_format ()), true);
        if (path == null || !(yield confirm_lossy (path))) {
            return false;
        }
        return yield save_as_path (path);
    }

    private string default_format () {
        var format = Application.settings.get_string ("default-format");
        foreach (var known in SAVE_FORMATS) {
            if (known == format) {
                return format;
            }
        }
        return "docx";
    }

    public async bool save_as_path (string path) {
        busy_saving = true;
        var result = yield document_view.save_as (path);
        busy_saving = false;
        if (!result.ok) {
            show_save_error (Path.get_basename (path), result.error);
            return false;
        }
        document_name = Path.get_basename (path);
        recovered_name = null;
        autosaved_revision = 0;
        Application.recovery.discard (recovery_id);
        remember (path);
        update_title ();
        return true;
    }

    private async void print_document () {
        if (document_view.edit_state == null) {
            return;
        }
        try {
            yield Printing.print (document_view, this, display_name ());
        } catch (Error e) {
            toast_overlay.add_toast (new Adw.Toast (_("Couldn’t print “%s”").printf (display_name ())));
            message ("Print failed: %s", e.message);
        }
    }

    public async bool export_pdf () {
        if (document_view.edit_state == null) {
            return false;
        }
        var path = yield choose_file (_("Export as PDF"), suggested_name ("pdf"), false);
        if (path == null) {
            return false;
        }
        return yield export_pdf_to (path);
    }

    public async bool export_pdf_to (string path) {
        var result = yield document_view.export_pdf (path);
        if (!result.ok) {
            toast_overlay.add_toast (new Adw.Toast (_("Couldn’t export “%s”").printf (Path.get_basename (path))));
            message ("Export failed: %s", result.error ?? "unknown error");
            return false;
        }
        var exported = new Adw.Toast (_("Exported “%s”").printf (Path.get_basename (path))) {
            button_label = _("Show in Files")
        };
        exported.button_clicked.connect (() => {
            new Gtk.FileLauncher (File.new_for_path (path)).open_containing_folder.begin (this, null);
        });
        toast_overlay.add_toast (exported);
        return true;
    }

    private string suggested_name (string extension) {
        var name = document_name != "" ? document_name : _("Untitled");
        var dot = name.last_index_of_char ('.');
        var stem = dot > 0 ? name.substring (0, dot) : name;
        return "%s.%s".printf (stem, extension);
    }

    private async string? choose_file (string title, string initial_name, bool document_formats) {
        var dialog = new Gtk.FileDialog () {
            title = title,
            initial_name = initial_name
        };
        var filters = new ListStore (typeof (Gtk.FileFilter));
        if (document_formats) {
            for (int i = 0; i < SAVE_FORMATS.length; i++) {
                var filter = new Gtk.FileFilter () { name = _(SAVE_FORMAT_NAMES[i]) };
                filter.add_suffix (SAVE_FORMATS[i]);
                filters.append (filter);
            }
        } else {
            var filter = new Gtk.FileFilter () { name = _("PDF Document (.pdf)") };
            filter.add_suffix ("pdf");
            filters.append (filter);
        }
        dialog.filters = filters;
        var state = document_view.edit_state;
        if (state != null && state.path != null) {
            dialog.initial_folder = File.new_for_path (state.path).get_parent ();
        }
        try {
            var file = yield dialog.save (this, null);
            var path = file.get_path ();
            if (path == null) {
                return null;
            }
            // A name with no extension the engine understands would not say what format to write.
            if (document_formats && !is_writable_path (path)) {
                path += "." + default_format ();
                toast_overlay.add_toast (new Adw.Toast (_("Saving as “%s”").printf (Path.get_basename (path))));
            } else if (!document_formats && !path.down ().has_suffix (".pdf")) {
                path += ".pdf";
            }
            return path;
        } catch (Error e) {
            if (!(e is Gtk.DialogError.DISMISSED)) {
                warning ("File dialog: %s", e.message);
            }
            return null;
        }
    }

    private void show_save_error (string name, string? detail) {
        var dialog = new Granite.MessageDialog.with_image_from_icon_name (
            _("Couldn’t save “%s”").printf (name),
            detail != null && "password" in detail.down ()
                ? _("This format can’t keep the document’s password. Save it as a Word (.docx) or OpenDocument (.odt) file, or remove the password first. Your changes are still in the document.")
                : _("Your changes are still in the document. Try saving under another name or in another folder."),
            "dialog-error",
            Gtk.ButtonsType.NONE
        ) {
            transient_for = this,
            modal = true
        };
        dialog.show_error_details (detail ?? _("Unknown error"));
        dialog.add_button (_("Close"), Gtk.ResponseType.CLOSE);
        var save_as_button = dialog.add_button (_("Save As…"), Gtk.ResponseType.ACCEPT);
        save_as_button.add_css_class (Granite.CssClass.SUGGESTED);
        dialog.response.connect ((response) => {
            dialog.destroy ();
            if (response == Gtk.ResponseType.ACCEPT) {
                save_as.begin ();
            }
        });
        dialog.present ();
        message ("Save failed: %s", detail ?? "unknown error");
    }

    private void show_open_error (string name, string detail) {
        var dialog = new Granite.MessageDialog.with_image_from_icon_name (
            _("Couldn’t open “%s”").printf (name),
            _("The file may be damaged, or in a format Quill can’t read."),
            "dialog-error",
            Gtk.ButtonsType.CLOSE
        ) {
            transient_for = this,
            modal = true
        };
        dialog.show_error_details (detail);
        dialog.response.connect (() => dialog.destroy ());
        dialog.present ();
        // A file that cannot be read is a user-level condition, not a program fault.
        message ("Open failed: %s", detail);
    }
}
