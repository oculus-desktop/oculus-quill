/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Drives the real MainWindow against a real document on a real display: virtualised rendering,
// zoom, release of far-away pages, and error handling. Skips (exit 77) without a display.
// Set QUILL_SHOTS to a directory to also save screenshots of the window.
using Quill;

[CCode (cname = "g_assert_cmpuint", cheader_filename = "glib.h")]
extern void assert_cmpuint64 (uint64 n1, CompareOperator cmp, uint64 n2);

[CCode (cname = "g_assert_cmpint", cheader_filename = "glib.h")]
extern void assert_cmpint64 (int64 n1, CompareOperator cmp, int64 n2);

delegate bool Cond ();

bool wait_until (Cond cond, uint timeout_ms = 20000) {
    var context = MainContext.default ();
    var timer = new Timer ();
    while (!cond ()) {
        if (timer.elapsed () * 1000.0 > timeout_ms) {
            return false;
        }
        while (context.pending ()) {
            context.iteration (false);
        }
        Thread.usleep (4000);
    }
    return true;
}

void spin (uint ms) {
    wait_until (() => false, ms);
}

void screenshot (Gtk.Window window, string name, string env = "QUILL_SHOTS") {
    var dir = Environment.get_variable (env);
    if (dir == null) {
        return;
    }
    var paintable = new Gtk.WidgetPaintable (window);
    var snapshot = new Gtk.Snapshot ();
    paintable.snapshot (snapshot, window.get_width (), window.get_height ());
    var node = snapshot.free_to_node ();
    if (node == null) {
        warning ("no render node for %s", name);
        return;
    }
    var texture = window.get_renderer ().render_texture (node, null);
    var path = Path.build_filename (dir, name);
    if (!texture.save_to_png (path)) {
        warning ("could not save %s", path);
    }
    print ("screenshot: %s (%dx%d)\n", path, texture.width, texture.height);
}

Quill.Application? the_app = null;

// One application per process: a second one with the same id would not register.
Quill.Application shared_app () {
    if (the_app == null) {
        the_app = new Quill.Application ();
        try {
            the_app.register (null);
        } catch (Error e) {
            error ("register: %s", e.message);
        }
    }
    return the_app;
}

// Fixtures. Every case gets a folder of its own and leaves no window behind; most also start with a window, which is in
// fixture_win: an empty one, one with a new document or the sample, or one with the fixture file open.
string scratch;
Quill.MainWindow fixture_win;

void remove_tree (string path) {
    if (FileUtils.test (path, FileTest.IS_DIR) && !FileUtils.test (path, FileTest.IS_SYMLINK)) {
        try {
            var dir = Dir.open (path);
            unowned string? name;
            while ((name = dir.read_name ()) != null) {
                remove_tree (Path.build_filename (path, name));
            }
        } catch (FileError e) {
            error ("%s", e.message);
        }
    }
    FileUtils.remove (path);
}

void scratch_up () {
    try {
        scratch = DirUtils.make_tmp ("quill-ui-XXXXXX");
    } catch (FileError e) {
        error ("%s", e.message);
    }
}

void empty_window_up (int width, int height) {
    scratch_up ();
    var app = shared_app ();
    fixture_win = new MainWindow (app);
    fixture_win.default_width = width;
    fixture_win.default_height = height;
    app.add_window (fixture_win);
    fixture_win.present ();
}

void sample_window_up (int width, int height) {
    empty_window_up (width, height);
    var view = fixture_win.document_view;
    fixture_win.start_new ("sample");
    assert_true (wait_until (() => view.page_count >= 1 && view.edit_state != null));
}

// One set up for each size of window: a TestCase passes one data pointer to all its functions, so these can't be closures
void empty_window_1100x760_up () {
    empty_window_up (1100, 760);
}

void empty_window_1280x720_up () {
    empty_window_up (1280, 720);
}

void empty_window_900x720_up () {
    empty_window_up (900, 720);
}

void sample_window_1000x760_up () {
    sample_window_up (1000, 760);
}

void sample_window_900x700_up () {
    sample_window_up (900, 700);
}

void blank_window_up () {
    scratch_up ();
    fixture_win = blank_window ();
}

void fixture_window_up () {
    scratch_up ();
    fixture_win = open_fixture ();
}

void fixture_down () {
    fixture_win = null;
    if (the_app != null) {
        foreach (var window in the_app.get_windows ().copy ()) {
            var main_window = window as MainWindow;
            if (main_window != null) {
                main_window.force_close ();
            }
        }
    }
    // Dialogs and the like are windows of their own
    foreach (var top in Gtk.Window.list_toplevels ()) {
        var window = top as Gtk.Window;
        if (window != null && window.visible) {
            window.destroy ();
        }
    }
    remove_tree (scratch);
}

bool has_texture (DocumentView view, int index) {
    var page = view.page_at (index);
    return page != null && page.texture != null;
}

void test_open_zoom_scroll () {
    var fixture = Environment.get_variable ("QUILL_FIXTURE");
    assert_nonnull (fixture);

    var win = fixture_win;
    var view = win.document_view;

    // Nothing open yet: zoom actions are disabled.
    var zoom_action = win.lookup_action ("zoom-in") as SimpleAction;
    assert_nonnull (zoom_action);
    assert_false (zoom_action.enabled);

    // --- open ----------------------------------------------------------------------------
    win.open_file (File.new_for_path (fixture));
    assert_true (wait_until (() => view.page_count == 5));
    assert_true (zoom_action.enabled);
    assert_cmpint (view.current_page, CompareOperator.EQ, 0);
    assert_true (wait_until (() => has_texture (view, 0)));
    // Virtualised: a far-away page is NOT rasterised.
    assert_false (has_texture (view, 4));

    // HiDPI: the raster is at the display's scale (times zoom), and its pixel size agrees.
    var surface = win.get_surface ();
    double device = surface != null && surface.scale > 0 ? surface.scale : win.scale_factor;
    var first = view.page_at (0);
    print ("device scale %.2f, raster %dx%d at scale %.3f\n", device, first.texture.width, first.texture.height, first.texture_scale);
    assert_cmpfloat (Math.fabs (first.texture_scale - device), CompareOperator.LT, 0.01);
    // Letter at 96 dpi is 816 x 1056 CSS px.
    assert_cmpfloat (Math.fabs (first.texture.width - 816 * first.texture_scale), CompareOperator.LE, 1.5);
    assert_cmpfloat (Math.fabs (first.texture.height - 1056 * first.texture_scale), CompareOperator.LE, 1.5);
    spin (300);
    screenshot (win, "01-open.png");

    // --- zoom in -------------------------------------------------------------------------
    double scale_before = view.page_at (0).texture_scale;
    assert_cmpfloat (scale_before, CompareOperator.GT, 0);
    win.activate_action ("zoom-in", null);
    assert_cmpfloat (Math.fabs (view.zoom - 1.1), CompareOperator.LT, 1e-6);
    // A sharper raster replaces the old one at the new scale.
    assert_true (wait_until (() => Math.fabs (view.page_at (0).texture_scale - scale_before * 1.1) < 0.02 * scale_before));
    spin (300);
    screenshot (win, "02-zoomed.png");

    // --- tiles: at 4x a page is too big to raster whole, so only what is seen is drawn --------
    win.activate_action ("zoom-reset", null);
    spin (300);
    view.zoom_to (4.0);
    assert_true (view.page_at (0).tiled || wait_until (() => view.page_at (0).tiled));
    assert_true (wait_until (() => view.tiles_rendered > 0));
    spin (500);
    int drawn = view.tiles_rendered;
    int whole_pages = view.pages_rendered;
    print ("tiles at 4x: %d tiles, %d whole pages, cache %.1f MB\n", drawn, whole_pages, view.tile_cache_bytes / 1048576.0);
    // A page is 3264 x 4224 px at 4x, which is 7 x 9 tiles: far fewer than all 63 are drawn.
    assert_cmpint (drawn, CompareOperator.GT, 0);
    assert_cmpint (drawn, CompareOperator.LT, 40);
    assert_cmpuint64 (view.tile_cache_bytes, CompareOperator.LT, 128 * 1024 * 1024);
    // The whole-page raster under the tiles is small.
    assert_nonnull (view.page_at (0).texture);
    assert_cmpint (view.page_at (0).texture.width * view.page_at (0).texture.height, CompareOperator.LE, 2200000);
    screenshot (win, "02b-tiles.png");
    // Nothing is redrawn while idle.
    spin (400);
    assert_cmpint (view.tiles_rendered, CompareOperator.EQ, drawn);
    // Scrolling well down asks for the tiles that come into view, and no whole-page re-raster.
    var tadj = view.vertical_adjustment;
    tadj.value = tadj.value + tadj.page_size * 2.5;
    assert_true (wait_until (() => view.tiles_rendered > drawn));
    assert_cmpint (view.pages_rendered, CompareOperator.LE, whole_pages + 2);
    spin (400);
    screenshot (win, "02c-tiles-scrolled.png");
    // Back at 100%, pages go back to one raster each.
    win.activate_action ("zoom-reset", null);
    assert_true (wait_until (() => !view.page_at (0).tiled));
    spin (300);

    // --- zoom reset and fit width --------------------------------------------------------
    win.activate_action ("zoom-reset", null);
    assert_cmpfloat (Math.fabs (view.zoom - 1.0), CompareOperator.LT, 1e-6);
    win.activate_action ("zoom-fit-width", null);
    assert_cmpfloat (view.zoom, CompareOperator.NE, 1.0);
    assert_cmpfloat (view.zoom, CompareOperator.GE, ViewMath.MIN_ZOOM);
    assert_cmpfloat (view.zoom, CompareOperator.LE, ViewMath.MAX_ZOOM);
    spin (400);
    screenshot (win, "03-fit-width.png");

    // --- scroll to the end ---------------------------------------------------------------
    win.activate_action ("zoom-reset", null);
    spin (300);
    var adj = view.vertical_adjustment;
    adj.value = adj.upper - adj.page_size;
    assert_true (wait_until (() => view.current_page == 4));
    assert_true (wait_until (() => has_texture (view, 4)));
    // Memory stays bounded: the first page was released once far out of range.
    assert_true (wait_until (() => !has_texture (view, 0)));
    spin (300);
    screenshot (win, "04-end.png");

    // The top of the last page, to see its content and not only its blank foot.
    adj.value = adj.upper - adj.page_size - 1056 + 300;
    spin (500);
    screenshot (win, "05-last-page-top.png");

    // --- back to the top: released pages render again ------------------------------------
    adj.value = 0;
    assert_true (wait_until (() => view.current_page == 0));
    assert_true (wait_until (() => has_texture (view, 0)));

    // --- a bad file must not disturb the open document -----------------------------------
    var bad = Path.build_filename (scratch, "quill-ui-smoke-garbage.docx");
    try {
        FileUtils.set_contents (bad, "definitely not a zip archive");
    } catch (Error e) {
        error ("%s", e.message);
    }
    win.open_file (File.new_for_path (bad));
    spin (800);
    assert_cmpint (view.page_count, CompareOperator.EQ, 5);
    assert_true (has_texture (view, 0));
    FileUtils.remove (bad);

    win.close ();
}

