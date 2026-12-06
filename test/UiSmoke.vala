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

bool has_texture (DocumentView view, int index) {
    var page = view.page_at (index);
    return page != null && page.texture != null;
}

void test_open_zoom_scroll () {
    var fixture = Environment.get_variable ("QUILL_FIXTURE");
    assert (fixture != null);

    var app = new Quill.Application ();
    try {
        app.register (null);
    } catch (Error e) {
        error ("register: %s", e.message);
    }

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
    return Test.run ();
}
