/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Drives the real MainWindow against a real document on a real display: virtualised rendering,
// zoom, release of far-away pages, and error handling. Skips (exit 77) without a display.
// Set QUILL_SHOTS to a directory to also save screenshots of the window.
using Quill;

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

void screenshot (Gtk.Window window, string name) {
    var dir = Environment.get_variable ("QUILL_SHOTS");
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

bool has_texture (DocumentView view, int index) {
    var page = view.page_at (index);
    return page != null && page.texture != null;
}

void test_open_zoom_scroll () {
    var fixture = Environment.get_variable ("QUILL_FIXTURE");
    assert (fixture != null);

    var app = shared_app ();

    var win = new MainWindow (app);
    win.default_width = 900;
    win.default_height = 720;
    app.add_window (win);
    win.present ();
    var view = win.document_view;

    // Nothing open yet: zoom actions are disabled.
    var zoom_action = win.lookup_action ("zoom-in") as SimpleAction;
    assert (zoom_action != null && !zoom_action.enabled);

    // --- open ----------------------------------------------------------------------------
    win.open_file (File.new_for_path (fixture));
    assert (wait_until (() => view.page_count == 5));
    assert (zoom_action.enabled);
    assert (view.current_page == 0);
    assert (wait_until (() => has_texture (view, 0)));
    // Virtualised: a far-away page is NOT rasterised.
    assert (!has_texture (view, 4));

    // HiDPI: the raster is at the display's scale (times zoom), and its pixel size agrees.
    var surface = win.get_surface ();
    double device = surface != null && surface.scale > 0 ? surface.scale : win.scale_factor;
    var first = view.page_at (0);
    print ("device scale %.2f, raster %dx%d at scale %.3f\n", device, first.texture.width, first.texture.height, first.texture_scale);
    assert (Math.fabs (first.texture_scale - device) < 0.01);
    // Letter at 96 dpi is 816 x 1056 CSS px.
    assert (Math.fabs (first.texture.width - 816 * first.texture_scale) <= 1.5);
    assert (Math.fabs (first.texture.height - 1056 * first.texture_scale) <= 1.5);
    spin (300);
    screenshot (win, "01-open.png");

    // --- zoom in -------------------------------------------------------------------------
    double scale_before = view.page_at (0).texture_scale;
    assert (scale_before > 0);
    win.activate_action ("zoom-in", null);
    assert (Math.fabs (view.zoom - 1.1) < 1e-6);
    // A sharper raster replaces the old one at the new scale.
    assert (wait_until (() => Math.fabs (view.page_at (0).texture_scale - scale_before * 1.1) < 0.02 * scale_before));
    spin (300);
    screenshot (win, "02-zoomed.png");

    // --- zoom reset and fit width --------------------------------------------------------
    win.activate_action ("zoom-reset", null);
    assert (Math.fabs (view.zoom - 1.0) < 1e-6);
    win.activate_action ("zoom-fit-width", null);
    assert (view.zoom != 1.0);
    assert (view.zoom >= ViewMath.MIN_ZOOM && view.zoom <= ViewMath.MAX_ZOOM);
    spin (400);
    screenshot (win, "03-fit-width.png");

    // --- scroll to the end ---------------------------------------------------------------
    win.activate_action ("zoom-reset", null);
    spin (300);
    var adj = view.vertical_adjustment;
    adj.value = adj.upper - adj.page_size;
    assert (wait_until (() => view.current_page == 4));
    assert (wait_until (() => has_texture (view, 4)));
    // Memory stays bounded: the first page was released once far out of range.
    assert (wait_until (() => !has_texture (view, 0)));
    spin (300);
    screenshot (win, "04-end.png");

    // The top of the last page, to see its content and not only its blank foot.
    adj.value = adj.upper - adj.page_size - 1056 + 300;
    spin (500);
    screenshot (win, "05-last-page-top.png");

    // --- back to the top: released pages render again ------------------------------------
    adj.value = 0;
    assert (wait_until (() => view.current_page == 0));
    assert (wait_until (() => has_texture (view, 0)));

    // --- a bad file must not disturb the open document -----------------------------------
    var bad = Path.build_filename (Environment.get_tmp_dir (), "quill-ui-smoke-garbage.docx");
    try {
        FileUtils.set_contents (bad, "definitely not a zip archive");
    } catch (Error e) {
        error ("%s", e.message);
    }
    win.open_file (File.new_for_path (bad));
    spin (800);
    assert (view.page_count == 5);
    assert (has_texture (view, 0));
    FileUtils.remove (bad);

    win.close ();
}

Quill.MainWindow open_fixture () {
    var fixture = Environment.get_variable ("QUILL_FIXTURE");
    assert (fixture != null);
    var app = shared_app ();
    var win = new MainWindow (app);
    win.default_width = 900;
    win.default_height = 720;
    app.add_window (win);
    win.present ();
    var view = win.document_view;
    win.open_file (File.new_for_path (fixture));
    assert (wait_until (() => view.page_count == 5));
    assert (wait_until (() => has_texture (view, 0)));
    return win;
}

void test_editing () {
    var win = open_fixture ();
    var view = win.document_view;

    // Just opened: clean, with a caret, nothing to undo.
    assert (view.edit_state != null);
    assert (!view.edit_state.dirty);
    assert (view.edit_state.has_caret);
    assert (!view.edit_state.can_undo);
    assert (win.title == "sample.docx");
    uint64 rev0 = view.edit_state.revision;
    var first = view.page_at (0);
    assert (first.texture_revision == rev0);

    // --- clicking puts the caret there ---------------------------------------------------------
    view.click_page_at (0, 150, 160);
    assert (wait_until (() => view.edit_state.caret.y > 100 && view.edit_state.caret.y < 220));
    var caret_y = view.edit_state.caret.y;
    assert (view.edit_state.revision == rev0); // moving the caret is not an edit
    double vx, vy;
    assert (view.caret_point_in_view (out vx, out vy));
    assert (vx > 0 && vy > 0);

    // --- typing (as the input method commits it) -----------------------------------------------
    view.commit_text ("Quill types. ");
    assert (wait_until (() => view.edit_state.dirty));
    assert (win.title.has_prefix ("• "));
    assert (view.edit_state.can_undo);
    assert (view.edit_state.revision > rev0);
    // The page repaints with the new text: the stale raster is replaced by one of the new revision.
    assert (wait_until (() => view.page_at (0).texture_revision == view.edit_state.revision));
    spin (200);
    screenshot (win, "10-typed.png");

    // --- keys go through the same handler as real key presses ----------------------------------
    var x_before = view.edit_state.caret.x;
    assert (view.press_key (Gdk.Key.Left));
    assert (wait_until (() => view.edit_state.caret.x < x_before));
    assert (view.press_key (Gdk.Key.Right));
    assert (wait_until (() => view.edit_state.caret.x >= x_before - 0.01));

    // Shift+Left extends a selection, which the page draws.
    assert (view.press_key (Gdk.Key.Left, Gdk.ModifierType.SHIFT_MASK));
    assert (wait_until (() => view.edit_state.has_selection));
    assert (view.edit_state.selection.length >= 1);

    // --- formatting ----------------------------------------------------------------------------
    // (The sample's first paragraph is a bold heading, so the toggle turns bold off here.)
    var was_bold = view.edit_state.bold;
    assert (view.press_key (Gdk.Key.b, Gdk.ModifierType.CONTROL_MASK));
    assert (wait_until (() => view.edit_state.bold != was_bold));
    var now_bold = view.edit_state.bold;
    assert (wait_until (() => view.page_at (0).texture_revision == view.edit_state.revision));
    view.press_key (Gdk.Key.a, Gdk.ModifierType.CONTROL_MASK);
    assert (wait_until (() => view.edit_state.selection.length > 3));
    spin (300);
    screenshot (win, "11-selected-bold.png");

    // --- undo / redo, from keys and from the header buttons' methods ---------------------------
    view.press_key (Gdk.Key.z, Gdk.ModifierType.CONTROL_MASK);
    assert (wait_until (() => view.edit_state.bold == was_bold));
    assert (view.edit_state.can_redo);
    view.press_key (Gdk.Key.z, Gdk.ModifierType.CONTROL_MASK | Gdk.ModifierType.SHIFT_MASK);
    assert (wait_until (() => view.edit_state.bold == now_bold));

    // Undo everything. The engine keeps "edited" until a save, so the bullet stays (milestone 5).
    while (view.edit_state.can_undo) {
        var rev = view.edit_state.revision;
        view.undo ();
        assert (wait_until (() => view.edit_state.revision != rev || !view.edit_state.can_undo));
    }
    assert (view.edit_state.dirty);
    assert (win.title == "• sample.docx");

    // --- Enter, Backspace ----------------------------------------------------------------------
    view.click_page_at (0, 150, 160);
    assert (wait_until (() => view.edit_state.has_caret && !view.edit_state.has_selection));
    var y0 = view.edit_state.caret.y;
    view.press_key (Gdk.Key.Return);
    assert (wait_until (() => view.edit_state.dirty && view.edit_state.caret.y > y0));
    view.press_key (Gdk.Key.BackSpace);
    assert (wait_until (() => Math.fabs (view.edit_state.caret.y - y0) < 1.0));

    // --- clipboard ------------------------------------------------------------------------------
    view.press_key (Gdk.Key.a, Gdk.ModifierType.CONTROL_MASK);
    assert (wait_until (() => view.edit_state.has_selection));
    view.copy ();
    string? clip = null;
    bool clip_done = false;
    spin (200);
    view.get_clipboard ().read_text_async.begin (null, (obj, res) => {
        try {
            clip = view.get_clipboard ().read_text_async.end (res);
        } catch (Error e) {
            warning ("clipboard: %s", e.message);
        }
        clip_done = true;
    });
    assert (wait_until (() => clip_done));
    print ("copied %d characters\n", clip != null ? clip.length : -1);
    assert (clip != null && clip.length > 100);

    // --- long insertions repaginate ---------------------------------------------------------------
    view.press_key (Gdk.Key.End, Gdk.ModifierType.CONTROL_MASK);
    var pages_before = view.page_count;
    var long_text = new StringBuilder ();
    for (int i = 0; i < 300; i++) {
        long_text.append ("More words fill the page until it overflows onto the next one. ");
    }
    view.commit_text (long_text.str);
    assert (wait_until (() => view.page_count > pages_before));
    // The caret is at the end: the view followed it.
    assert (wait_until (() => view.current_page >= view.page_count - 2));
    spin (400);
    screenshot (win, "12-reflowed.png");
    win.close ();
}

int main (string[] args) {
    if (!Gtk.init_check ()) {
        print ("no display, skipping\n");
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
    if (Environment.get_variable ("QUILL_DARK") != null) {
        settings.gtk_application_prefer_dark_theme = true;
    }

    Test.init (ref args);
    Test.add_func ("/ui/open-zoom-scroll", test_open_zoom_scroll);
    Test.add_func ("/ui/editing", test_editing);
    return Test.run ();
}