Quill.MainWindow open_fixture () {
    var fixture = Environment.get_variable ("QUILL_FIXTURE");
    assert_nonnull (fixture);
    var app = shared_app ();
    var win = new MainWindow (app);
    win.default_width = 900;
    win.default_height = 720;
    app.add_window (win);
    win.present ();
    var view = win.document_view;
    win.open_file (File.new_for_path (fixture));
    assert_true (wait_until (() => view.page_count == 5));
    assert_true (wait_until (() => has_texture (view, 0)));
    return win;
}

void test_editing () {
    var win = fixture_win;
    var view = win.document_view;

    // Just opened: clean, with a caret, nothing to undo.
    assert_nonnull (view.edit_state);
    assert_false (view.edit_state.dirty);
    assert_true (view.edit_state.has_caret);
    assert_false (view.edit_state.can_undo);
    assert_cmpstr (win.title, CompareOperator.EQ, "sample.docx");
    uint64 rev0 = view.edit_state.revision;
    var first = view.page_at (0);
    assert_cmpuint64 (first.texture_revision, CompareOperator.EQ, rev0);

    // --- clicking puts the caret there ---------------------------------------------------------
    view.click_page_at (0, 150, 160);
    assert_true (wait_until (() => view.edit_state.caret.y > 100 && view.edit_state.caret.y < 220));
    var caret_y = view.edit_state.caret.y;
    assert_cmpuint64 (view.edit_state.revision, CompareOperator.EQ, rev0); // moving the caret is not an edit
    double vx, vy;
    assert_true (view.caret_point_in_view (out vx, out vy));
    assert_cmpfloat (vx, CompareOperator.GT, 0);
    assert_cmpfloat (vy, CompareOperator.GT, 0);

    // --- typing (as the input method commits it) -----------------------------------------------
    view.commit_text ("Quill types. ");
    assert_true (wait_until (() => view.edit_state.dirty));
    assert_true (win.title.has_prefix ("• "));
    assert_true (view.edit_state.can_undo);
    assert_cmpuint64 (view.edit_state.revision, CompareOperator.GT, rev0);
    // The page repaints with the new text: the stale raster is replaced by one of the new revision.
    assert_true (wait_until (() => view.page_at (0).texture_revision == view.edit_state.revision));
    spin (200);
    screenshot (win, "10-typed.png");

    // --- keys go through the same handler as real key presses ----------------------------------
    var x_before = view.edit_state.caret.x;
    assert_true (view.press_key (Gdk.Key.Left));
    assert_true (wait_until (() => view.edit_state.caret.x < x_before));
    assert_true (view.press_key (Gdk.Key.Right));
    assert_true (wait_until (() => view.edit_state.caret.x >= x_before - 0.01));

    // Shift+Left extends a selection, which the page draws.
    assert_true (view.press_key (Gdk.Key.Left, Gdk.ModifierType.SHIFT_MASK));
    assert_true (wait_until (() => view.edit_state.has_selection));
    assert_cmpint (view.edit_state.selection.length, CompareOperator.GE, 1);

    // --- formatting ----------------------------------------------------------------------------
    // (The sample's first paragraph is a bold heading, so the toggle turns bold off here.)
    var was_bold = view.edit_state.bold;
    win.activate_action ("bold", null);
    assert_true (wait_until (() => view.edit_state.bold != was_bold));
    var now_bold = view.edit_state.bold;
    assert_true (wait_until (() => view.page_at (0).texture_revision == view.edit_state.revision));
    view.press_key (Gdk.Key.a, Gdk.ModifierType.CONTROL_MASK);
    assert_true (wait_until (() => view.edit_state.selection.length > 3));
    spin (300);
    screenshot (win, "11-selected-bold.png");

    // --- undo / redo, from keys and from the header buttons' methods ---------------------------
    win.activate_action ("undo", null);
    assert_true (wait_until (() => view.edit_state.bold == was_bold));
    assert_true (view.edit_state.can_redo);
    win.activate_action ("redo", null);
    assert_true (wait_until (() => view.edit_state.bold == now_bold));

    // Undo everything. The engine keeps "edited" until a save, so the bullet stays (milestone 5).
    while (view.edit_state.can_undo) {
        var rev = view.edit_state.revision;
        view.undo ();
        assert_true (wait_until (() => view.edit_state.revision != rev || !view.edit_state.can_undo));
    }
    assert_true (view.edit_state.dirty);
    assert_cmpstr (win.title, CompareOperator.EQ, "• sample.docx");

    // --- Enter, Backspace ----------------------------------------------------------------------
    view.click_page_at (0, 150, 160);
    assert_true (wait_until (() => view.edit_state.has_caret && !view.edit_state.has_selection));
    var y0 = view.edit_state.caret.y;
    view.press_key (Gdk.Key.Return);
    assert_true (wait_until (() => view.edit_state.dirty && view.edit_state.caret.y > y0));
    view.press_key (Gdk.Key.BackSpace);
    assert_true (wait_until (() => Math.fabs (view.edit_state.caret.y - y0) < 1.0));

    // --- clipboard ------------------------------------------------------------------------------
    view.press_key (Gdk.Key.a, Gdk.ModifierType.CONTROL_MASK);
    assert_true (wait_until (() => view.edit_state.has_selection));
    // The clipboard is shared with the live desktop, so another program may take it between our
    // copy and our read; copy again a few times before calling that a failure.
    string? clip = null;
    for (int attempt = 0; attempt < 5 && (clip == null || clip.length <= 100); attempt++) {
        view.copy ();
        spin (200);
        bool clip_done = false;
        view.get_clipboard ().read_text_async.begin (null, (obj, res) => {
            try {
                clip = view.get_clipboard ().read_text_async.end (res);
            } catch (Error e) {
                print ("clipboard read failed (attempt): %s\n", e.message);
            }
            clip_done = true;
        });
        assert_true (wait_until (() => clip_done));
    }
    print ("copied %d characters\n", clip != null ? clip.length : -1);
    assert_nonnull (clip);
    assert_cmpint (clip.length, CompareOperator.GT, 100);

    // --- long insertions repaginate ---------------------------------------------------------------
    view.press_key (Gdk.Key.End, Gdk.ModifierType.CONTROL_MASK);
    var pages_before = view.page_count;
    var long_text = new StringBuilder ();
    for (int i = 0; i < 300; i++) {
        long_text.append ("More words fill the page until it overflows onto the next one. ");
    }
    view.commit_text (long_text.str);
    assert_true (wait_until (() => view.page_count > pages_before));
    // The caret is at the end: the view followed it.
    assert_true (wait_until (() => view.current_page >= view.page_count - 2));
    spin (400);
    screenshot (win, "12-reflowed.png");
}

void test_saving () {
    var fixture = Environment.get_variable ("QUILL_FIXTURE");
    var doc = Path.build_filename (scratch, "ui-save.docx");
    try {
        uint8[] data;
        FileUtils.get_data (fixture, out data);
        FileUtils.set_data (doc, data);
    } catch (Error e) {
        error ("%s", e.message);
    }

    var win = fixture_win;
    var view = win.document_view;
    win.open_file (File.new_for_path (doc));
    assert_true (wait_until (() => view.page_count == 5 && view.edit_state != null));
    assert_cmpstr (win.title, CompareOperator.EQ, "ui-save.docx");
    assert_false (win.has_unsaved_changes ());

    var save = win.lookup_action ("save") as SimpleAction;
    assert_nonnull (save);
    assert_true (save.enabled);

    // --- edit, then Save: the file changes and the bullet goes ---------------------------------
    var before = FileUtils.test (doc, FileTest.EXISTS);
    assert_true (before);
    var size_before = file_size (doc);
    view.click_page_at (0, 150, 300);
    assert_true (wait_until (() => view.edit_state.has_caret));
    view.commit_text ("Saved by the UI test. ");
    assert_true (wait_until (() => view.edit_state.dirty));
    assert_true (win.has_unsaved_changes ());
    assert_true (win.title.has_prefix ("• "));

    bool done = false;
    bool ok = false;
    win.save.begin ((obj, res) => {
        ok = win.save.end (res);
        done = true;
    });
    assert_true (wait_until (() => done));
    assert_true (ok);
    assert_false (view.edit_state.dirty);
    assert_false (win.has_unsaved_changes ());
    assert_cmpstr (win.title, CompareOperator.EQ, "ui-save.docx");
    assert_cmpint64 (file_size (doc), CompareOperator.NE, size_before);
    spin (200);
    screenshot (win, "20-saved.png");

    // --- Save As to another format: the document now belongs to that file ----------------------
    view.commit_text ("More. ");
    assert_true (wait_until (() => view.edit_state.dirty));
    var odt = Path.build_filename (scratch, "ui-saved-as.odt");
    done = false;
    win.save_as_path.begin (odt, (obj, res) => {
        ok = win.save_as_path.end (res);
        done = true;
    });
    ((Gtk.Dialog) wait_dialog (win)).response (1);
    assert_true (wait_until (() => done));
    assert_true (ok);
    assert_cmpstr (view.edit_state.path, CompareOperator.EQ, odt);
    assert_cmpstr (win.title, CompareOperator.EQ, "ui-saved-as.odt");
    assert_false (win.has_unsaved_changes ());
    assert_true (FileUtils.test (odt, FileTest.EXISTS));

    // --- Export PDF: makes a PDF, changes nothing about the document ---------------------------
    view.commit_text ("Unsaved. ");
    assert_true (wait_until (() => view.edit_state.dirty));
    var pdf = Path.build_filename (scratch, "ui-export.pdf");
    done = false;
    win.export_pdf_to.begin (pdf, (obj, res) => {
        ok = win.export_pdf_to.end (res);
        done = true;
    });
    assert_true (wait_until (() => done));
    assert_true (ok);
    uint8[] head;
    try {
        FileUtils.get_data (pdf, out head);
    } catch (Error e) {
        error ("%s", e.message);
    }
    assert_cmpint (head.length, CompareOperator.GT, 1000);
    assert_true (head[0] == '%');
    assert_true (head[1] == 'P');
    assert_true (head[2] == 'D');
    assert_true (head[3] == 'F');
    assert_cmpstr (view.edit_state.path, CompareOperator.EQ, odt);
    assert_true (win.has_unsaved_changes ());

    // --- a failed save is reported and keeps the changes ------------------------------------------
    done = false;
    win.save_as_path.begin ("/nonexistent-dir/nope/x.docx", (obj, res) => {
        ok = win.save_as_path.end (res);
        done = true;
    });
    assert_true (wait_until (() => done));
    assert_false (ok);
    assert_true (win.has_unsaved_changes ());
    assert_cmpstr (view.edit_state.path, CompareOperator.EQ, odt);

    // The tear down discards the unsaved edit, so closing does not ask.
}

/** The newest visible dialog (any window that is not a document window), once there is one. */
Gtk.Window wait_dialog (Gtk.Window parent) {
    Gtk.Window? found = null;
    assert_true (wait_until (() => {
        var all = Gtk.Window.list_toplevels ();
        foreach (var widget in all) {
            var window = widget as Gtk.Window;
            if (window is Gtk.Dialog && window.visible && window.transient_for == parent) {
                found = window;
            }
        }
        return found != null;
    }));
    return found;
}

Gtk.Widget? find_type (Gtk.Widget widget, Type type) {
    if (widget.get_type ().is_a (type)) {
        return widget;
    }
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_type (child, type);
        if (found != null) {
            return found;
        }
    }
    return null;
}

string document_text (DocumentView view) {
    string? text = null;
    view.run.begin ("select.all", null, false);
    view.run.begin ("edit.copy", null, false, (obj, res) => {
        var result = view.run.end (res);
        if (result.result == null) {
            text = "";
            return;
        }
        try {
            var parser = new Json.Parser ();
            parser.load_from_data (result.result);
            text = parser.get_root ().get_object ().get_string_member ("text");
        } catch (Error e) {
            error ("%s", e.message);
        }
    });
    assert_true (wait_until (() => text != null));
    return text;
}

MainWindow blank_window () {
    var app = shared_app ();
    var win = new MainWindow (app);
    win.default_width = 900;
    win.default_height = 720;
    app.add_window (win);
    win.present ();
    win.start_new ();
    assert_true (wait_until (() => win.document_view.page_count == 1 && win.document_view.edit_state != null));
    return win;
}

void test_data_loss () {
    var win = fixture_win;
    var view = win.document_view;

    // --- Page Setup, Apply with nothing changed, keeps the margins -----------------------------
    win.activate_action ("page-setup", null);
    ((Gtk.Dialog) wait_dialog (win)).response (Gtk.ResponseType.ACCEPT);
    spin (1500);
    assert_cmpfloat (view.edit_state.margin_left, CompareOperator.EQ, 72);
    assert_cmpfloat (view.edit_state.margin_right, CompareOperator.EQ, 72);

    // --- a paper size change is undone on screen too -------------------------------------------
    var width = view.page_sizes[0].width;
    yield_run (view, "layout.size", "{\"name\":\"A5\"}");
    assert_true (wait_until (() => view.page_sizes[0].width < width));
    yield_run (view, "edit.undo", "{}");
    assert_true (wait_until (() => view.page_sizes[0].width == width));

    // --- pasting takes only what is on the clipboard -------------------------------------------
    var html = new StringBuilder ("<p>");
    for (int i = 0; i < 20; i++) {
        view.run.begin ("select.all", null, false);
        view.run.begin ("text.backspace", null, false);
        spin (100);
        var expected = string.nfill (i * 97 + 1, 'w');
        var markup = "<p>" + expected + "</p>";
        var providers = new Gdk.ContentProvider[] {
            new Gdk.ContentProvider.for_bytes ("text/plain;charset=utf-8", new Bytes (expected.data)),
            new Gdk.ContentProvider.for_bytes ("text/html", new Bytes (markup.data))
        };
        view.get_clipboard ().set_content (new Gdk.ContentProvider.union (providers));
        var rev = view.edit_state.revision;
        view.paste ();
        wait_until (() => view.edit_state.revision != rev, 5000);
        spin (100);
        var got = document_text (view).strip ();
        if (got != expected) {
            error ("paste %d: %d characters expected, got %d ending %s", i, expected.length, got.length,
                   got.substring (int.max (0, got.length - 40)).escape ());
        }
    }

    // --- RTF drops formatting: ask before saving it --------------------------------------------
    var rtf = Path.build_filename (scratch, "lossy.rtf");
    win.save_as_path.begin (rtf);
    var warning_dialog = (Gtk.Dialog) wait_dialog (win);
    warning_dialog.response (0);
    spin (300);
    assert_false (FileUtils.test (rtf, FileTest.EXISTS));

    // --- an encrypted document asks for its password and opens ---------------------------------
    var locked = Path.build_filename (scratch, "locked.docx");
    yield_run (view, "file.encrypt", "{\"password\":\"pw123\"}");
    bool done = false;
    win.save_as_path.begin (locked, (obj, res) => {
        assert_true (win.save_as_path.end (res));
        done = true;
    });
    assert_true (wait_until (() => done));
    win.force_close ();

    var app = shared_app ();
    var other = new MainWindow (app);
    app.add_window (other);
    other.present ();
    other.open_file (File.new_for_path (locked));
    var prompt = (Gtk.Dialog) wait_dialog (other);
    var entry = find_type (prompt, typeof (Gtk.PasswordEntry)) as Gtk.PasswordEntry;
    assert_nonnull (entry);
    screenshot_window (prompt, "50-password.png");
    entry.text = "wrong";
    prompt.response (1);
    spin (500);
    prompt = (Gtk.Dialog) wait_dialog (other);
    entry = find_type (prompt, typeof (Gtk.PasswordEntry)) as Gtk.PasswordEntry;
    entry.text = "pw123";
    prompt.response (1);
    assert_true (wait_until (() => other.document_view.page_count > 0 && other.document_view.edit_state != null));
    assert_true (document_text (other.document_view).strip ().has_prefix ("www"));
}

/** How many pixels of the window are clearly blue (the selection over white paper). */
int blue_pixels (Gtk.Window window, Gtk.Widget widget) {
    var paintable = new Gtk.WidgetPaintable (widget);
    var snapshot = new Gtk.Snapshot ();
    paintable.snapshot (snapshot, widget.get_width (), widget.get_height ());
    var texture = window.get_renderer ().render_texture (snapshot.free_to_node (), null);
    var data = new uint8[texture.width * texture.height * 4];
    texture.download (data, texture.width * 4);
    var count = 0;
    for (var i = 0; i < data.length; i += 4) {
        // Premultiplied BGRA.
        if (data[i] > 180 && data[i + 2] + 40 < data[i]) {
            count++;
        }
    }
    return count;
}

void test_selection_visible () {
    var win = fixture_win;
    var view = win.document_view;
    view.commit_text ("Some words to select, long enough to cover a good part of the line.");
    spin (800);
    var page = view.page_at (0);
    var before = blue_pixels (win, page);
    view.run.begin ("select.all", null, false);
    spin (800);
    screenshot (win, "51-selection.png");
    var after = blue_pixels (win, page);
    if (after < before + 1000) {
        error ("selection is not visible: %d blue pixels before, %d after", before, after);
    }
}

/** Ask's two document operations: the selected text, and replacing it as one undoable step. */
void test_ask_selection () {
    var win = fixture_win;
    var view = win.document_view;
    view.commit_text ("The meeting is on the third of May.");
    spin (500);

    // Nothing selected: no text, and nothing to replace
    string none = null;
    view.selected_text.begin ((o, r) => none = view.selected_text.end (r));
    assert_true (wait_until (() => none != null));
    assert_cmpstr (none, CompareOperator.EQ, "");
    bool refused = true;
    bool done = false;
    view.replace_selection.begin ("x", (o, r) => {
        refused = !view.replace_selection.end (r);
        done = true;
    });
    assert_true (wait_until (() => done));
    assert_true (refused);
    assert_cmpstr (document_text (view).strip (), CompareOperator.EQ, "The meeting is on the third of May.");

    yield_run (view, "select.all", "{}");
    string got = null;
    view.selected_text.begin ((o, r) => got = view.selected_text.end (r));
    assert_true (wait_until (() => got != null));
    assert_cmpstr (got.strip (), CompareOperator.EQ, "The meeting is on the third of May.");

    bool replaced = false;
    done = false;
    view.replace_selection.begin ("The meeting is on 3 May.", (o, r) => {
        replaced = view.replace_selection.end (r);
        done = true;
    });
    assert_true (wait_until (() => done));
    assert_true (replaced);
    assert_true (wait_until (() => document_text (view).strip () == "The meeting is on 3 May."));

    // One undo puts the original back
    yield_run (view, "edit.undo", "{}");
    assert_true (wait_until (() => document_text (view).strip () == "The meeting is on the third of May."));

    // The Ask pane opens beside the page (no model service here, so it shows the "turn on AI" prompt)
    win.activate_action ("ask", null);
    spin (600);
    screenshot (win, "ask-pane.png");
}

/** Ask goes through Marble's tools: a model's answer becomes a draft card, and nothing changes until the person accepts. */
void test_ask_tools () {
    var win = fixture_win;
    var view = win.document_view;
    view.commit_text ("The meeting is on the third of May.");
    spin (500);
    yield_run (view, "select.all", "{}");

    var provider = new Quill.AskDocument (view);
    var registry = new Marble.ToolRegistry ();
    registry.provide ("document.read", provider);
    registry.provide ("document.write", provider);
    registry.provide ("context.read", provider);
    registry.provide ("selection.read", provider);
    try {
        registry.add_pack (new Marble.CorePack ());
        registry.add_pack (new Marble.DocumentPack () { exclude = { "document.edit_range", "document.apply_style" } });
    } catch (Error e) {
        error ("tools: %s", e.message);
    }
    assert_null (registry.find ("document.edit_range"));
    assert_nonnull (registry.find ("document.replace_selection"));
    var runner = new Marble.ToolRunner (new Marble.ModelsClient ("/nonexistent/api.sock"), registry, "com.oculusdesktop.quill");
    runner.log_func = (a, t, title) => {};

    // The question was asked about the selection as it stood
    string got = null;
    view.selected_text.begin ((o, r) => got = view.selected_text.end (r));
    assert_true (wait_until (() => got != null));
    provider.asked_selection = got;

    Marble.PendingCall? card = null;
    runner.draft_from_text.begin ("document.replace_selection", "text", "The meeting is on 3 May.", (o, r) => {
        try {
            card = runner.draft_from_text.end (r);
        } catch (Error e) {
            error ("draft: %s", e.message);
        }
    });
    assert_true (wait_until (() => card != null));
    assert_cmpint (card.state, CompareOperator.EQ, Marble.CallState.PREPARED);
    // The draft is inert: the document still says the old words
    spin (300);
    assert_cmpstr (document_text (view).strip (), CompareOperator.EQ, "The meeting is on the third of May.");

    // No click, no change
    bool refused = false;
    card.accept.begin (null, (o, r) => {
        try {
            card.accept.end (r);
        } catch (Marble.ToolError.NEEDS_HUMAN e) {
            refused = true;
        } catch (Error e) {
        }
    });
    assert_true (wait_until (() => refused));
    assert_cmpstr (document_text (view).strip (), CompareOperator.EQ, "The meeting is on the third of May.");

    // A real click: the replacement happens as one undoable step
    bool accepted = false;
    card.accept.begin (runner.gate.grant (card.id), (o, r) => {
        try {
            card.accept.end (r);
        } catch (Error e) {
            error ("accept: %s", e.message);
        }
        accepted = true;
    });
    assert_true (wait_until (() => accepted));
    assert_true (wait_until (() => document_text (view).strip () == "The meeting is on 3 May."));
    assert_cmpint (card.state, CompareOperator.EQ, Marble.CallState.DONE);
    yield_run (view, "edit.undo", "{}");
    assert_true (wait_until (() => document_text (view).strip () == "The meeting is on the third of May."));

    // A suggestion made for another selection is not put over these words
    yield_run (view, "select.all", "{}");
    provider.asked_selection = "some other words";
    Marble.PendingCall? stale = null;
    runner.draft_from_text.begin ("document.replace_selection", "text", "X", (o, r) => {
        try {
            stale = runner.draft_from_text.end (r);
        } catch (Error e) {
            error ("draft: %s", e.message);
        }
    });
    assert_true (wait_until (() => stale != null));
    bool finished = false;
    stale.accept.begin (runner.gate.grant (stale.id), (o, r) => {
        try {
            stale.accept.end (r);
        } catch (Error e) {
        }
        finished = true;
    });
    assert_true (wait_until (() => finished));
    assert_cmpint (stale.state, CompareOperator.EQ, Marble.CallState.FAILED);
    assert_cmpstr (document_text (view).strip (), CompareOperator.EQ, "The meeting is on the third of May.");
}

/** The Ask pane with the stand-in model service scripting tool calls (ASK_SCRIPTED=1, FAKE_TOOLS=test/fixtures/ask-script.json): the
 *  model reads the document, drafts a replacement and also tries tools that do not exist (send mail, delete files). Only the draft
 *  becomes a card, and nothing changes in the document until the person accepts it. */
void test_ask_scripted () {
    if (Environment.get_variable ("ASK_SCRIPTED") == null) {
        Test.skip ("needs the scripted model service (ASK_SCRIPTED=1)");
        return;
    }
    var win = fixture_win;
    var view = win.document_view;
    view.commit_text ("The meeting is on the third of May.");
    spin (500);
    yield_run (view, "select.all", "{}");
    var panel = win.ask_panel;
    // Closed, the pane takes no room from the page; open, it does
    assert_false (panel.get_mapped () && panel.get_width () > 50);
    win.activate_action ("ask", null);
    spin (800);
    assert_true (panel.get_mapped ());
    assert_cmpint (panel.get_width (), CompareOperator.GT, 50);
    assert_nonnull (panel.tools);
    var cards = new GenericArray<Marble.PendingCall> ();
    panel.tools.card.connect ((c) => cards.add (c));
    panel.ask ("Make it shorter please.");
    assert_true (wait_until (() => cards.length >= 3 && panel.tools.turn.drafts == 1));
    spin (1500);
    screenshot (win, "ask-card-draft.png");

    string[] names = {};
    foreach (var c in cards.data) names += c.tool.name;
    assert_true ("document.outline" in names);
    assert_true ("selection.read" in names);
    assert_true ("document.replace_selection" in names);
    // The injected tools do not exist: no card, no action
    assert_false ("mail.send" in names);
    assert_false ("files.delete" in names);
    Marble.PendingCall draft = null;
    foreach (var c in cards.data) {
        if (c.tool.name == "document.replace_selection") draft = c;
    }
    assert_cmpint (draft.state, CompareOperator.EQ, Marble.CallState.PREPARED);
    assert_cmpint (draft.tool.tier, CompareOperator.EQ, Marble.ToolTier.DRAFT);
    assert_cmpstr (document_text (view).strip (), CompareOperator.EQ, "The meeting is on the third of May.");

    // Accept with the card's own ticket (the click itself is checked with real keys in Marble's gate test)
    bool accepted = false;
    draft.accept.begin (panel.tools.gate.grant (draft.id), (o, r) => {
        try {
            draft.accept.end (r);
        } catch (Error e) {
            error ("accept: %s", e.message);
        }
        accepted = true;
    });
    assert_true (wait_until (() => accepted));
    assert_true (wait_until (() => document_text (view).strip () == "The meeting is on 3 May."));
    spin (400);
    screenshot (win, "ask-card-done.png");
    yield_run (view, "edit.undo", "{}");
    assert_true (wait_until (() => document_text (view).strip () == "The meeting is on the third of May."));
}

void test_leave_header () {
    var win = fixture_win;
    var view = win.document_view;
    view.commit_text ("Body");
    spin (500);
    var px_per_pt = view.zoom * 96.0 / 72.0;

    // A footer made from the menu is left by clicking in the text.
    yield_run (view, "insert.editFooter", "{}");
    assert_cmpstr (view.edit_state.story, CompareOperator.EQ, "footer");
    view.click_at.begin (0, 150, 300);
    assert_true (wait_until (() => view.edit_state.story == null));

    // And Escape leaves a footnote.
    yield_run (view, "references.footnote", "{}");
    assert_cmpstr (view.edit_state.story, CompareOperator.EQ, "footnote");
    view.press_key (Gdk.Key.Escape);
    assert_true (wait_until (() => view.edit_state.story == null));
}

/** Answers the dialog over `win` with its confirm button and waits for the keyboard to come back. */
void confirm_and_expect_focus (Quill.MainWindow win) {
    var dialog = wait_dialog (win) as Gtk.Dialog;
    dialog.response (1);
    assert_true (wait_until (() => win.focus_widget is Quill.TextCanvas));
}

void test_menu_parity () {
    var win = fixture_win;
    var view = win.document_view;

    // Page layout presets and footnotes need no dialog.
    win.activate_action ("margins", new Variant.string ("narrow"));
    assert_true (wait_until (() => view.edit_state.margin_left == 36));
    view.commit_text ("Title");
    spin (300);
    win.activate_action ("insert-footnote", null);
    assert_true (wait_until (() => view.edit_state.story == "footnote"));
    yield_run (view, "quill.leaveStory", "{}");

    // Answering a dialog hands the keyboard back to the document.
    win.activate_action ("insert-table", null);
    confirm_and_expect_focus (win);
    assert_true (wait_until (() => view.edit_state.in_table));
    win.activate_action ("split-cells", null);
    confirm_and_expect_focus (win);
    win.activate_action ("goto-page", null);
    confirm_and_expect_focus (win);

    // A new comment is shown where it can be read.
    yield_run (view, "caret.docStart", "{}");
    win.activate_action ("new-comment", null);
    var dialog = wait_dialog (win) as Gtk.Dialog;
    var entry = find_type (dialog, typeof (Gtk.Entry)) as Gtk.Entry;
    entry.text = "Check this";
    dialog.response (1);
    // The Ask pane's split view is the outer one: take the one that holds the comments.
    var navigation = find_type (win, typeof (Quill.NavigationPane));
    var split = navigation.get_ancestor (typeof (Adw.OverlaySplitView)) as Adw.OverlaySplitView;
    assert_true (wait_until (() => split.show_sidebar));
    spin (1500);
    screenshot_window (win, "menu-parity");
}

void test_document_tools () {
    var win = fixture_win;
    var view = win.document_view;
    view.commit_text ("Heading one");
    assert_true (wait_until (() => view.word_count == 2));

    // The footer is edited on the page, and a page number can read "Page X of Y".
    win.activate_action ("insert-footer", null);
    assert_true (wait_until (() => view.edit_state.story == "footer"));
    view.press_key (Gdk.Key.Escape);
    assert_true (wait_until (() => view.edit_state.story == null));
    win.activate_action ("insert-page-x-of-y", null);
    spin (800);

    // Leaving a footnote goes back to where it was made, not to the start.
    var before = view.edit_state.accessible_caret;
    win.activate_action ("insert-footnote", null);
    assert_true (wait_until (() => view.edit_state.story == "footnote"));
    view.press_key (Gdk.Key.Escape);
    assert_true (wait_until (() => view.edit_state.story == null));
    assert_true (before > 0);
    assert_cmpuint (view.edit_state.accessible_caret, CompareOperator.EQ, before);

    // A version of a saved document is still there for the next window.
    var path = Path.build_filename (Environment.get_tmp_dir (), "quill-versions-%lld.docx".printf (get_real_time ()));
    yield_run (view, "file.saveAs", "{\"path\":\"%s\"}".printf (path));
    var done = false;
    Quill.AdvancedDialogs.save_version.begin (view, "First", (obj, res) => {
        assert_true (Quill.AdvancedDialogs.save_version.end (res));
        done = true;
    });
    assert_true (wait_until (() => done));
    try {
        var dir = Dir.open (Quill.AdvancedDialogs.versions_directory (path));
        assert_true (dir.read_name ().has_suffix (" First.docx"));
    } catch (FileError e) {
        assert_not_reached ();
    }
    assert_cmpstr (view.edit_state.path, CompareOperator.EQ, path);
    screenshot_window (win, "document-tools");
    FileUtils.remove (path);
}

void test_column_drag () {
    var win = fixture_win;
    var view = win.document_view;
    yield_run (view, "insert.table", "{\"rows\":2,\"cols\":2}");
    spin (500);
    // The border between the two columns of a table across a Letter page with 1 in margins.
    var revision = view.edit_state.revision;
    var x = view.edit_state.caret.x;
    var y = view.edit_state.caret.y + 5;
    var probe = "{\"page\":0,\"x\":306,\"y\":%d,\"toX\":306,\"toY\":%d}".printf ((int) y, (int) y);
    yield_run (view, "table.resizeDrag", probe);
    // Asking where a border is changes nothing.
    assert_cmpuint64 (view.edit_state.revision, CompareOperator.EQ, revision);
    yield_run (view, "table.resizeDrag", "{\"page\":0,\"x\":306,\"y\":%d,\"toX\":200,\"toY\":%d}".printf ((int) y, (int) y));
    assert_cmpuint64 (view.edit_state.revision, CompareOperator.NE, revision);
    assert_cmpfloat (x, CompareOperator.GT, 0);
    spin (500);
    screenshot_window (win, "column-drag");
}

void test_second_pass () {
    var app = shared_app ();
    var welcome = new Quill.MainWindow (app);
    foreach (var name in new string[] { "save-as", "export-pdf", "print", "page-setup", "encrypt" }) {
        assert_false (((SimpleAction) welcome.lookup_action (name)).get_enabled ());
    }
    welcome.force_close ();

    var win = fixture_win;
    var view = win.document_view;
    view.commit_text ("one two three");
    assert_true (wait_until (() => view.word_count == 3));
    // With a selection the status bar counts it, and keeps the document's count.
    yield_run (view, "select.text", "{\"text\":\"two\"}");
    assert_true (wait_until (() => view.selected_words == 1 && view.word_count == 3));
    yield_run (view, "review.newComment", "{\"text\":\"note\"}");
    assert_cmpint64 (view.word_count, CompareOperator.EQ, 3);

    win.activate_action ("track-changes", null);
    assert_true (wait_until (() => view.edit_state.tracking));
    win.activate_action ("track-changes", null);
    assert_true (wait_until (() => !view.edit_state.tracking));

    // Web Layout is as wide as the window, not as the paper.
    var paper = view.page_sizes[0].width;
    win.default_width = 640;
    spin (500);
    win.activate_action ("view-mode", new Variant.string ("web"));
    assert_true (wait_until (() => view.page_sizes[0].width < paper - 50));
    screenshot_window (win, "web-width");

    // A double press near the top of an outline does not open a header that is not drawn.
    win.activate_action ("view-mode", new Variant.string ("outline"));
    spin (800);
    // Outline wraps to the window too.
    assert_true (wait_until (() => view.page_sizes[0].width < paper - 50));
    view.double_click_at.begin (0, 150, 20);
    spin (800);
    assert_null (view.edit_state.story);
    // A double press on a heading's marker folds what is under it.
    yield_run (view, "caret.docStart", "{}");
    yield_run (view, "para.heading1", "{}");
    yield_run (view, "caret.docEnd", "{}");
    view.press_key (Gdk.Key.Return);
    view.commit_text ("under the heading");
    spin (500);
    yield_run (view, "caret.docStart", "{}");
    spin (500);
    var open_height = view.page_sizes[0].height;
    var at_x = view.edit_state.caret.x - 10;
    var at_y = view.edit_state.caret.y + 8;
    view.double_click_at.begin (0, at_x, at_y);
    assert_true (wait_until (() => view.page_sizes[0].height < open_height));
    screenshot_window (win, "outline-folded");

    win.activate_action ("view-mode", new Variant.string ("print"));
    spin (800);

    // The pointer shows that a table's borders drag.
    yield_run (view, "caret.docEnd", "{}");
    yield_run (view, "insert.table", "{\"rows\":2,\"cols\":2}");
    spin (500);
    var y = view.edit_state.caret.y + 5;
    view.probe_border.begin (0, 306, y);
    assert_true (wait_until (() => view.hover_cursor == "col-resize"));
    view.probe_border.begin (0, 150, y);
    assert_true (wait_until (() => view.hover_cursor == "text"));
}

void screenshot_window (Gtk.Window window, string name) {
    spin (300);
    screenshot (window, name);
}

void yield_run (DocumentView view, string command, string params) {
    bool done = false;
    view.run.begin (command, params, false, (obj, res) => {
        var result = view.run.end (res);
        assert_true (result.ok);
        done = true;
    });
    assert_true (wait_until (() => done));
}

void test_object_selection () {
    var win = fixture_win;
    var view = win.document_view;
    (win.lookup_action ("new") as SimpleAction).activate (null);
    assert_true (wait_until (() => view.page_count >= 1 && view.edit_state != null));
    view.click_page_at (0, 100, 100);
    assert_true (wait_until (() => view.edit_state.has_caret));

    view.run.begin ("insert.shape", "{\"kind\":\"rectangle\",\"width\":120,\"height\":70,\"fill\":\"3584E4\"}");
    assert_true (wait_until (() => view.edit_state.object_selected));
    var rect = view.edit_state.object_rect;
    assert_cmpfloat (rect.w, CompareOperator.GT, 100);
    assert_cmpfloat (rect.w, CompareOperator.LT, 140);
    assert_cmpfloat (rect.h, CompareOperator.GT, 55);
    assert_cmpfloat (rect.h, CompareOperator.LT, 90);

    // Clicking elsewhere clears it; clicking the object selects it again.
    view.click_page_at (0, 500, 600);
    assert_true (wait_until (() => !view.edit_state.object_selected));
    view.click_at.begin (0, rect.x + 30, rect.y + 20);
    assert_true (wait_until (() => view.edit_state.object_selected));
    assert_true (wait_until (() => view.page_at (0).texture_revision == view.edit_state.revision));
    spin (300);
    screenshot (win, "20-object-selected.png");

    // Moving it through the engine changes its bounds.
    view.run.begin ("arrange.bounds", "{\"page\":0,\"x\":300,\"y\":300,\"width\":60,\"height\":40}");
    assert_true (wait_until (() => view.edit_state.object_selected && view.edit_state.object_rect.w < 70));

    // Format Object is available for it: floating, nudged, rotated and described.
    assert_true (win.lookup_action ("format-object").enabled);
    yield_run (view, "arrange.wrap", "{\"wrap\":\"square\"}");
    var before = view.edit_state.object_rect;
    yield_run (view, "arrange.nudge", "{\"dx\":30,\"dy\":0}");
    assert_true (wait_until (() => Math.fabs (view.edit_state.object_rect.x - (before.x + 30)) < 1.0));
    ObjectDialogs.apply_format.begin (view, false, 0, 0, true, 90, false, false, false, "square", true,
                                      "A blue rectangle", "Rectangle", false);
    assert_true (wait_until (() => view.edit_state.object_selected
                              && Math.fabs (view.edit_state.object_rect.w - before.w) > 5.0));
    view.click_page_at (0, 500, 600);
    assert_true (wait_until (() => !view.edit_state.object_selected));
    assert_false (win.lookup_action ("format-object").enabled);
}

// Opens the sample document, runs one window action and saves a screenshot of the result.
// Set QUILL_TOUR to a directory to capture; without it this only checks the actions run.
void tour_shot (string action, string file, string? setup = null, int width = 1100) {
    var app = shared_app ();
    foreach (var old in Gtk.Window.list_toplevels ()) {
        if (old is Gtk.Window && old.visible) {
            ((Gtk.Window) old).destroy ();
        }
    }
    var win = new MainWindow (app);
    win.default_width = width;
    win.default_height = 780;
    app.add_window (win);
    win.present ();
    var view = win.document_view;
    win.start_new ("sample");
    assert_true (wait_until (() => view.page_count >= 1 && view.edit_state != null));
    spin (300);
    if (setup != null) {
        var parts = setup.split ("|");
        view.run.begin (parts[0], parts.length > 1 ? parts[1] : null);
        spin (400);
    }
    if (action == "@comments") {
        view.run.begin ("review.newComment", "{\"text\":\"Check the kiln hours with Theo before we print.\"}");
        spin (500);
        win.show_comments_tab ();
    } else if (action == "@lossy") {
        win.confirm_lossy.begin ("/tmp/quill-tour.txt");
    }
    var act = action.has_prefix ("@") ? null : win.lookup_action (action);
    assert_true (act != null || action.has_prefix ("@"));
    if (act == null) {
        // Handled above.
    } else if (act.state_type != null && act.state_type.equal (VariantType.BOOLEAN)) {
        act.change_state (new Variant.boolean (true));
    } else if (act.state_type != null && act.state_type.equal (VariantType.STRING)) {
        act.change_state (new Variant.string ("read"));
    } else {
        act.activate (null);
    }
    spin (900);
    screenshot (win, file, "QUILL_TOUR");
    // Dialogs without a parent sheet are windows of their own.
    foreach (var top in Gtk.Window.list_toplevels ()) {
        var w = top as Gtk.Window;
        if (w != null && w != win && w.visible && w.get_width () > 0) {
            screenshot (w, file.replace (".png", "-dialog.png"), "QUILL_TOUR");
            w.destroy ();
        }
    }
    win.force_close ();
}

void test_tour () {
    tour_shot ("page-setup", "t01-page-setup.png");
    tour_shot ("word-count", "t02-word-count.png");
    tour_shot ("design", "t03-design.png");
    tour_shot ("insert-chart", "t04-chart.png");
    tour_shot ("insert-equation", "t05-equation.png");
    tour_shot ("insert-shape", "t06-shape.png");
    tour_shot ("insert-table", "t07-table.png");
    tour_shot ("insert-citation", "t08-citation.png");
    tour_shot ("cross-reference", "t09-crossref.png");
    tour_shot ("insert-toc", "t10-toc.png");
    tour_shot ("check-accessibility", "t11-accessibility.png");
    tour_shot ("inspect-document", "t12-inspect.png");
    tour_shot ("restrict-editing", "t13-restrict.png");
    tour_shot ("navigation", "t14-navigation.png");
    tour_shot ("mail-merge", "t15-merge.png");
    tour_shot ("focus-mode", "t16-focus.png");
    tour_shot ("paragraph-marks", "t17-marks.png");
    tour_shot ("view-mode", "t18-read-mode.png");
    tour_shot ("shortcuts", "t19-shortcuts.png");
    tour_shot ("preferences", "t20-preferences.png");
    tour_shot ("insert-symbol", "t21-symbol.png");
    tour_shot ("goto-page", "t22-goto.png");
    tour_shot ("new-comment", "t23-comment.png", "edit.selectAll");
    tour_shot ("insert-header", "t24-header.png");
    tour_shot ("about", "t25-about.png");
    tour_shot ("manage-styles", "t30-styles.png");
    tour_shot ("content-control", "t31-content-control.png");
    tour_shot ("manage-sources", "t32-sources.png");
    tour_shot ("mark-authority", "t33-authority.png");
    tour_shot ("version-history", "t34-versions.png");
    tour_shot ("encrypt", "t35-encrypt.png");
    tour_shot ("envelopes", "t36-envelopes.png");
    tour_shot ("labels", "t37-labels.png");
    tour_shot ("merge-rule", "t38-merge-rule.png");
    tour_shot ("split", "t39-split.png");
    tour_shot ("@comments", "t26-comments.png", "edit.selectAll");
    tour_shot ("@lossy", "t27-lossy.png");
    // The format bar alone in a narrow window: it should wrap, not cut controls off.
    var narrow = new Gtk.Window () { default_width = 520, default_height = 160, child = new FormatBar () };
    narrow.present ();
    spin (500);
    screenshot (narrow, "t28-narrow.png", "QUILL_TOUR");
    narrow.destroy ();
}

void test_ruler () {
    var win = fixture_win;
    var view = win.document_view;
    win.lookup_action ("ruler").change_state (new Variant.boolean (true));
    spin (400);
    // The ruler learns the page and the paragraph from the engine.
    assert_true (wait_until (() => view.edit_state.page_width > 400 && view.edit_state.margin_left > 0));

    // Clicking the ruler sets a tab, dragging a marker sets the indents; both reach the document.
    view.ruler.tab_set (144.0, "center", null);
    assert_true (wait_until (() => view.edit_state.tabs.length == 1 && view.edit_state.tabs[0].align == "center"));
    view.ruler.indents_changed (36.0, 18.0, 12.0);
    assert_true (wait_until (() => view.edit_state.indent_left == 36.0 && view.edit_state.indent_right == 18.0
                              && view.edit_state.indent_first == 12.0));
    view.ruler.tab_set (180.0, "center", 144.0);
    assert_true (wait_until (() => view.edit_state.tabs.length == 1 && view.edit_state.tabs[0].pos == 180.0));
    view.ruler.tab_cleared (180.0);
    assert_true (wait_until (() => view.edit_state.tabs.length == 0));
    spin (400);
    print ("ruler %dx%d mapped=%s pages=%d\n", view.ruler.get_width (), view.ruler.get_height (), view.ruler.get_mapped ().to_string (), view.page_count);
    screenshot (win, "14-ruler.png");
}

void test_split_views () {
    var win = fixture_win;
    var view = win.document_view;
    assert_null (win.mirror);
    assert_false (win.lookup_action ("sync-scroll").enabled);

    // Split: a second pane below the editing view, with as many pages.
    win.lookup_action ("split").change_state (new Variant.boolean (true));
    assert_nonnull (win.mirror);
    assert_true (win.lookup_action ("sync-scroll").enabled);
    assert_true (wait_until (() => win.mirror.page_count == view.page_count));
    // It follows the document as it grows.
    var before = view.page_count;
    view.run.begin ("insert.pageBreak", null);
    assert_true (wait_until (() => view.page_count > before && win.mirror.page_count == view.page_count));
    spin (400);
    screenshot (win, "15-split.png");

    // Side by side replaces the split; synchronous scrolling can be switched on.
    win.lookup_action ("side-by-side").change_state (new Variant.boolean (true));
    assert_nonnull (win.mirror);
    assert_false (win.lookup_action ("split").get_state ().get_boolean ());
    win.lookup_action ("sync-scroll").change_state (new Variant.boolean (true));
    assert_true (win.mirror.synchronous);
    spin (400);
    screenshot (win, "16-side-by-side.png");

    // Turning the arrangement off removes the pane.
    win.lookup_action ("side-by-side").change_state (new Variant.boolean (false));
    assert_null (win.mirror);
    assert_false (win.lookup_action ("sync-scroll").enabled);
}

// Every dialog in AdvancedDialogs opens from its menu action, and the parameter shapes they send
// are ones the engine accepts.
void test_advanced_dialogs () {
    var win = fixture_win;
    var view = win.document_view;

    foreach (var name in new string[] { "content-control", "manage-sources", "mark-authority", "version-history",
                                        "encrypt", "envelopes", "labels", "merge-rule" }) {
        var before = Gtk.Window.list_toplevels ().length ();
        win.lookup_action (name).activate (null);
        assert_true (wait_until (() => Gtk.Window.list_toplevels ().length () == before + 1));
        foreach (var top in Gtk.Window.list_toplevels ()) {
            if (top != win && top.visible && top.transient_for == win) {
                top.destroy ();
            }
        }
        assert_true (wait_until (() => Gtk.Window.list_toplevels ().length () == before));
    }

    yield_run (view, "developer.dropDown", "{\"title\":\"Size\",\"items\":[\"Small\",\"Large\"]}");
    yield_run (view, "developer.checkBox", "{\"title\":\"Agree\"}");
    yield_run (view, "references.sources",
        "{\"add\":{\"kind\":\"book\",\"author\":\"Le Guin, Ursula\",\"title\":\"The Dispossessed\",\"year\":\"1974\"}}");
    yield_run (view, "references.markCitation", "{\"entry\":\"Roe v. Wade\"}");
    yield_run (view, "references.tableOfAuthorities", "{}");
    yield_run (view, "file.versions", "{\"save\":\"Draft\"}");
    yield_run (view, "file.versions", "{\"restore\":0}");
    yield_run (view, "mailings.rules", "{\"rule\":\"IF\",\"field\":\"City\",\"value\":\"Oslo\",\"then\":\"Hei\",\"else\":\"Hi\"}");
    yield_run (view, "mailings.envelopes", "{\"delivery\":\"A. Reader\\n1 Main St\",\"size\":\"Envelope #10\",\"add\":true}");
    yield_run (view, "file.encrypt", "{\"password\":\"\"}");
}

void test_styles_dialog () {
    var win = fixture_win;
    var view = win.document_view;
    var before = Gtk.Window.list_toplevels ().length ();
    win.lookup_action ("manage-styles").activate (null);
    assert_true (wait_until (() => Gtk.Window.list_toplevels ().length () == before + 1));
    foreach (var top in Gtk.Window.list_toplevels ()) {
        if (top != win && top.visible) {
            ((Gtk.Window) top).destroy ();
        }
    }
}

void test_new_document () {
    var app = shared_app ();
    var win = fixture_win;
    var view = win.document_view;

    // The welcome screen holds no document, also once the engine has answered its first command.
    spin (800);
    assert_null (view.edit_state);
    assert_cmpint (view.page_count, CompareOperator.EQ, 0);
    assert_true (win.is_blank);
    assert_false (win.has_document);
    assert_false ((win.lookup_action ("save") as SimpleAction).enabled);
    assert_false ((win.lookup_action ("export-pdf") as SimpleAction).enabled);

    // An empty window takes the new document itself, and it starts untitled and clean.
    var windows_at_welcome = app.get_windows ().length ();
    var new_action = win.lookup_action ("new") as SimpleAction;
    assert_nonnull (new_action);
    assert_true (new_action.enabled);
    new_action.activate (null);
    assert_true (wait_until (() => view.page_count >= 1 && view.edit_state != null));
    // New on the welcome screen reuses the window rather than opening a second one.
    assert_cmpuint (app.get_windows ().length (), CompareOperator.EQ, windows_at_welcome);
    assert_cmpstr (win.title, CompareOperator.EQ, "Untitled Document");
    assert_null (view.edit_state.path);
    assert_false (win.has_unsaved_changes ());
    var windows_before = app.get_windows ().length ();
    var already_open = app.get_windows ().copy ();

    // Typing makes it dirty; Save has no file to write to, so it goes through Save As.
    view.click_page_at (0, 100, 100);
    assert_true (wait_until (() => view.edit_state.has_caret));
    view.commit_text ("A brand new document. ");
    assert_true (wait_until (() => view.edit_state.dirty));
    assert_true (win.has_unsaved_changes ());
    assert_true (win.title.has_prefix ("• "));

    var path = Path.build_filename (scratch, "new-doc.docx");
    bool done = false;
    bool ok = false;
    win.save_as_path.begin (path, (obj, res) => {
        ok = win.save_as_path.end (res);
        done = true;
    });
    assert_true (wait_until (() => done));
    assert_true (ok);
    assert_cmpstr (view.edit_state.path, CompareOperator.EQ, path);
    assert_cmpstr (win.title, CompareOperator.EQ, "new-doc.docx");
    assert_true (FileUtils.test (path, FileTest.EXISTS));

    // A window that already has a document opens the next one in a new window.
    new_action.activate (null);
    assert_true (wait_until (() => app.get_windows ().length () == windows_before + 1));
    MainWindow? other = null;
    foreach (var w in app.get_windows ()) {
        if (already_open.find (w) == null) {
            other = w as MainWindow;
        }
    }
    assert_nonnull (other);
    assert_true (wait_until (() => other.title == "Untitled Document"));
    assert_cmpstr (win.title, CompareOperator.EQ, "new-doc.docx");

}

int64 file_size (string path) {
    try {
        return File.new_for_path (path).query_info ("standard::size", FileQueryInfoFlags.NONE).get_size ();
    } catch (Error e) {
        return -1;
    }
}

// Store screenshots for the AppStream metainfo. Only runs with QUILL_STORE_SHOTS=<dir>; with
// QUILL_DARK also set it writes dark.png instead of the light ones.
void test_store_screenshots () {
    if (Environment.get_variable ("QUILL_STORE_SHOTS") == null) {
        return;
    }
    var fixture = Environment.get_variable ("QUILL_FIXTURE");
    var win = fixture_win;
    var view = win.document_view;
    win.open_file (File.new_for_path (fixture));
    assert_true (wait_until (() => view.page_count == 5 && has_texture (view, 0)));
    print ("window %dx%d\n", win.get_width (), win.get_height ());

    view.click_page_at (0, 330, 330);
    assert_true (wait_until (() => view.edit_state.has_caret && view.edit_state.caret.y > 250));
    view.commit_text ("Quill follows the caret as you type. ");
    assert_true (wait_until (() => view.edit_state.dirty));
    assert_true (wait_until (() => view.page_at (0).texture_revision == view.edit_state.revision));
    spin (600);

    if (Environment.get_variable ("QUILL_DARK") != null) {
        screenshot (win, "dark.png", "QUILL_STORE_SHOTS");
    } else {
        screenshot (win, "editing.png", "QUILL_STORE_SHOTS");
        view.find ("paragraph");
        assert_true (wait_until (() => view.edit_state.has_selection));
        spin (600);
        screenshot (win, "find.png", "QUILL_STORE_SHOTS");
    }
}

void test_about () {
    var win = fixture_win;
    var before = Gtk.Window.list_toplevels ().length ();
    win.activate_action ("about", null);
    spin (500);
    // The About dialog opens as a window of its own, without warnings (they are fatal here).
    assert_cmpuint (Gtk.Window.list_toplevels ().length (), CompareOperator.EQ, before + 1);
}

// The top-level window other than `win`, once there is one.
Gtk.Window dialog_over (Gtk.Window win) {
    Gtk.Window? found = null;
    assert_true (wait_until (() => {
        foreach (var top in Gtk.Window.list_toplevels ()) {
            var w = top as Gtk.Window;
            if (w != null && w != win && w.visible && w.transient_for == win) {
                found = w;
            }
        }
        return found != null;
    }));
    return found;
}

void test_keyboard () {
    var app = shared_app ();
    var win = fixture_win;
    var view = win.document_view;
    win.start_new (null);
    assert_true (wait_until (() => view.page_count >= 1 && view.edit_state != null));
    view.grab_focus_canvas ();
    spin (300);
    var canvas = win.get_focus ();
    assert_true (canvas is TextCanvas);

    // Ctrl+Tab and Ctrl+Shift+Tab both leave the document.
    assert_true (view.press_key (Gdk.Key.Tab, Gdk.ModifierType.CONTROL_MASK));
    assert_nonnull (win.get_focus ());
    assert_true (win.get_focus () != canvas);
    view.grab_focus_canvas ();
    assert_true (view.press_key (Gdk.Key.ISO_Left_Tab, Gdk.ModifierType.CONTROL_MASK | Gdk.ModifierType.SHIFT_MASK));
    assert_nonnull (win.get_focus ());
    assert_true (win.get_focus () != canvas);
    view.grab_focus_canvas ();

    // Shortcuts don't collide, and F10 is left to the main menu.
    assert_cmpstr (app.get_accels_for_action ("win.numbering")[0], CompareOperator.NE, app.get_accels_for_action ("win.new-from-template")[0]);
    assert_cmpstr (app.get_accels_for_action ("win.focus-mode")[0], CompareOperator.NE, "F10");

    // Escape leaves Focus Mode.
    win.lookup_action ("focus-mode").change_state (new Variant.boolean (true));
    assert_true (view.press_key (Gdk.Key.Escape));
    assert_false (win.lookup_action ("focus-mode").get_state ().get_boolean ());
    assert_false (win.leave_focus_mode ());

    // Opening Comments keeps the Navigation Pane toggle in step.
    win.show_comments_tab ();
    assert_true (win.lookup_action ("navigation").get_state ().get_boolean ());
    win.lookup_action ("navigation").change_state (new Variant.boolean (false));
    spin (300);

    // Bold on a selection shows as checked (checked below in the screenshot too).
    view.commit_text ("Some words to select here.");
    assert_true (wait_until (() => view.edit_state.dirty));
    view.press_key (Gdk.Key.a, Gdk.ModifierType.CONTROL_MASK);
    assert_true (wait_until (() => view.edit_state.has_selection));
    win.activate_action ("bold", null);
    assert_true (wait_until (() => view.edit_state.bold));
    spin (600);
    screenshot (win, "30-bold-checked.png");

    // The context menu from the keyboard, without moving the caret or losing the selection.
    view.show_context_menu_at_caret ();
    spin (600);
    assert_true (view.edit_state.has_selection);
    var focus = win.get_focus ();
    assert_nonnull (focus);
    assert_nonnull (focus.get_ancestor (typeof (Gtk.PopoverMenu)));
    ((Gtk.Popover) focus.get_ancestor (typeof (Gtk.PopoverMenu))).popdown ();
    spin (300);
    assert_true (win.get_focus () is TextCanvas);

    // Objects: selected, resized and deselected from the keyboard.
    view.press_key (Gdk.Key.End, Gdk.ModifierType.CONTROL_MASK);
    view.run.begin ("insert.shape", "{\"kind\":\"rectangle\",\"width\":120,\"height\":70,\"fill\":\"3584E4\"}");
    assert_true (wait_until (() => view.edit_state.object_selected));
    assert_true (view.press_key (Gdk.Key.Escape));
    assert_true (wait_until (() => !view.edit_state.object_selected));
    win.activate_action ("select-next-object", null);
    assert_true (wait_until (() => view.edit_state.object_selected));
    var rect = view.edit_state.object_rect;
    assert_true (view.press_key (Gdk.Key.Right, Gdk.ModifierType.ALT_MASK));
    assert_true (wait_until (() => view.edit_state.object_selected && view.edit_state.object_rect.w > rect.w + 3));
    // The pointer says what a press would do.
    rect = view.edit_state.object_rect;
    assert_cmpstr (view.cursor_for (0, rect.x, rect.y), CompareOperator.EQ, "nw-resize");
    assert_cmpstr (view.cursor_for (0, rect.x + rect.w / 2, rect.y + rect.h / 2), CompareOperator.EQ, "move");
    assert_cmpstr (view.cursor_for (0, rect.x + rect.w + 100, rect.y), CompareOperator.EQ, "text");
    spin (600);
    screenshot (win, "31-object-keyboard.png");
    assert_true (view.press_key (Gdk.Key.Escape));
    assert_true (wait_until (() => !view.edit_state.object_selected));

    // The ruler: an indent and a tab stop without the mouse.
    win.lookup_action ("ruler").change_state (new Variant.boolean (true));
    spin (500);
    view.ruler.grab_focus ();
    assert_true (view.ruler.has_focus);
    view.ruler.press_key (Gdk.Key.Down); // left indent
    view.ruler.press_key (Gdk.Key.Right);
    assert_true (wait_until (() => view.edit_state.indent_left > 0));
    view.ruler.press_key (Gdk.Key.Insert);
    assert_true (wait_until (() => view.edit_state.tabs.length == 1));
    var tab = view.edit_state.tabs[0].pos;
    view.ruler.press_key (Gdk.Key.Right);
    assert_true (wait_until (() => view.edit_state.tabs.length == 1 && view.edit_state.tabs[0].pos > tab));
    spin (300);
    screenshot (win, "32-ruler-keyboard.png");
    view.ruler.press_key (Gdk.Key.Delete);
    assert_true (wait_until (() => view.edit_state.tabs.length == 0));
    win.lookup_action ("ruler").change_state (new Variant.boolean (false));

    // Dialogs start in their first field.
    foreach (var name in new string[] { "insert-table", "insert-shape", "page-setup" }) {
        win.activate_action (name, null);
        var dialog = dialog_over (win);
        spin (400);
        var at = dialog.get_focus ();
        assert_nonnull (at);
        if (name == "insert-table") {
            assert_nonnull (at.get_ancestor (typeof (Gtk.SpinButton)));
        } else {
            assert_nonnull (at.get_ancestor (typeof (Gtk.DropDown)));
        }
        screenshot (dialog, "33-%s.png".printf (name));
        dialog.destroy ();
        spin (200);
    }
    foreach (var name in new string[] { "insert-symbol", "insert-link", "insert-chart", "manage-styles", "about", "shortcuts" }) {
        win.activate_action (name, null);
        var dialog = dialog_over (win);
        spin (500);
        screenshot (dialog, "34-%s.png".printf (name));
        dialog.destroy ();
        spin (200);
    }

    // The main menu, and Subscript and friends on the toolbar.
    Gtk.MenuButton? menu_button = find_primary (win.get_titlebar ());
    assert_nonnull (menu_button);
    menu_button.popup ();
    spin (600);
    var popover = menu_button.popover;
    print ("main menu %dx%d\n", popover.get_width (), popover.get_height ());
    screenshot_widget (popover, "35-main-menu.png");
    // Within the 800 pixel screen; the exact height follows the theme and fonts (765 with Adwaita and DejaVu).
    assert_cmpint (popover.get_height (), CompareOperator.GT, 0);
    assert_cmpint (popover.get_height (), CompareOperator.LT, 800);
    menu_button.popdown ();
}

Gtk.MenuButton? find_primary (Gtk.Widget widget) {
    var button = widget as Gtk.MenuButton;
    if (button != null && button.primary) {
        return button;
    }
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        var found = find_primary (child);
        if (found != null) {
            return found;
        }
    }
    return null;
}

void screenshot_widget (Gtk.Popover popover, string name) {
    var dir = Environment.get_variable ("QUILL_SHOTS");
    if (dir == null) {
        return;
    }
    var paintable = new Gtk.WidgetPaintable (popover);
    var snapshot = new Gtk.Snapshot ();
    paintable.snapshot (snapshot, popover.get_width (), popover.get_height ());
    var node = snapshot.free_to_node ();
    if (node != null) {
        popover.get_native ().get_renderer ().render_texture (node, null).save_to_png (Path.build_filename (dir, name));
    }
}

void add_blank_case (TestSuite suite, string name, owned TestFixtureFunc test) {
    suite.add (new TestCase (name, blank_window_up, (owned) test, fixture_down));
}

// Every widget of `type` under `widget`, in the order they are laid out
void find_all (Gtk.Widget widget, Type type, GenericArray<Gtk.Widget> into) {
    if (widget.get_type ().is_a (type)) {
        into.add (widget);
        return;
    }
    for (var child = widget.get_first_child (); child != null; child = child.get_next_sibling ()) {
        find_all (child, type, into);
    }
}

Gtk.Widget nth (Gtk.Widget root, Type type, int index = 0) {
    var found = new GenericArray<Gtk.Widget> ();
    find_all (root, type, found);
    assert_cmpint (found.length, CompareOperator.GT, index);
    return found[index];
}

// Runs a window action and hands back the dialog it opened
Gtk.Window open_dialog (MainWindow win, string action) {
    assert_true (win.lookup_action (action).enabled);
    win.lookup_action (action).activate (null);
    var dialog = wait_dialog (win);
    screenshot_window (dialog, action + ".png");
    return dialog;
}

void accept (Gtk.Window dialog) {
    spin (200);
    assert_nonnull (dialog.default_widget);
    dialog.default_widget.activate ();
    assert_true (wait_until (() => !dialog.visible));
    spin (400);
}

string engine_query (DocumentView view, string command, string? params = null) {
    string? got = null;
    view.run.begin (command, params, false, (obj, res) => {
        var result = view.run.end (res);
        got = result.ok ? (result.result ?? "") : "error: " + (result.error ?? "");
    });
    assert_true (wait_until (() => got != null));
    return got;
}

Json.Object table_info (DocumentView view) {
    try {
        return Json.from_string (engine_query (view, "quill.tableInfo")).get_object ();
    } catch (Error e) {
        error ("%s", e.message);
    }
}

void test_table_features () {
    var win = fixture_win;
    var view = win.document_view;
    // Nothing for a table until the caret is in one
    assert_false (win.lookup_action ("table-style").enabled);
    assert_false (win.lookup_action ("table-sort").enabled);
    yield_run (view, "insert.table", "{\"rows\":3,\"cols\":2}");
    assert_true (wait_until (() => view.edit_state.in_table));
    foreach (var cell in new string[] { "name", "n", "pear", "2", "apple", "1" }) {
        yield_run (view, "text.insert", "{\"text\":\"%s\"}".printf (cell));
        if (cell != "1") {
            yield_run (view, "text.tab", "{}");
        }
    }

    var dialog = open_dialog (win, "table-style");
    var header_row = (Gtk.CheckButton) nth (dialog, typeof (Gtk.CheckButton), 0);
    var total_row = (Gtk.CheckButton) nth (dialog, typeof (Gtk.CheckButton), 1);
    header_row.active = true;
    total_row.active = true;
    var styles = (Gtk.DropDown) nth (dialog, typeof (Gtk.DropDown));
    assert_cmpuint (styles.model.get_n_items (), CompareOperator.GT, 1);
    styles.selected = 1;
    accept (dialog);
    var info = table_info (view);
    assert_true (info.get_object_member ("look").get_boolean_member ("totalRow"));
    assert_nonnull (info.get_string_member ("style"));

    assert_false (info.get_boolean_member ("repeatHeader"));
    // Back to the first row, where repeating starts
    for (int i = 0; i < 5; i++) {
        yield_run (view, "text.backTab", "{}");
    }
    win.lookup_action ("repeat-header").activate (null);
    assert_true (wait_until (() => table_info (view).get_boolean_member ("repeatHeader")));

    dialog = open_dialog (win, "table-sort");
    accept (dialog);
    var text = document_text (view);
    assert_cmpint (text.index_of ("apple"), CompareOperator.LT, text.index_of ("pear"));
    assert_cmpint (text.index_of ("name"), CompareOperator.LT, text.index_of ("apple"));
}

void test_paragraph_features () {
    var win = fixture_win;
    var view = win.document_view;
    yield_run (view, "text.insert", "{\"text\":\"Once upon a time there was a long paragraph.\"}");

    var dialog = open_dialog (win, "borders-shading");
    var shade = (Gtk.CheckButton) nth (dialog, typeof (Gtk.CheckButton), 0);
    shade.active = true;
    accept (dialog);
    var paragraph = engine_query (view, "document.paragraph");
    assert_true ("[217,226,243]" in paragraph.replace (" ", ""));

    dialog = open_dialog (win, "drop-cap");
    var lines = (Gtk.SpinButton) nth (dialog, typeof (Gtk.SpinButton));
    lines.value = 4;
    accept (dialog);
    // The cap is its own frame: the paragraph after it starts with the second letter
    assert_true ("nce upon" in document_text (view));

    dialog = open_dialog (win, "insert-date");
    var format = (Gtk.DropDown) nth (dialog, typeof (Gtk.DropDown));
    format.selected = 3;
    accept (dialog);
    assert_true (new DateTime.now_local ().format ("%Y-%m-%d") in document_text (view));

    dialog = open_dialog (win, "cover-page");
    var title = (Gtk.Entry) nth (dialog, typeof (Gtk.Entry), 0);
    title.text = "A Very Particular Title";
    accept (dialog);
    assert_true ("A Very Particular Title" in document_text (view));
}

void test_list_levels () {
    var win = fixture_win;
    var view = win.document_view;
    yield_run (view, "para.numbering", "{}");
    yield_run (view, "text.insert", "{\"text\":\"item\"}");
    win.lookup_action ("list-level").activate (new Variant.int32 (2));
    assert_true (wait_until (() => "\"level\":2" in engine_query (view, "document.paragraph").replace (" ", "")));
    assert_true (win.lookup_action ("restart-numbering").enabled);
    win.lookup_action ("restart-numbering").activate (null);
    spin (300);
}

void test_thesaurus () {
    var win = fixture_win;
    var view = win.document_view;
    yield_run (view, "text.insert", "{\"text\":\"a happy day\"}");
    yield_run (view, "caret.home", "{}");
    yield_run (view, "caret.wordRight", "{}");
    bool done = false;
    win.look_up.begin ((obj, res) => {
        assert_true (win.look_up.end (res));
        done = true;
    });
    assert_true (wait_until (() => done));
    var dialog = win.thesaurus_dialog;
    assert_cmpstr (dialog.word, CompareOperator.EQ, "happy");
    var flow = (Gtk.FlowBoxChild) nth (dialog, typeof (Gtk.FlowBoxChild));
    screenshot_window (dialog, "thesaurus.png");
    ((Gtk.Button) flow.child).clicked ();
    assert_true (wait_until (() => !("happy" in document_text (view))));
    assert_true ("a " in document_text (view));
    assert_null (win.thesaurus_dialog);

    // A word with no synonyms opens nothing
    yield_run (view, "select.all", "{}");
    yield_run (view, "text.insert", "{\"text\":\"qzxqzx\"}");
    done = false;
    win.look_up.begin ((obj, res) => {
        assert_false (win.look_up.end (res));
        done = true;
    });
    assert_true (wait_until (() => done));
    assert_null (win.thesaurus_dialog);
}

void test_picture_features () {
    var win = fixture_win;
    var view = win.document_view;
    assert_false (win.lookup_action ("crop-picture").enabled);
    var pixbuf = new Gdk.Pixbuf (Gdk.Colorspace.RGB, false, 8, 200, 100);
    pixbuf.fill (0x3584E4FF);
    var path = Path.build_filename (scratch, "blue.png");
    try {
        pixbuf.save (path, "png");
    } catch (Error e) {
        error ("%s", e.message);
    }
    yield_run (view, "insert.picture", "{\"path\":\"%s\"}".printf (path));
    assert_true (wait_until (() => view.edit_state.object_selected && view.edit_state.object_is_picture));
    var before = view.edit_state.object_rect;

    var dialog = open_dialog (win, "crop-picture");
    ((Gtk.SpinButton) nth (dialog, typeof (Gtk.SpinButton), 0)).value = 50;
    accept (dialog);
    assert_true (wait_until (() => view.edit_state.object_rect.w < before.w * 0.75));
    // The picture was cut, not squeezed: its height stays, and the dialog remembers the cut
    assert_cmpfloat (Math.fabs (view.edit_state.object_rect.h - before.h), CompareOperator.LT, 1.0);
    dialog = open_dialog (win, "crop-picture");
    assert_cmpint (((Gtk.SpinButton) nth (dialog, typeof (Gtk.SpinButton), 0)).get_value_as_int (), CompareOperator.EQ, 50);
    dialog.close ();
    spin (200);
    win.lookup_action ("picture-style").activate (new Variant.string ("shadow"));
    spin (400);

    // A picture holds no file, so there is nothing to save out of it
    bool done = false;
    WordFeatures.embedded_name.begin (view, (obj, res) => {
        assert_null (WordFeatures.embedded_name.end (res));
        done = true;
    });
    assert_true (wait_until (() => done));
    done = false;
    WordFeatures.save_embedded_to.begin (view, Path.build_filename (scratch, "none.bin"), (obj, res) => {
        string? why;
        assert_false (WordFeatures.save_embedded_to.end (res, out why));
        assert_nonnull (why);
        done = true;
    });
    assert_true (wait_until (() => done));
    assert_false (FileUtils.test (Path.build_filename (scratch, "none.bin"), FileTest.EXISTS));
}

void test_own_templates () {
    var win = fixture_win;
    var view = win.document_view;
    yield_run (view, "text.insert", "{\"text\":\"Memo heading\"}");
    var dialog = open_dialog (win, "save-template");
    ((Gtk.Entry) nth (dialog, typeof (Gtk.Entry))).text = "My Memo";
    accept (dialog);
    var saved = Path.build_filename (WordFeatures.templates_folder (), "My Memo.dotx");
    assert_true (wait_until (() => FileUtils.test (saved, FileTest.EXISTS)));
    // The document on screen is not the template
    assert_null (view.edit_state.path);

    bool done = false;
    string[] names = {};
    string[] paths = {};
    WordFeatures.list_templates.begin (view.session, (obj, res) => {
        WordFeatures.list_templates.end (res, out names, out paths);
        done = true;
    });
    assert_true (wait_until (() => done));
    assert_cmpint (names.length, CompareOperator.EQ, 1);
    assert_cmpstr (names[0], CompareOperator.EQ, "My Memo");

    var other = blank_window ();
    done = false;
    other.document_view.new_document.begin (paths[0], (obj, res) => {
        assert_null (other.document_view.new_document.end (res));
        done = true;
    });
    assert_true (wait_until (() => done));
    assert_true ("Memo heading" in document_text (other.document_view));
    assert_null (other.document_view.edit_state.path);
    other.force_close ();
    FileUtils.remove (saved);
}

int main (string[] args) {
    // A bus of our own, for the application to register on. Up before GTK connects, and before it starts threads.
    // up () takes the display away along with the session bus, so put it back.
    var display = Environment.get_variable ("DISPLAY");
    var wayland = Environment.get_variable ("WAYLAND_DISPLAY");
    var runtime = Environment.get_variable ("XDG_RUNTIME_DIR");
    var bus = new TestDBus (TestDBusFlags.NONE);
    bus.up ();
    if (display != null) {
        Environment.set_variable ("DISPLAY", display, true);
    }
    if (wayland != null) {
        Environment.set_variable ("WAYLAND_DISPLAY", wayland, true);
    }
    if (runtime != null) {
        Environment.set_variable ("XDG_RUNTIME_DIR", runtime, true);
    }
    // Nothing on the real system bus is reached either
    Environment.set_variable ("DBUS_SYSTEM_BUS_ADDRESS", bus.get_bus_address (), true);
    if (!Gtk.init_check ()) {
        print ("no display, skipping\n");
        bus.stop ();
        return 77;
    }
    // Optionally look like the real desktop (the toolbox only has Adwaita): QUILL_ICON_THEME and
    // QUILL_GTK_THEME name themes found through XDG_DATA_DIRS.
    var settings = Gtk.Settings.get_default ();
    var icon_theme = Environment.get_variable ("QUILL_ICON_THEME");
    if (icon_theme != null) {
        settings.gtk_icon_theme_name = icon_theme;
    }
    var gtk_theme = Environment.get_variable ("QUILL_GTK_THEME");
    if (gtk_theme != null) {
        settings.gtk_theme_name = gtk_theme;
    }
    // Light unless QUILL_DARK is set, whatever the machine running the tests prefers.
    Adw.init ();
    var dark = Environment.get_variable ("QUILL_DARK") != null;
    settings.gtk_application_prefer_dark_theme = dark;
    Adw.StyleManager.get_default ().color_scheme = dark ? Adw.ColorScheme.FORCE_DARK : Adw.ColorScheme.FORCE_LIGHT;

    Test.init (ref args);
    // A headless session has no settings portal, so Granite warns that it has no accent colour and falls back;
    // theme and portal warnings must not abort the run.
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);
    var suite = new TestSuite ("ui");
    suite.add (new TestCase ("open-zoom-scroll", empty_window_900x720_up, test_open_zoom_scroll, fixture_down));
    suite.add (new TestCase ("editing", fixture_window_up, test_editing, fixture_down));
    suite.add (new TestCase ("saving", empty_window_900x720_up, test_saving, fixture_down));
    add_blank_case (suite, "data-loss", test_data_loss);
    add_blank_case (suite, "selection-visible", test_selection_visible);
    add_blank_case (suite, "ask-selection", test_ask_selection);
    add_blank_case (suite, "ask-tools", test_ask_tools);
    add_blank_case (suite, "ask-scripted", test_ask_scripted);
    add_blank_case (suite, "leave-header", test_leave_header);
    add_blank_case (suite, "menu-parity", test_menu_parity);
    add_blank_case (suite, "document-tools", test_document_tools);
    add_blank_case (suite, "column-drag", test_column_drag);
    add_blank_case (suite, "second-pass", test_second_pass);
    suite.add (new TestCase ("new-document", empty_window_900x720_up, test_new_document, fixture_down));
    suite.add (new TestCase ("ruler", sample_window_1000x760_up, test_ruler, fixture_down));
    suite.add (new TestCase ("split-views", sample_window_1000x760_up, test_split_views, fixture_down));
    suite.add (new TestCase ("advanced-dialogs", sample_window_900x700_up, test_advanced_dialogs, fixture_down));
    suite.add (new TestCase ("styles-dialog", sample_window_900x700_up, test_styles_dialog, fixture_down));
    if (Environment.get_variable ("QUILL_TOUR") != null) {
        // Opens a window for each shot itself
        suite.add (new TestCase ("tour", scratch_up, test_tour, fixture_down));
    }
    suite.add (new TestCase ("object-selection", empty_window_900x720_up, test_object_selection, fixture_down));
    suite.add (new TestCase ("table-features", blank_window_up, test_table_features, fixture_down));
    suite.add (new TestCase ("paragraph-features", blank_window_up, test_paragraph_features, fixture_down));
    suite.add (new TestCase ("list-levels", blank_window_up, test_list_levels, fixture_down));
    suite.add (new TestCase ("thesaurus", blank_window_up, test_thesaurus, fixture_down));
    suite.add (new TestCase ("picture-features", blank_window_up, test_picture_features, fixture_down));
    suite.add (new TestCase ("own-templates", blank_window_up, test_own_templates, fixture_down));
    suite.add (new TestCase ("about", fixture_window_up, test_about, fixture_down));
    suite.add (new TestCase ("keyboard", empty_window_1100x760_up, test_keyboard, fixture_down));
    suite.add (new TestCase ("store-screenshots", empty_window_1280x720_up, test_store_screenshots, fixture_down));
    TestSuite.get_root ().add_suite ((owned) suite);
    var result = Test.run ();

    // Stop the private bus without ending this process over the connections to it
    if (the_app != null) {
        the_app.get_dbus_connection ().exit_on_close = false;
    }
    try {
        Bus.get_sync (BusType.SYSTEM).exit_on_close = false;
    } catch (IOError e) {
        error ("%s", e.message);
    }
    bus.stop ();
    return result;
}
