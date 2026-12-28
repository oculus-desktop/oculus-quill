/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Paged document view and editor.
//
// Every page gets a widget of the right size straight away, so the scroll bar is correct for the
// whole document. Only pages near the viewport are rasterised (on the engine's worker thread);
// rasters of pages that scroll far away are released so memory stays bounded however long the
// document is.
public class Quill.DocumentView : Gtk.Box, OculusCraft.FindProvider {
    private const int PAGE_SPACING = 12;
    private const int PAGE_MARGIN = 18;
    /** Pages within this many viewport heights of the viewport are rasterised ahead of time. */
    private const double PREFETCH_VIEWPORTS = 1.0;
    private const uint ZOOM_RENDER_DELAY_MS = 120;

    public Engine.Session session { get; construct; }

    /** Current zoom, 1.0 = 100%. */
    public double zoom { get; private set; default = 1.0; }
    /** Zero-based index of the page most in view. */
    public int current_page { get; private set; default = 0; }
    public int page_count { get { return pages.length; } }
    /** The size of every page, in points at 100%. */
    public Engine.Session.PageSize[] page_sizes { get { return sizes; } }
    /** The editing view's vertical scroll position, for views that follow it. */
    public Gtk.Adjustment vadjustment { get { return scrolled.vadjustment; } }

    /** Emitted when the zoom, the current page or the page count changes. */
    public signal void state_changed ();
    /** Emitted whenever the editing state (caret, format, undo, dirty) changes. */
    public signal void edit_state_changed ();

    /** The latest editing state from the engine; null before a document is open. */
    public Engine.EditState? edit_state { get; private set; }

    private Gtk.ScrolledWindow scrolled;
    private TextCanvas canvas;
    private Gtk.Box pages_box;
    private Granite.OverlayBar page_bar;
    private Gtk.Stack content_stack;

    private PageWidget[] pages = {};
    private RulerBar ruler_bar;
    private Gtk.Revealer ruler_revealer;
    private Engine.Session.PageSize[] sizes = {};
    private ViewMath.PageSlot[] slots = {};

    /** Rendered tiles of every page drawn in tiles, oldest dropped first when over the budget. */
    private const size_t TILE_CACHE_BYTES = 256 * 1024 * 1024;
    private OculusCraft.LruCache<Engine.Session.Rendered> tiles = new OculusCraft.LruCache<Engine.Session.Rendered> (TILE_CACHE_BYTES);
    private HashTable<string, Cancellable> tile_requests = new HashTable<string, Cancellable> (str_hash, str_equal);
    /** How many tiles and whole pages the engine has drawn for this view, for tests and profiling. */
    public int tiles_rendered { get; private set; default = 0; }
    public int pages_rendered { get; private set; default = 0; }
    /** The tile cache's size in bytes. */
    public size_t tile_cache_bytes { get { return tiles.size; } }

    private int generation = 0;
    private bool opening = false;
    private uint refresh_source = 0;
    private bool refresh_is_idle = false;
    private double pending_anchor = -1;
    private int64 reveal_until = 0;

    private Gtk.IMMulticontext im;
    private Gtk.Button leave_button;
    private OculusCraft.FindBar find_bar;
    private bool painter_armed = false;
    private FormatBar format_bar;
    /** The font families the engine offers. */
    public string[] font_families = {};
    private Gtk.Revealer format_revealer;
    private bool lists_loaded = false;
    private uint blink_source = 0;
    private bool blink_on = true;

    // Mouse selection.
    private int press_page = -1;
    private double press_x;
    private double press_y;
    private bool dragging = false;
    private bool drag_in_flight = false;
    private bool drag_dirty = false;
    // Dragging a selected object: 0 none, 1 move, 2 resize (by handle).
    private int object_drag = 0;
    private int object_handle = 0;
    private Engine.EditState.Rect object_start;
    private Engine.EditState.Rect object_now;
    private double drag_off_x;
    private double drag_off_y;

    private uint64 revision {
        get { return edit_state != null ? edit_state.revision : 0; }
    }

    public DocumentView (Engine.Session session) {
        Object (session: session, orientation: Gtk.Orientation.VERTICAL, spacing: 0);
    }

    construct {
        pages_box = new Gtk.Box (Gtk.Orientation.VERTICAL, PAGE_SPACING) {
            margin_top = PAGE_MARGIN,
            margin_bottom = PAGE_MARGIN,
            margin_start = PAGE_MARGIN,
            margin_end = PAGE_MARGIN,
            hexpand = true
        };

        scrolled = new Gtk.ScrolledWindow () {
            child = pages_box,
            hexpand = true,
            vexpand = true,
            focusable = true,
            hscrollbar_policy = Gtk.PolicyType.AUTOMATIC,
            vscrollbar_policy = Gtk.PolicyType.AUTOMATIC
        };
        canvas = new TextCanvas (scrolled);

        var spinner = new Gtk.Spinner () {
            spinning = true,
            width_request = 32,
            height_request = 32,
            halign = Gtk.Align.CENTER,
            valign = Gtk.Align.CENTER
        };
        content_stack = new Gtk.Stack ();
        content_stack.add_named (canvas, "pages");
        content_stack.add_named (spinner, "loading");
        content_stack.visible_child_name = "pages";
        content_stack.vexpand = true;

        append (build_format_bar ());
        append (build_ruler ());
        find_bar = new OculusCraft.FindBar (this);
        append (find_bar);
        // The page indicator floats over the document and steps aside when the pointer nears it.
        var overlay = new Gtk.Overlay () {
            child = content_stack,
            vexpand = true
        };
        page_bar = new Granite.OverlayBar (overlay) { visible = false };
        // The way back to the text while a header, footer, footnote or text box is being edited.
        leave_button = new Gtk.Button () {
            halign = Gtk.Align.CENTER,
            valign = Gtk.Align.START,
            margin_top = 6,
            visible = false,
            focus_on_click = false,
            tooltip_text = _("Escape")
        };
        leave_button.add_css_class ("osd");
        leave_button.clicked.connect (() => {
            leave_story ();
            canvas.grab_focus ();
        });
        overlay.add_overlay (leave_button);
        append (overlay);
        setup_input ();

        var vadj = scrolled.vadjustment;
        vadj.value_changed.connect (() => schedule_refresh (0));
        vadj.changed.connect (on_adjustment_changed);
        scrolled.hadjustment.changed.connect (() => fit_text_to_window ());

        var wheel = new Gtk.EventControllerScroll (Gtk.EventControllerScrollFlags.VERTICAL) {
            propagation_phase = Gtk.PropagationPhase.CAPTURE
        };
        wheel.scroll.connect ((dx, dy) => {
            if ((wheel.get_current_event_state () & Gdk.ModifierType.CONTROL_MASK) == 0) {
                return false;
            }
            zoom_to (zoom * Math.pow (1.1, -dy));
            return true;
        });
        scrolled.add_controller (wheel);

        var pinch = new Gtk.GestureZoom ();
        double pinch_start = 1.0;
        pinch.begin.connect (() => pinch_start = zoom);
        pinch.scale_changed.connect ((scale) => zoom_to (pinch_start * scale));
        scrolled.add_controller (pinch);

        notify["scale-factor"].connect (() => schedule_refresh (0));
        map.connect (watch_surface_scale);
    }

    public override void dispose () {
        if (context_popover != null) {
            context_popover.unparent ();
            context_popover = null;
        }
        if (blink_source != 0) {
            Source.remove (blink_source);
            blink_source = 0;
        }
        generation++;
        cancel_all ();
        if (refresh_source != 0) {
            Source.remove (refresh_source);
            refresh_source = 0;
        }
        base.dispose ();
    }

    // --- Opening ---------------------------------------------------------------------------

    /** Opens `path`. Returns null on success or a message on failure; the old document stays. */
    public async string? open (string path, string? password = null, out bool needs_password = null) {
        opening = true;
        if (pages.length == 0) {
            content_stack.visible_child_name = "loading";
        }

        var result = yield session.open (path, password);
        needs_password = result.needs_password;
        return adopt (result);
    }

    /** Starts a new untitled document (see Engine.Session.new_document). Null on success. */
    public async string? new_document (string? template = null) {
        opening = true;
        return adopt (yield session.new_document (template));
    }

    private string? adopt (Engine.Session.OpenResult result) {
        opening = false;
        content_stack.visible_child_name = "pages";

        if (!result.ok) {
            schedule_refresh (0);
            return result.error ?? _("The document could not be read.");
        }

        edit_state = result.state;
        if (edit_state != null) {
            canvas.sync (edit_state.accessible_text, edit_state.accessible_caret, edit_state.accessible_anchor);
        }
        load (result.sizes);
        load_pickers.begin ();
        word_count = -1;
        schedule_word_count ();
        update_cursor ();
        sync_format ();
        edit_state_changed ();
        canvas.grab_focus ();
        return null;
    }

    private void load (Engine.Session.PageSize[] new_sizes) {
        generation++;
        cancel_all ();

        Gtk.Widget? child;
        while ((child = pages_box.get_first_child ()) != null) {
            pages_box.remove (child);
        }

        sizes = new_sizes;
        pages = new PageWidget[sizes.length];
        for (int i = 0; i < sizes.length; i++) {
            pages[i] = new PageWidget (i);
            pages_box.append (pages[i]);
        }
        format_revealer.reveal_child = true;

        pending_anchor = -1;
        apply_zoom_sizes ();
        scrolled.vadjustment.value = 0;
        current_page = 0;

        update_status ();
        state_changed ();
        schedule_refresh (0);
    }

    // --- Zoom ------------------------------------------------------------------------------

    public void zoom_to (double new_zoom) {
        var target = ViewMath.clamp_zoom (new_zoom);
        if (Math.fabs (target - zoom) < 0.001) {
            return;
        }

        // Keep whatever is at the middle of the window in the middle after resizing.
        var vadj = scrolled.vadjustment;
        if (vadj.upper > 0) {
            pending_anchor = (vadj.value + vadj.page_size / 2) / vadj.upper;
        }

        zoom = target;
        apply_zoom_sizes ();
        update_status ();
        state_changed ();
        fit_text_to_window ();
        // Rasters at the old zoom stay on screen, stretched, until sharper ones arrive.
        schedule_refresh (ZOOM_RENDER_DELAY_MS);
    }

    public void zoom_in () {
        zoom_to (ViewMath.step_zoom (zoom, 1));
    }

    public void zoom_out () {
        zoom_to (ViewMath.step_zoom (zoom, -1));
    }

    public void zoom_reset () {
        zoom_to (1.0);
    }

    /** Zooms so the widest page fills the window's width. */
    public void zoom_fit_width () {
        int widest = 0;
        foreach (var size in sizes) {
            widest = int.max (widest, size.width);
        }
        if (widest <= 0) {
            return;
        }
        // Leave room for the margins and an overlay scroll bar.
        int available = scrolled.get_width () - 2 * PAGE_MARGIN - 4;
        if (available > 0) {
            zoom_to (available / (double) widest);
        }
    }

    private void apply_zoom_sizes () {
        var heights = new int[sizes.length];
        for (int i = 0; i < sizes.length; i++) {
            int w = (int) Math.round (sizes[i].width * zoom);
            int h = (int) Math.round (sizes[i].height * zoom);
            pages[i].set_page_size (w, h);
            pages[i].set_zoom (zoom);
            heights[i] = h;
        }
        slots = ViewMath.layout_pages (heights, PAGE_SPACING, PAGE_MARGIN);
    }

    private void on_adjustment_changed () {
        var vadj = scrolled.vadjustment;
        if (pending_anchor >= 0 && vadj.upper > vadj.page_size) {
            vadj.value = (pending_anchor * vadj.upper - vadj.page_size / 2)
                .clamp (0, vadj.upper - vadj.page_size);
            pending_anchor = -1;
        }
        if (get_monotonic_time () < reveal_until) {
            scroll_to_caret ();
        }
        schedule_refresh (0);
    }

    // As in Word's and Writer's status bars: the caret's page, and the word count.
    private void update_status () {
        if (pages.length == 0 || layout_mode == "web" || layout_mode == "draft") {
            // No pages to count, but tracked changes must still be announced.
            var tracking = pages.length > 0 && edit_state != null && edit_state.tracking;
            page_bar.label = tracking ? _("Track Changes") : "";
            page_bar.visible = tracking;
            return;
        }
        var page = edit_state != null && edit_state.has_caret ? edit_state.caret.page : current_page;
        var label = _("Page %d of %d").printf (page + 1, pages.length);
        if (word_count >= 0) {
            var words = ngettext ("%lld word", "%lld words", (ulong) word_count).printf (word_count);
            if (selected_words >= 0) {
                words = _("%lld of %s").printf (selected_words, words);
            }
            label += "  ·  " + words;
        }
        if (edit_state != null && edit_state.tracking) {
            label += "  ·  " + _("Track Changes");
        }
        page_bar.label = label;
        page_bar.visible = true;
    }

    public int64 word_count { get; private set; default = -1; }
    public int64 selected_words { get; private set; default = -1; }
    private uint word_count_source = 0;

    // Counting walks the whole document, so only once typing pauses.
    private void schedule_word_count () {
        if (word_count_source != 0) {
            Source.remove (word_count_source);
        }
        word_count_source = Timeout.add (400, () => {
            word_count_source = 0;
            count_words.begin ();
            return Source.REMOVE;
        });
    }

    private async void count_words () {
        var result = yield session.execute ("quill.wordCount", null);
        if (!result.ok || result.result == null) {
            return;
        }
        try {
            var parser = new Json.Parser ();
            parser.load_from_data (result.result);
            var counts = parser.get_root ().get_object ();
            word_count = counts.get_int_member_with_default ("words", -1);
            selected_words = counts.has_member ("selected") && !counts.get_null_member ("selected")
                ? counts.get_int_member ("selected") : -1;
        } catch (Error e) {
            debug ("bad word count: %s", e.message);
        }
        update_status ();
    }

    /** "print", "web", "draft", "outline" or "read": which page furniture to show. */
    public string layout_mode { get; private set; default = "print"; }
    private bool ruler_wanted = true;

    private double sent_width = 0;

    // Web, Draft and Outline have no paper: the text is as wide as the window.
    private void fit_text_to_window () {
        if (layout_mode != "web" && layout_mode != "draft" && layout_mode != "outline") {
            return;
        }
        var width = (scrolled.hadjustment.page_size - 2 * PAGE_MARGIN) / (zoom * 96.0 / 72.0);
        if (width < 144 || Math.fabs (width - sent_width) < 4) {
            return;
        }
        sent_width = width;
        run.begin ("view.quillWidth", "{\"width\":%d}".printf ((int) width), false);
    }

    public void show_layout (string mode) {
        layout_mode = mode;
        sent_width = 0;
        // The view command is queued first, so this lays out in the new mode.
        Idle.add (() => {
            fit_text_to_window ();
            return Source.REMOVE;
        });
        ruler_revealer.reveal_child = ruler_wanted && mode == "print";
        update_status ();
    }

    // The next reveal puts the caret near the top, so a heading jumped to is followed by its text.
    private bool reveal_at_top = false;

    public void go_to_heading (int64 block) {
        reveal_at_top = true;
        run.begin ("quill.gotoBlock", "{\"block\":%lld}".printf (block));
    }

    // --- Rendering -------------------------------------------------------------------------

    /** Device pixels per CSS pixel: the surface's (possibly fractional) scale, else the integer one. */
    private double device_scale () {
        var native = get_native ();
        if (native != null) {
            var surface = native.get_surface ();
            if (surface != null && surface.scale > 0) {
                return surface.scale;
            }
        }
        return scale_factor;
    }

    private void watch_surface_scale () {
        var native = get_native ();
        var surface = native != null ? native.get_surface () : null;
        if (surface != null) {
            surface.notify["scale"].connect (() => schedule_refresh (0));
        }
    }

    private void schedule_refresh (uint delay_ms) {
        // A refresh is already pending and an immediate one adds nothing: either it is an idle that
        // will run momentarily, or it is a zoom debounce that must not be cut short by the scroll
        // adjustments a zoom itself causes.
        if (refresh_source != 0 && delay_ms == 0) {
            return;
        }
        if (refresh_source != 0) {
            Source.remove (refresh_source);
        }

        refresh_is_idle = delay_ms == 0;
        if (refresh_is_idle) {
            refresh_source = Idle.add (() => {
                refresh_source = 0;
                refresh ();
                return Source.REMOVE;
            });
        } else {
            refresh_source = Timeout.add (delay_ms, () => {
                refresh_source = 0;
                refresh ();
                return Source.REMOVE;
            });
        }
    }

    /** Re-evaluates which pages should have rasters, and starts renders for the ones that need them. */
    private void refresh () {
        if (opening || pages.length == 0) {
            return;
        }

        var vadj = scrolled.vadjustment;
        double top = vadj.value;
        double height = vadj.page_size;
        if (height <= 1) {
            return; // Not allocated yet; the adjustment's `changed` will call back.
        }

        int visible_first, visible_last, near_first, near_last;
        ViewMath.visible_range (slots, top, height, 0, out visible_first, out visible_last);
        ViewMath.visible_range (slots, top, height, height * PREFETCH_VIEWPORTS, out near_first, out near_last);

        // Free pages that are more than one page beyond the prefetch window.
        for (int i = 0; i < pages.length; i++) {
            if (i < near_first - 1 || i > near_last + 1) {
                pages[i].release ();
            }
        }

        // What the user can see first, then the pages just beyond it.
        for (int i = visible_first; i <= visible_last; i++) {
            ensure_rendered (i);
        }
        for (int i = near_first; i <= near_last; i++) {
            if (i < visible_first || i > visible_last) {
                ensure_rendered (i);
            }
        }

        var wanted = new HashTable<string, bool> (str_hash, str_equal);
        for (int i = visible_first; i <= visible_last; i++) {
            request_tiles (i, wanted);
        }
        cancel_unwanted_tiles (wanted);

        var page = ViewMath.current_page (slots, top, height);
        if (page != current_page) {
            current_page = page;
            update_status ();
            state_changed ();
        }
    }

    private void ensure_rendered (int index) {
        if (index < 0 || index >= pages.length) {
            return;
        }

        var page = pages[index];
        double want;
        if (ViewMath.use_tiles (sizes[index].width, sizes[index].height, zoom, device_scale ())) {
            // Too big to raster whole at this zoom: a small raster of the page, and tiles where it is seen.
            want = ViewMath.base_scale (sizes[index].width, sizes[index].height, zoom, device_scale ());
            page.use_tiles (tiles, ViewMath.tile_scale (zoom, device_scale ()), zoom,
                ViewMath.raster_side (sizes[index].width, ViewMath.tile_scale (zoom, device_scale ())),
                ViewMath.raster_side (sizes[index].height, ViewMath.tile_scale (zoom, device_scale ())));
        } else {
            want = ViewMath.render_scale (sizes[index].width, sizes[index].height, zoom, device_scale ());
            page.stop_tiles ();
        }

        // A raster of an older revision is stale after an edit: keep showing it until the new one
        // arrives, but ask for a new one.
        if (page.texture != null && ViewMath.same_scale (page.texture_scale, want)
            && page.texture_revision >= revision) {
            return;
        }
        if (page.pending != null && ViewMath.same_scale (page.pending_scale, want)
            && page.pending_revision >= revision) {
            return;
        }
        if (page.pending != null) {
            page.pending.cancel ();
        }

        var cancellable = new Cancellable ();
        page.pending = cancellable;
        page.pending_scale = want;
        page.pending_revision = revision;
        int started_in = generation;

        session.render.begin (index, want, cancellable, (obj, res) => {
            var rendered = session.render.end (res);

            // A newer document, a newer request for this page, or a release since: drop the result.
            if (started_in != generation || page.pending != cancellable) {
                return;
            }
            page.pending = null;
            if (rendered != null && !cancellable.is_cancelled ()) {
                pages_rendered++;
                page.show_texture (rendered.texture, want, rendered.revision);
            }
        });
    }

    /** Asks for the tiles of a tiled page that cover what is on screen (and one tile round it). */
    private void request_tiles (int index, HashTable<string, bool> wanted) {
        var page = pages[index];
        if (!page.tiled) {
            return;
        }
        double scale = ViewMath.tile_scale (zoom, device_scale ());
        int raster_width = ViewMath.raster_side (sizes[index].width, scale);
        int raster_height = ViewMath.raster_side (sizes[index].height, scale);

        // The part of the page inside the viewport, in raster pixels. Positions come from the layout and the
        // adjustments, not from the widgets' allocations, which lag behind a scroll until the next frame.
        Graphene.Rect bounds;
        if (!page.compute_bounds (pages_box, out bounds)) {
            return;
        }
        double left = bounds.origin.x - scrolled.hadjustment.value;
        double top = slots[index].y - scrolled.vadjustment.value;
        double ratio = scale / zoom;
        double x0 = double.max (0, -left) * ratio;
        double y0 = double.max (0, -top) * ratio;
        double x1 = double.min (bounds.size.width, scrolled.get_width () - left) * ratio;
        double y1 = double.min (bounds.size.height, scrolled.get_height () - top) * ratio;

        // The tiles in view first, then the ring round them.
        for (int margin = 0; margin <= 1; margin++) {
            var range = ViewMath.tile_range (x0, y0, x1, y1, raster_width, raster_height, margin);
            for (int row = range.first_row; row <= range.last_row; row++) {
                for (int column = range.first_column; column <= range.last_column; column++) {
                    request_tile (index, scale, column, row, raster_width, raster_height, wanted);
                }
            }
        }
    }

    private void request_tile (int index, double scale, int column, int row, int raster_width, int raster_height,
                               HashTable<string, bool> wanted) {
        var key = ViewMath.tile_key (index, scale, column, row);
        if (wanted.contains (key)) {
            return;
        }
        wanted[key] = true;
        // Fresh already, or on its way. A stale tile (an older revision) stays on screen until replaced.
        if (tiles.contains (key) && tiles.revision_of (key) >= revision) {
            return;
        }
        if (tile_requests.contains (key)) {
            return;
        }

        int x = column * ViewMath.TILE_SIZE;
        int y = row * ViewMath.TILE_SIZE;
        int w = ViewMath.tile_extent (column, raster_width);
        int h = ViewMath.tile_extent (row, raster_height);
        if (w <= 0 || h <= 0) {
            return;
        }
        var cancellable = new Cancellable ();
        tile_requests[key] = cancellable;
        int started_in = generation;
        session.render_tile.begin (index, scale, x, y, w, h, cancellable, (obj, res) => {
            var rendered = session.render_tile.end (res);
            if (started_in != generation) {
                return;
            }
            tile_requests.remove (key);
            if (rendered != null && !cancellable.is_cancelled ()) {
                tiles.put (key, rendered, (size_t) w * h * 4, rendered.revision);
                tiles_rendered++;
                if (index < pages.length) {
                    pages[index].queue_draw ();
                }
            }
        });
    }

    /** Cancels the tile requests that are no longer wanted (scrolled away, or another zoom). */
    private void cancel_unwanted_tiles (HashTable<string, bool> wanted) {
        var stale = new GenericArray<string> ();
        tile_requests.foreach ((key, request) => {
            if (!wanted.contains (key)) {
                stale.add (key);
            }
        });
        for (int i = 0; i < stale.length; i++) {
            tile_requests[stale[i]].cancel ();
            tile_requests.remove (stale[i]);
        }
    }

    private void cancel_all () {
        tile_requests.foreach ((key, request) => request.cancel ());
        tile_requests.remove_all ();
        tiles.clear ();
        foreach (var page in pages) {
            if (page != null) {
                page.release ();
            }
        }
    }

    // --- Editing ---------------------------------------------------------------------------

    /**
     * Runs an engine command and applies its outcome to the view: the caret and selection are
     * redrawn at once, changed pages are re-rendered, and the page list follows any reflow.
     * Errors are reported through `message ()`, not shown: most are "nothing to do" (copy with
     * no selection, undo at the start).
     */
    public async Engine.Session.ExecResult run (string command, string? params_json = null, bool reveal = true) {
        int started_in = generation;
        var result = yield session.execute (command, params_json);
        if (started_in != generation) {
            return result; // A different document was opened meanwhile.
        }
        if (!result.ok) {
            debug ("%s: %s", command, result.error ?? "failed");
        }
        // The engine answers with a state even before a document is open (loading the dictionary, say);
        // taking it would make the welcome screen count as holding one.
        if (result.state != null && edit_state != null) {
            apply_state (result.state, result.sizes, reveal);
            if (result.ok && (command.has_prefix ("view.") || command.has_prefix ("layout.")
                              || command.has_prefix ("outline."))) {
                // Neither changes the revision, but both change what the pages look like.
                foreach (var page in pages) {
                    page.release ();
                }
                schedule_refresh (0);
            }
        }
        return result;
    }

    private void apply_state (Engine.EditState state, Engine.Session.PageSize[]? new_sizes, bool reveal) {
        var old = edit_state;
        edit_state = state;
        if (old == null || old.revision != state.revision || old.has_selection || state.has_selection) {
            schedule_word_count ();
        }
        leave_button.visible = state.story != null;
        leave_button.label = state.story == "header" || state.story == "footer"
            ? _("Close Header and Footer") : _("Back to Text");
        if (old != null && old.story != state.story) {
            // The body is greyed while a header or footer is edited, at the same revision.
            foreach (var page in pages) {
                page.release ();
            }
            schedule_refresh (0);
        }
        canvas.sync (state.accessible_text, state.accessible_caret, state.accessible_anchor);

        if (new_sizes != null) {
            resize_pages (new_sizes);
        }
        update_cursor ();
        sync_format ();
        if (old == null || old.revision != state.revision) {
            schedule_refresh (0);
        }
        if (reveal) {
            // A reflow changes the scrollable height a moment after this; keep following the
            // caret for a short while so the view arrives where the caret really is.
            reveal_until = get_monotonic_time () + 400000;
            scroll_to_caret ();
        }
        edit_state_changed ();
    }

    /** The document grew or shrank: add or drop page widgets without disturbing the others. */
    private void resize_pages (Engine.Session.PageSize[] new_sizes) {
        var old_count = pages.length;
        var list = new PageWidget[new_sizes.length];
        for (int i = 0; i < list.length; i++) {
            if (i < old_count) {
                list[i] = pages[i];
            } else {
                list[i] = new PageWidget (i);
                pages_box.append (list[i]);
            }
        }
        for (int i = new_sizes.length; i < old_count; i++) {
            pages[i].release ();
            pages_box.remove (pages[i]);
        }
        pages = list;
        sizes = new_sizes;
        for (int i = 0; i < list.length; i++) {
            list[i].update_property (Gtk.AccessibleProperty.LABEL,
                _("Page %d of %d").printf (i + 1, list.length), -1);
        }
        apply_zoom_sizes ();
        update_status ();
        state_changed ();
    }

    /** Hands the caret and selection rectangles to the page widgets that show them. */
    private void update_cursor () {
        var state = edit_state;
        for (int i = 0; i < pages.length; i++) {
            if (state == null) {
                pages[i].set_selection_state (null, {});
                continue;
            }
            Engine.EditState.Rect[] rects = {};
            foreach (var r in state.selection) {
                if (r.page == i) {
                    rects += r;
                }
            }
            if (state.object_selected && state.object_rect.page == i) {
                pages[i].set_object (state.object_rect);
            } else {
                pages[i].set_object (null);
            }
            if (state.has_caret && state.caret.page == i) {
                pages[i].set_selection_state (state.caret, rects);
            } else {
                pages[i].set_selection_state (null, rects);
            }
        }
        restart_blink ();
        update_im_location ();
    }

    private void restart_blink () {
        blink_on = true;
        if (blink_source != 0) {
            Source.remove (blink_source);
            blink_source = 0;
        }
        if (edit_state == null || !edit_state.has_caret || !canvas.has_focus) {
            // An unfocused editor shows a steady caret, as other GTK text views do.
            return;
        }
        blink_source = Timeout.add (530, () => {
            blink_on = !blink_on;
            if (edit_state != null && edit_state.has_caret) {
                var page = page_at (edit_state.caret.page);
                if (page != null) {
                    page.set_caret_visible (blink_on);
                }
            }
            return Source.CONTINUE;
        });
    }

    private void scroll_to_caret () {
        if (edit_state == null || !edit_state.has_caret) {
            return;
        }
        var c = edit_state.caret;
        if (c.page < 0 || c.page >= slots.length) {
            return;
        }
        var vadj = scrolled.vadjustment;
        double px_per_pt = zoom * 96.0 / 72.0;
        double top = slots[c.page].y + c.y * px_per_pt;
        double bottom = top + c.h * px_per_pt;
        double margin = 24;

        if (reveal_at_top) {
            reveal_at_top = false;
            vadj.value = double.max (0, top - margin);
        } else if (top - margin < vadj.value) {
            vadj.value = double.max (0, top - margin);
        } else if (bottom + margin > vadj.value + vadj.page_size) {
            vadj.value = bottom + margin - vadj.page_size;
        }
    }

    private void update_im_location () {
        if (edit_state == null || !edit_state.has_caret) {
            return;
        }
        var page = page_at (edit_state.caret.page);
        if (page == null) {
            return;
        }
        Graphene.Rect r;
        Graphene.Rect in_scrolled;
        page.caret_rect (out r);
        if (page.compute_bounds (scrolled, out in_scrolled)) {
            im.set_cursor_location (Gdk.Rectangle () {
                x = (int) (in_scrolled.origin.x + r.origin.x),
                y = (int) (in_scrolled.origin.y + r.origin.y),
                width = (int) r.size.width,
                height = (int) r.size.height
            });
        }
    }

    // --- Commands the window and toolbar use ------------------------------------------------

    public void undo () {
        run.begin ("edit.undo");
    }

    public void redo () {
        run.begin ("edit.redo");
    }

    public void select_all () {
        run.begin ("select.all", null, false);
    }

    public void toggle_bold () {
        run.begin ("format.bold", null, false);
    }

    public void toggle_italic () {
        run.begin ("format.italic", null, false);
    }

    public void toggle_underline () {
        run.begin ("format.underline", null, false);
    }

    public void set_font_size (double points) {
        run.begin ("format.size", "{\"size\":%s}".printf (points.to_string ()), false);
    }

    public void copy () {
        copy_selection.begin (false);
    }

    /** The selected text as plain text, or "" when nothing is selected. Does not touch the clipboard. */
    public async string selected_text () {
        if (!has_selection) {
            return "";
        }
        var result = yield run ("edit.copy", null, false);
        if (!result.ok || result.result == null) {
            return "";
        }
        try {
            var parser = new Json.Parser ();
            parser.load_from_data (result.result);
            return parser.get_root ().get_object ().get_string_member_with_default ("text", "");
        } catch (Error e) {
            debug ("bad copy result: %s", e.message);
            return "";
        }
    }

    /** Types text over the selection, as one undoable step. False when there is no selection to replace. */
    public async bool replace_selection (string text) {
        if (!has_selection) {
            return false;
        }
        var result = yield run ("text.insert", json_text (text));
        return result.ok;
    }

    public void cut () {
        copy_selection.begin (true);
    }

    /** The text last put on the clipboard by this document, so a paste of it can keep full fidelity. */
    private string? last_copied_text = null;

    private async void copy_selection (bool remove) {
        var result = yield run (remove ? "edit.cut" : "edit.copy");
        if (!result.ok || result.result == null) {
            return;
        }
        string? text = null;
        string? html = null;
        string? rtf = null;
        try {
            var parser = new Json.Parser ();
            parser.load_from_data (result.result);
            var o = parser.get_root ().get_object ();
            text = o.get_string_member_with_default ("text", "");
            html = o.has_member ("html") ? o.get_string_member ("html") : null;
            rtf = o.has_member ("rtf") ? o.get_string_member ("rtf") : null;
        } catch (Error e) {
            debug ("bad copy result: %s", e.message);
            return;
        }
        if (text == "") {
            return;
        }

        // Offer every flavour the engine gave: other apps take the richest one they understand.
        Gdk.ContentProvider[] providers = {};
        providers += new Gdk.ContentProvider.for_bytes ("text/plain;charset=utf-8", new Bytes (text.data));
        if (html != null) {
            providers += new Gdk.ContentProvider.for_bytes ("text/html", new Bytes (html.data));
        }
        if (rtf != null) {
            providers += new Gdk.ContentProvider.for_bytes ("text/rtf", new Bytes (rtf.data));
            providers += new Gdk.ContentProvider.for_bytes ("application/rtf", new Bytes (rtf.data));
        }
        get_clipboard ().set_content (new Gdk.ContentProvider.union (providers));
        last_copied_text = text;
    }

    public void paste () {
        paste_clipboard.begin (true);
    }

    /** Pastes the clipboard's text only, dropping its formatting. */
    public void paste_as_text () {
        paste_clipboard.begin (false);
    }

    private async uint8[]? read_flavour_bytes (string mime) {
        try {
            string used;
            var stream = yield get_clipboard ().read_async ({ mime }, Priority.DEFAULT, null, out used);
            var data = new ByteArray ();
            while (true) {
                var chunk = yield stream.read_bytes_async (65536, Priority.DEFAULT, null);
                if (chunk.get_size () == 0) {
                    break;
                }
                data.append (chunk.get_data ());
                if (data.len > 64 * 1024 * 1024) {
                    return null;
                }
            }
            return data.data;
        } catch (Error e) {
            debug ("clipboard %s: %s", mime, e.message);
            return null;
        }
    }

    private async string? read_flavour (string mime) {
        var clipboard = get_clipboard ();
        if (!clipboard.formats.contain_mime_type (mime)) {
            return null;
        }
        try {
            string used;
            var stream = yield clipboard.read_async ({ mime }, Priority.DEFAULT, null, out used);
            var data = new ByteArray ();
            while (true) {
                var chunk = yield stream.read_bytes_async (65536, Priority.DEFAULT, null);
                if (chunk.get_size () == 0) {
                    break;
                }
                data.append (chunk.get_data ());
                if (data.len > 64 * 1024 * 1024) {
                    return null; // Not something to paste into a document.
                }
            }
            // Clipboard bytes carry no terminator: without one the string would run on into memory.
            data.append ({ 0 });
            return ((string) data.data).make_valid ();
        } catch (Error e) {
            debug ("clipboard %s: %s", mime, e.message);
            return null;
        }
    }

    private async void paste_clipboard (bool rich) {
        string? text = null;
        try {
            text = yield get_clipboard ().read_text_async (null);
        } catch (Error e) {
            debug ("paste: %s", e.message);
        }

        if (!rich) {
            if (text != null && text != "") {
                yield run ("edit.pasteText", json_text (text));
            }
            return;
        }

        if ((text == null || text == "") && get_clipboard ().formats.contain_mime_type ("image/png")) {
            var png = yield read_flavour_bytes ("image/png");
            if (png != null) {
                yield insert_picture_bytes (png);
                return;
            }
        }

        var html = yield read_flavour ("text/html");
        var rtf = html == null ? yield read_flavour ("text/rtf") : null;
        if ((text == null || text == "") && html == null && rtf == null) {
            return;
        }

        var b = new Json.Builder ();
        b.begin_object ();
        if (text != null) {
            b.set_member_name ("text").add_string_value (text);
        }
        if (html != null) {
            b.set_member_name ("html").add_string_value (html);
        }
        if (rtf != null) {
            b.set_member_name ("rtf").add_string_value (rtf);
        }
        // What this document copied itself comes back with all its formatting.
        if (text != null && text == last_copied_text) {
            b.set_member_name ("privateClipboard").add_boolean_value (true);
        }
        b.end_object ();
        yield run ("edit.paste", Json.to_string (b.get_root (), false));
    }

    private static string? text_of (Engine.Session.ExecResult result) {
        if (!result.ok || result.result == null) {
            return null;
        }
        var parser = new Json.Parser ();
        try {
            parser.load_from_data (result.result);
            var root = parser.get_root ();
            if (root != null && root.get_node_type () == Json.NodeType.OBJECT
                && root.get_object ().has_member ("text")) {
                return root.get_object ().get_string_member ("text");
            }
        } catch (Error e) {
            debug ("bad command result: %s", e.message);
        }
        return null;
    }

    private static string json_text (string text) {
        return json_string ("text", text);
    }

    private static string json_string (string name, string value, bool copy = false) {
        var b = new Json.Builder ();
        b.begin_object ().set_member_name (name).add_string_value (value);
        if (copy) {
            b.set_member_name ("copy").add_boolean_value (true);
        }
        b.end_object ();
        return Json.to_string (b.get_root (), false);
    }

    // --- Saving ------------------------------------------------------------------------------

    /** Saves to the document's own file. */
    public async Engine.Session.ExecResult save_in_place () {
        return yield run ("file.save", null, false);
    }

    /** Saves under a new name; the document then belongs to that file. Format follows the extension. */
    public async Engine.Session.ExecResult save_as (string path) {
        return yield run ("file.saveAs", json_string ("path", path), false);
    }

    /** Writes a PDF of the document; the document and its file are unchanged. */
    public async Engine.Session.ExecResult export_pdf (string path) {
        return yield run ("file.exportPdf", json_string ("path", path), false);
    }

    // --- Find ------------------------------------------------------------------------------

    /** Opens the find bar and searches for `text`. */
    public void find (string text) {
        show_find ();
        find_bar.text = text;
    }

    /** Jumps to the next (or previous) match of the text in the find bar. */
    public void find_next (bool forward = true) {
        find_bar.find_next (forward);
    }

    public void show_find (bool with_replace = false) {
        find_bar.show_bar (with_replace);
    }

    // The find bar's provider: the engine commands and the wording of what they found.
    public string find_label { owned get { return _("Find in Document"); } }
    public bool has_options { get { return true; } }
    public bool has_previous { get { return true; } }
    public bool find_as_you_type { get { return true; } }

    public void focus_content () {
        canvas.grab_focus ();
    }

    /** JSON for the engine's find and replace commands: the text and the option toggles. */
    private static string find_params (string text, OculusCraft.FindOptions options, string? with = null) {
        var b = new Json.Builder ();
        b.begin_object ();
        b.set_member_name ("text").add_string_value (text);
        if (with != null) {
            b.set_member_name ("with").add_string_value (with);
        }
        b.set_member_name ("matchCase").add_boolean_value (options.match_case);
        b.set_member_name ("wholeWord").add_boolean_value (options.whole_word);
        b.end_object ();
        return Json.to_string (b.get_root (), false);
    }

    private static int int_member (string? json, string name, int fallback) {
        if (json == null) {
            return fallback;
        }
        try {
            var parser = new Json.Parser ();
            parser.load_from_data (json);
            return (int) parser.get_root ().get_object ().get_int_member_with_default (name, fallback);
        } catch (Error e) {
            debug ("bad command result: %s", e.message);
            return fallback;
        }
    }

    public async string? replace_match (string text, string with, OculusCraft.FindOptions options, bool all) {
        var result = yield run (all ? "edit.replaceAll" : "edit.replace", find_params (text, options, with));
        if (!result.ok) {
            return null;
        }
        if (all) {
            var n = int_member (result.result, "replaced", int_member (result.result, "count", 0));
            return n > 0 ? ngettext ("%d replaced", "%d replaced", n).printf (n) : _("No matches");
        }
        var left = int_member (result.result, "remaining", -1);
        return left >= 0 ? ngettext ("%d match left", "%d matches left", left).printf (left) : null;
    }

    public async string? find_match (string text, OculusCraft.FindOptions options, bool forward) {
        var params = find_params (text, options);
        var counted = yield run ("edit.find", params, false);
        int count = int_member (counted.ok ? counted.result : null, "count", -1);
        if (count == 0) {
            return _("No matches");
        }
        yield run (forward ? "edit.findNext" : "edit.findPrevious", params);
        return count > 0 ? ngettext ("%d match", "%d matches", count).printf (count) : null;
    }

    public bool has_selection {
        get { return edit_state != null && edit_state.has_selection; }
    }

    /** Inserts an image file at the caret. The bytes are sent, so it works with any location. */
    public async void insert_picture_file (File file) {
        try {
            uint8[] bytes;
            yield file.load_contents_async (null, out bytes, null);
            yield insert_picture_bytes (bytes);
        } catch (Error e) {
            warning ("Could not read %s: %s", file.get_parse_name (), e.message);
        }
    }

    public async void insert_picture_bytes (uint8[] bytes) {
        var b = new Json.Builder ();
        b.begin_object ().set_member_name ("data").add_string_value (Base64.encode (bytes)).end_object ();
        yield run ("insert.picture", Json.to_string (b.get_root (), false));
    }

    /** Jumps to a page (1-based). */
    /** Shows or hides the formatting bar (hidden in focus mode). */
    public void set_format_bar_visible (bool visible) {
        format_revealer.reveal_child = visible;
    }

    public void grab_focus_canvas () {
        canvas.grab_focus ();
    }

    /** Fits the page's width to the window when some of it is out of sight. */
    public void fit_if_cut_off () {
        if (scrolled.hadjustment.upper > scrolled.hadjustment.page_size + 1) {
            zoom_fit_width ();
        }
    }

    public void go_to_page (int page) {
        run.begin ("edit.goto", "{\"page\":%d}".printf (page));
    }

    // --- Ruler ------------------------------------------------------------------------------

    private static string pt_text (double v) {
        return "%.2f".printf (v).replace (",", ".");
    }

    private Gtk.Widget build_ruler () {
        ruler_bar = new RulerBar ();
        var ruler = ruler_bar.ruler;
        ruler.done.connect (() => canvas.grab_focus ());
        ruler.indents_changed.connect ((left, right, first) => {
            run.begin ("para.indents", "{\"left\":%s,\"right\":%s,\"firstLine\":%s}".printf (
                pt_text (left), pt_text (right), pt_text (first)));
        });
        ruler.tab_set.connect ((pos, align, old) => {
            var clear = old != null ? ",\"clear\":[%s]".printf (pt_text (old)) : "";
            run.begin ("para.tabs", "{\"set\":[{\"pos\":%s,\"align\":\"%s\"}]%s}".printf (pt_text (pos), align, clear));
        });
        ruler.tab_cleared.connect ((pos) => {
            run.begin ("para.tabs", "{\"clear\":[%s]}".printf (pt_text (pos)));
        });
        ruler_revealer = new Gtk.Revealer () {
            child = ruler_bar,
            transition_type = Gtk.RevealerTransitionType.SLIDE_DOWN
        };
        edit_state_changed.connect (update_ruler);
        state_changed.connect (update_ruler);
        scrolled.hadjustment.value_changed.connect (update_ruler);
        scrolled.hadjustment.changed.connect (update_ruler);
        return ruler_revealer;
    }

    internal Ruler ruler { get { return ruler_bar.ruler; } }

    public void set_ruler_visible (bool visible) {
        ruler_wanted = visible;
        ruler_revealer.reveal_child = visible && layout_mode == "print";
        update_ruler ();
    }

    private void update_ruler () {
        var es = edit_state;
        if (!ruler_revealer.reveal_child || es == null || pages.length == 0) {
            return;
        }
        var index = es.caret.page.clamp (0, pages.length - 1);
        Graphene.Rect bounds;
        if (!pages[index].compute_bounds (ruler_bar.ruler, out bounds)) {
            return;
        }
        ruler_bar.ruler.update_state (bounds.origin.x, zoom * 96.0 / 72.0, es.page_width, es.margin_left,
            es.margin_right, es.indent_left, es.indent_right, es.indent_first, es.default_tab, es.tabs);
    }

    // --- Formatting bar ---------------------------------------------------------------------

    private Gtk.Widget build_format_bar () {
        format_bar = new FormatBar ();
        format_bar.command.connect ((name, params_json) => {
            send_format_command.begin (name, params_json);
        });
        format_bar.done.connect (() => canvas.grab_focus ());
        format_revealer = new Gtk.Revealer () {
            child = format_bar,
            reveal_child = false
        };
        return format_revealer;
    }

    private async void send_format_command (string name, string? params_json) {
        var result = yield run (name, params_json, false);
        if (name == "edit.formatPainter") {
            // The engine says whether the brush is now armed; the next selection gets the format.
            painter_armed = result.ok && result.result != null && result.result.contains ("\"active\":true");
            format_bar.set_painter (painter_armed);
        }
    }

    /** With the Format Painter armed, a finished selection receives the copied formatting. */
    private void apply_painter () {
        if (!painter_armed) {
            return;
        }
        painter_armed = false;
        format_bar.set_painter (false);
        run.begin ("edit.pasteFormat", null, false);
    }

    /** Reflects the formatting at the caret in the toolbar. */
    private void sync_format () {
        if (edit_state != null) {
            format_bar.sync (edit_state);
        }
    }

    /** Reloads the style picker after styles were created, changed or deleted. */
    public void refresh_styles () {
        lists_loaded = false;
        load_pickers.begin ();
    }

    /** Fills the style and font pickers from the engine, once per session. */
    private async void load_pickers () {
        if (lists_loaded) {
            return;
        }
        lists_loaded = true;

        var styles = yield session.execute ("styles.list", null);
        if (styles.ok && styles.result != null) {
            string[] ids = {};
            string[] names = {};
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (styles.result);
                var array = parser.get_root ().get_array ();
                for (uint i = 0; i < array.get_length (); i++) {
                    var o = array.get_object_element (i);
                    if (o.get_string_member_with_default ("kind", "") == "paragraph"
                        && o.get_boolean_member_with_default ("quick", false)) {
                        ids += o.get_string_member ("id");
                        names += o.get_string_member ("name");
                    }
                }
            } catch (Error e) {
                debug ("styles.list: %s", e.message);
            }
            format_bar.set_styles (ids, names);
        }

        var fonts = yield session.execute ("font.list", "{\"all\":true}");
        if (fonts.ok && fonts.result != null) {
            string[] families = {};
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (fonts.result);
                var array = parser.get_root ().get_object ().get_array_member ("families");
                for (uint i = 0; i < array.get_length (); i++) {
                    families += array.get_string_element (i);
                }
            } catch (Error e) {
                debug ("font.list: %s", e.message);
            }
            font_families = families;
            format_bar.set_fonts (families);
        }
        sync_format ();
    }

    // --- Keyboard and mouse -----------------------------------------------------------------

    private void setup_input () {
        im = new Gtk.IMMulticontext ();
        im.set_client_widget (scrolled);
        im.commit.connect ((text) => {
            if (edit_state != null && text != "") {
                run.begin ("text.insert", json_text (text));
            }
        });

        var keys = new Gtk.EventControllerKey () {
            propagation_phase = Gtk.PropagationPhase.CAPTURE
        };
        keys.set_im_context (im);
        keys.key_pressed.connect (on_key_pressed);
        canvas.add_controller (keys);

        var focus = new Gtk.EventControllerFocus ();
        focus.enter.connect (() => {
            im.focus_in ();
            restart_blink ();
        });
        focus.leave.connect (() => {
            im.focus_out ();
            restart_blink ();
            var page = edit_state != null && edit_state.has_caret ? page_at (edit_state.caret.page) : null;
            if (page != null) {
                page.set_caret_visible (true);
            }
        });
        canvas.add_controller (focus);

        var click = new Gtk.GestureClick () { button = Gdk.BUTTON_PRIMARY };
        click.pressed.connect (on_pressed);
        click.released.connect (() => {
            dragging = false;
            apply_painter ();
        });
        pages_box.add_controller (click);

        var context = new Gtk.GestureClick () { button = Gdk.BUTTON_SECONDARY };
        context.pressed.connect ((n, x, y) => show_context_menu.begin (x, y));
        pages_box.add_controller (context);
        install_context_actions ();

        var drag = new Gtk.GestureDrag () { button = Gdk.BUTTON_PRIMARY };
        drag.drag_update.connect (on_drag_update);
        drag.drag_end.connect ((offset_x, offset_y) => {
            dragging = false;
            finish_border_drag (offset_x, offset_y);
            if (object_drag != 0) {
                finish_object_drag.begin ();
            }
            apply_painter ();
        });
        pages_box.add_controller (drag);

        pages_box.cursor = new Gdk.Cursor.from_name ("text", null);
        var motion = new Gtk.EventControllerMotion ();
        motion.motion.connect ((x, y) => {
            int page;
            double px, py;
            if (object_drag != 0) {
                return;
            }
            var found = locate (x, y, out page, out px, out py);
            if (found) {
                var cursor = cursor_for (page, px, py);
                if (cursor == "text") {
                    probe_border.begin (page, px, py);
                } else {
                    pages_box.cursor = new Gdk.Cursor.from_name (cursor, null);
                }
            }
        });
        pages_box.add_controller (motion);
        OculusCraft.Style.add_context_menu_keys (canvas, () => show_context_menu_at_caret ());

        // Text dropped from another app lands where it is dropped.
        var drop = new Gtk.DropTarget (typeof (string), Gdk.DragAction.COPY);
        drop.drop.connect ((value, x, y) => {
            int page;
            double px, py;
            var text = value.get_string ();
            var located = locate (x, y, out page, out px, out py);
            if (edit_state == null || text == null || text == "" || !located) {
                return false;
            }
            drop_text.begin (page, px, py, text);
            return true;
        });
        pages_box.add_controller (drop);
    }

    /** Moves keyboard focus on from the document, going round to the other end of the window if need be. */
    private void leave_document (Gtk.DirectionType direction) {
        // Asking the window to move the focus on leaves it on the canvas, so look outwards from here: the
        // widgets after (or before) the canvas, then those after its parent, and so on.
        var backward = direction == Gtk.DirectionType.TAB_BACKWARD;
        for (Gtk.Widget w = canvas; w.get_parent () != null; w = w.get_parent ()) {
            for (var next = backward ? w.get_prev_sibling () : w.get_next_sibling (); next != null;
                 next = backward ? next.get_prev_sibling () : next.get_next_sibling ()) {
                if (next.child_focus (direction)) {
                    return;
                }
            }
        }
        var window = get_root () as Gtk.Window;
        var header = window != null ? window.get_titlebar () : null;
        if (header == null || !header.get_visible () || !header.child_focus (direction)) {
            // In Focus Mode there is nothing but the document: start again from the top of the window.
            format_bar.child_focus (direction);
        }
    }

    private void resize_object (double dw, double dh) {
        var r = edit_state.object_rect;
        var b = new Json.Builder ();
        b.begin_object ()
            .set_member_name ("width").add_double_value (double.max (6, r.w + dw))
            .set_member_name ("height").add_double_value (double.max (6, r.h + dh))
            .end_object ();
        run.begin ("arrange.bounds", Json.to_string (b.get_root (), false), false);
    }

    /** Selects the next (or previous) picture, shape or other object, for the keyboard. */
    public async void select_next_object (bool backward) {
        if (edit_state == null) {
            return;
        }
        canvas.grab_focus ();
        yield run ("quill.selectNextObject", backward ? "{\"backward\":true}" : null);
    }

    private async void nudge_object (uint keyval, double dx, double dy) {
        var result = yield run ("arrange.nudge", "{\"dx\":%g,\"dy\":%g}".printf (dx, dy), false);
        if (result.ok) {
            return;
        }
        string command;
        switch (keyval) {
            case Gdk.Key.Left: case Gdk.Key.KP_Left: command = "caret.left"; break;
            case Gdk.Key.Right: case Gdk.Key.KP_Right: command = "caret.right"; break;
            case Gdk.Key.Up: case Gdk.Key.KP_Up: command = "caret.up"; break;
            default: command = "caret.down"; break;
        }
        yield run (command);
    }

    private bool on_key_pressed (uint keyval, uint keycode, Gdk.ModifierType state) {
        if (edit_state == null) {
            return false;
        }
        var ctrl = (state & Gdk.ModifierType.CONTROL_MASK) != 0;
        var shift = (state & Gdk.ModifierType.SHIFT_MASK) != 0;
        var alt = (state & Gdk.ModifierType.ALT_MASK) != 0;
        var ext = shift ? "{\"extend\":true}" : null;

        // Ctrl+Tab leaves the document, since a plain Tab types one. (Undo, Redo, Find and the
        // formatting shortcuts are window actions, see MainWindow.)
        if (ctrl && !alt && (keyval == Gdk.Key.Tab || keyval == Gdk.Key.ISO_Left_Tab)) {
            leave_document (shift ? Gtk.DirectionType.TAB_BACKWARD : Gtk.DirectionType.TAB_FORWARD);
            return true;
        }

        if (ctrl && !alt) {
            switch (Gdk.keyval_to_lower (keyval)) {
                case Gdk.Key.x:
                    cut ();
                    return true;
                case Gdk.Key.c:
                    copy ();
                    return true;
                case Gdk.Key.v:
                    if (shift) {
                        paste_as_text ();
                    } else {
                        paste ();
                    }
                    return true;
                case Gdk.Key.a:
                    select_all ();
                    return true;
                default:
                    break;
            }
        }

        // Alt+arrows resize a selected object. (Shift+arrows stay text selection.)
        if (edit_state.object_selected && alt && !ctrl && !shift) {
            double dw = 0, dh = 0;
            switch (keyval) {
                case Gdk.Key.Left: case Gdk.Key.KP_Left: dw = -6; break;
                case Gdk.Key.Right: case Gdk.Key.KP_Right: dw = 6; break;
                case Gdk.Key.Up: case Gdk.Key.KP_Up: dh = -6; break;
                case Gdk.Key.Down: case Gdk.Key.KP_Down: dh = 6; break;
                default: break;
            }
            if (dw != 0 || dh != 0) {
                resize_object (dw, dh);
                return true;
            }
        }

        // Arrow keys nudge a selected floating object (Ctrl: one point at a time); an inline
        // object, which can't be nudged, moves the caret as usual.
        if (edit_state.object_selected && !shift && !alt) {
            double dx = 0, dy = 0;
            var step = ctrl ? 1.0 : 6.0;
            switch (keyval) {
                case Gdk.Key.Left: case Gdk.Key.KP_Left: dx = -step; break;
                case Gdk.Key.Right: case Gdk.Key.KP_Right: dx = step; break;
                case Gdk.Key.Up: case Gdk.Key.KP_Up: dy = -step; break;
                case Gdk.Key.Down: case Gdk.Key.KP_Down: dy = step; break;
                default: break;
            }
            if (dx != 0 || dy != 0) {
                nudge_object.begin (keyval, dx, dy);
                return true;
            }
        }

        string? command = null;
        switch (keyval) {
            case Gdk.Key.Left:
            case Gdk.Key.KP_Left:
                command = ctrl ? "caret.wordLeft" : "caret.left";
                break;
            case Gdk.Key.Right:
            case Gdk.Key.KP_Right:
                command = ctrl ? "caret.wordRight" : "caret.right";
                break;
            case Gdk.Key.Up:
            case Gdk.Key.KP_Up:
                command = ctrl ? "caret.paraUp" : "caret.up";
                break;
            case Gdk.Key.Down:
            case Gdk.Key.KP_Down:
                command = ctrl ? "caret.paraDown" : "caret.down";
                break;
            case Gdk.Key.Home:
            case Gdk.Key.KP_Home:
                command = ctrl ? "caret.docStart" : "caret.home";
                break;
            case Gdk.Key.End:
            case Gdk.Key.KP_End:
                command = ctrl ? "caret.docEnd" : "caret.end";
                break;
            case Gdk.Key.Page_Up:
            case Gdk.Key.KP_Page_Up:
                command = "caret.pageUp";
                break;
            case Gdk.Key.Page_Down:
            case Gdk.Key.KP_Page_Down:
                command = "caret.pageDown";
                break;
            default:
                break;
        }
        if (command != null) {
            run.begin (command, ext);
            return true;
        }

        switch (keyval) {
            case Gdk.Key.Return:
            case Gdk.Key.KP_Enter:
                run.begin (shift ? "text.lineBreak" : "text.newParagraph");
                return true;
            case Gdk.Key.Tab:
                run.begin ("text.tab");
                return true;
            case Gdk.Key.ISO_Left_Tab:
                run.begin ("text.backTab");
                return true;
            case Gdk.Key.BackSpace:
                run.begin (ctrl ? "text.deleteWordBack" : "text.backspace");
                return true;
            case Gdk.Key.Delete:
            case Gdk.Key.KP_Delete:
                if (shift && !ctrl) {
                    cut ();
                } else {
                    run.begin (ctrl ? "text.deleteWordForward" : "text.delete");
                }
                return true;
            case Gdk.Key.Insert:
                if (shift) {
                    paste ();
                    return true;
                }
                return false;
            case Gdk.Key.Escape:
                if (find_bar.hide_bar ()) {
                    return true;
                }
                if (edit_state.has_selection && !edit_state.object_selected) {
                    run.begin ("select.collapse");
                    return true;
                }
                if (edit_state.story != null) {
                    leave_story ();
                    return true;
                }
                if (edit_state.has_selection) {
                    run.begin ("select.collapse");
                    return true;
                }
                var window = get_root () as MainWindow;
                return window != null && window.leave_focus_mode ();
            default:
                return false;
        }
    }

    /**
     * Maps a point in `pages_box` to a page and the point on it, in points. Outside every page
     * (the gap, a margin) it picks the nearest page and clamps, so a drag past an edge still
     * extends the selection.
     */
    private bool locate (double x, double y, out int page, out double pt_x, out double pt_y) {
        page = -1;
        pt_x = pt_y = 0;
        if (pages.length == 0) {
            return false;
        }

        // `slots` are relative to the scrolled content, which starts at the box's margin.
        double content_y = y + PAGE_MARGIN;
        int best = 0;
        for (int i = 0; i < slots.length; i++) {
            if (content_y >= slots[i].y) {
                best = i;
            }
        }
        page = best;

        Graphene.Rect bounds;
        if (!pages[page].compute_bounds (pages_box, out bounds)) {
            return false;
        }
        double px_per_pt = zoom * 96.0 / 72.0;
        double w = sizes[page].width * zoom;
        double h = sizes[page].height * zoom;
        double lx = (x - bounds.origin.x).clamp (0, w - 1);
        double ly = (y - bounds.origin.y).clamp (0, h - 1);
        pt_x = lx / px_per_pt;
        pt_y = ly / px_per_pt;
        return true;
    }

    private bool hovering = false;
    private bool hover_waiting = false;
    private int hover_page;
    private double hover_x;
    private double hover_y;

    /** The pointer's shape over the text: a resize arrow on a table's column or row border. */
    public string hover_cursor { get; private set; default = "text"; }

    private async bool on_border (int page, double x, double y) {
        var found = yield session.execute ("table.resizeDrag", border_params (page, x, y, x, y));
        return found.ok;
    }

    // One question at a time, always about where the pointer is now.
    public async void probe_border (int page, double x, double y) {
        hover_page = page;
        hover_x = x;
        hover_y = y;
        hover_waiting = true;
        if (hovering) {
            return;
        }
        hovering = true;
        while (hover_waiting) {
            hover_waiting = false;
            var px = hover_x;
            var py = hover_y;
            var shape = "text";
            if (yield on_border (hover_page, px, py)) {
                // Still on it a little to the side: a row's border runs that way, a column's does not.
                var row = (yield on_border (hover_page, px + 8, py)) && (yield on_border (hover_page, px - 8, py));
                shape = row ? "row-resize" : "col-resize";
            }
            hover_cursor = shape;
            if (object_drag == 0) {
                pages_box.cursor = new Gdk.Cursor.from_name (shape, null);
            }
        }
        hovering = false;
    }

    private bool border_probe = false;
    private int border_page = -1;
    private double border_x;
    private double border_y;
    private double[]? border_end = null;

    private static string border_params (int page, double x, double y, double to_x, double to_y) {
        var a = new Json.Builder ();
        a.begin_object ()
            .set_member_name ("page").add_int_value (page)
            .set_member_name ("x").add_double_value (x)
            .set_member_name ("y").add_double_value (y)
            .set_member_name ("toX").add_double_value (to_x)
            .set_member_name ("toY").add_double_value (to_y)
            .end_object ();
        return Json.to_string (a.get_root (), false);
    }

    private void finish_border_drag (double offset_x, double offset_y) {
        if (border_probe) {
            border_end = { offset_x, offset_y };
            return;
        }
        var page = border_page;
        border_page = -1;
        if (page < 0 || (Math.fabs (offset_x) < 3 && Math.fabs (offset_y) < 3)) {
            return;
        }
        double px_per_pt = zoom * 96.0 / 72.0;
        run.begin ("table.resizeDrag", border_params (page, border_x, border_y,
            border_x + offset_x / px_per_pt, border_y + offset_y / px_per_pt), false);
    }

    private static string point_params (int page, double x, double y, bool extend) {
        var c = new char[double.DTOSTR_BUF_SIZE];
        var cx = x.format (c, "%.2f");
        var c2 = new char[double.DTOSTR_BUF_SIZE];
        var cy = y.format (c2, "%.2f");
        return "{\"page\":%d,\"x\":%s,\"y\":%s%s}".printf (page, cx, cy, extend ? ",\"extend\":true" : "");
    }

    private void on_pressed (int n_press, double x, double y) {
        if (edit_state == null) {
            return;
        }
        canvas.grab_focus ();

        int page;
        double px, py;
        if (!locate (x, y, out page, out px, out py)) {
            return;
        }
        var shift = (pages_box.get_display ().get_default_seat ().get_keyboard () != null)
            && ((get_current_modifiers () & Gdk.ModifierType.SHIFT_MASK) != 0);

        press_page = page;
        press_x = x;
        press_y = y;
        dragging = n_press == 1;
        object_drag = 0;

        if (n_press == 1 && !shift && begin_object_drag (page, px, py)) {
            dragging = false;
            return;
        }

        switch (n_press) {
            case 1:
                click_text_or_object.begin (page, px, py, shift);
                break;
            case 2:
                select_unit.begin (page, px, py, "select.word");
                break;
            default:
                select_unit.begin (page, px, py, "select.paragraph");
                break;
        }
    }

    /** A click selects the object under it if there is one, and otherwise places the caret. */
    private async void click_text_or_object (int page, double px, double py, bool shift) {
        if (!shift) {
            // A press on a table's border drags the column or row, as in Word and Writer.
            border_probe = true;
            border_end = null;
            var border = yield run ("table.resizeDrag", border_params (page, px, py, px, py), false);
            border_probe = false;
            if (border.ok) {
                dragging = false;
                border_page = page;
                border_x = px;
                border_y = py;
                if (border_end != null) {
                    // Let go before the answer arrived.
                    finish_border_drag (border_end[0], border_end[1]);
                }
                return;
            }
            var hit = yield run ("quill.selectObjectAt", point_params (page, px, py, false), false);
            if (hit.ok && hit.result != null && hit.result.contains ("true")) {
                dragging = false;
                return;
            }
        }
        yield run ("quill.click", point_params (page, px, py, shift), false);
    }

    /** A press on the selected object's handle resizes it, and on its body moves it. */
    private bool begin_object_drag (int page, double px, double py) {
        var state = edit_state;
        if (state == null || !state.object_selected || state.object_rect.page != page) {
            return false;
        }
        var r = state.object_rect;
        var hit = object_part_at (page, px, py);
        if (hit < 0) {
            return false;
        }
        object_drag = hit < 8 ? 2 : 1;
        object_handle = hit;
        object_start = r;
        object_now = r;
        return true;
    }

    /** What of the selected object is at a point: a handle 0 to 7, its body 8, or -1 for neither. */
    private int object_part_at (int page, double px, double py) {
        var state = edit_state;
        if (state == null || !state.object_selected || state.object_rect.page != page) {
            return -1;
        }
        var r = state.object_rect;
        var px_per_pt = zoom * 96.0 / 72.0;
        var xs = new double[8];
        var ys = new double[8];
        PageWidget.handle_points (r, xs, ys);
        for (int i = 0; i < 8; i++) {
            if (Math.fabs (xs[i] - px) * px_per_pt <= 7 && Math.fabs (ys[i] - py) * px_per_pt <= 7) {
                return i;
            }
        }
        return px >= r.x && px <= r.x + r.w && py >= r.y && py <= r.y + r.h ? 8 : -1;
    }

    /** The pointer over a point on a page: resize arrows on handles, move on an object, else a text beam. */
    public string cursor_for (int page, double px, double py) {
        const string[] CURSORS = { "nw-resize", "n-resize", "ne-resize", "e-resize",
                                   "se-resize", "s-resize", "sw-resize", "w-resize", "move" };
        var part = object_part_at (page, px, py);
        return part < 0 ? "text" : CURSORS[part];
    }

    private void update_object_drag (double offset_x, double offset_y) {
        var px_per_pt = zoom * 96.0 / 72.0;
        var dx = offset_x / px_per_pt;
        var dy = offset_y / px_per_pt;
        var r = object_start;
        double left = r.x;
        double top = r.y;
        double right = r.x + r.w;
        double bottom = r.y + r.h;
        if (object_drag == 1) {
            left += dx; right += dx; top += dy; bottom += dy;
        } else {
            // Handles run clockwise from the top left: corners and edge midpoints.
            var h = object_handle;
            if (h == 0 || h == 6 || h == 7) { left += dx; }
            if (h == 2 || h == 3 || h == 4) { right += dx; }
            if (h == 0 || h == 1 || h == 2) { top += dy; }
            if (h == 4 || h == 5 || h == 6) { bottom += dy; }
        }
        if (right - left < 6) {
            if (object_handle == 0 || object_handle == 6 || object_handle == 7) { left = right - 6; } else { right = left + 6; }
        }
        if (bottom - top < 6) {
            if (object_handle == 0 || object_handle == 1 || object_handle == 2) { top = bottom - 6; } else { bottom = top + 6; }
        }
        object_now = Engine.EditState.Rect () { page = r.page, x = left, y = top, w = right - left, h = bottom - top };
        if (r.page < pages.length) {
            pages[r.page].set_ghost (object_now);
        }
    }

    private async void finish_object_drag () {
        var mode = object_drag;
        object_drag = 0;
        if (object_start.page < pages.length) {
            pages[object_start.page].set_ghost (null);
        }
        var r = object_now;
        if (Math.fabs (r.x - object_start.x) < 0.5 && Math.fabs (r.y - object_start.y) < 0.5
            && Math.fabs (r.w - object_start.w) < 0.5 && Math.fabs (r.h - object_start.h) < 0.5) {
            return;
        }
        var b = new Json.Builder ();
        b.begin_object ()
            .set_member_name ("page").add_int_value (r.page)
            .set_member_name ("x").add_double_value (r.x)
            .set_member_name ("y").add_double_value (r.y);
        if (mode == 2) {
            b.set_member_name ("width").add_double_value (r.w).set_member_name ("height").add_double_value (r.h);
        }
        b.end_object ();
        yield run ("arrange.bounds", Json.to_string (b.get_root (), false), false);
    }

    private async void drop_text (int page, double px, double py, string text) {
        yield run ("caret.set", point_params (page, px, py, false), false);
        yield run ("text.insert", json_text (text));
    }

    private async void select_unit (int page, double px, double py, string command) {
        var before = edit_state.story;
        var params = point_params (page, px, py, false);
        if (command == "select.word" && layout_mode == "print") {
            params = params.substring (0, params.length - 1) + ",\"double\":true}";
        }
        yield run ("quill.click", params, false);
        if (command == "select.word" && layout_mode == "outline" && edit_state.has_caret
            && px < edit_state.caret.x && edit_state.caret.x - px < 30) {
            // Left of where the line starts is the heading's marker.
            yield run ("outline.toggle", null, false);
            return;
        }
        // A double press that opened a header or footer puts the caret there; there is no word to take.
        if (edit_state.story == before || edit_state.story == null) {
            yield run (command, null, false);
        }
    }

    /** Puts the caret back in the body text. */
    public void leave_story () {
        run.begin ("quill.leaveStory");
    }

    private Gdk.ModifierType get_current_modifiers () {
        var seat = pages_box.get_display ().get_default_seat ();
        var keyboard = seat != null ? seat.get_keyboard () : null;
        return keyboard != null ? keyboard.modifier_state : 0;
    }

    private void on_drag_update (double offset_x, double offset_y) {
        if (object_drag != 0) {
            update_object_drag (offset_x, offset_y);
            return;
        }
        // While it is unknown whether the press was on a table border, nothing is selected yet.
        if (!dragging || edit_state == null || border_probe || border_page >= 0) {
            return;
        }
        // Wait for a real drag, so a slightly shaky click stays a click.
        if (!drag_in_flight && Math.fabs (offset_x) < 3 && Math.fabs (offset_y) < 3 && !drag_dirty) {
            return;
        }
        drag_off_x = offset_x;
        drag_off_y = offset_y;
        drag_dirty = true;
        pump_drag.begin ();
    }

    /** Sends the latest drag position, at most one command at a time so the queue cannot back up. */
    private async void pump_drag () {
        if (drag_in_flight) {
            return;
        }
        drag_in_flight = true;
        while (drag_dirty && dragging) {
            drag_dirty = false;
            int page;
            double px, py;
            if (locate (press_x + drag_off_x, press_y + drag_off_y, out page, out px, out py)) {
                yield run ("caret.set", point_params (page, px, py, true), true);
            }
        }
        drag_dirty = false;
        drag_in_flight = false;
    }

    // --- Introspection (tests) -------------------------------------------------------------

    public PageWidget? page_at (int index) {
        return index >= 0 && index < pages.length ? pages[index] : null;
    }

    public Gtk.Adjustment vertical_adjustment {
        get { return scrolled.vadjustment; }
    }

    /** Types text as if committed by the input method (tests). */
    public void commit_text (string text) {
        im.commit (text);
    }

    /** Page and point under a caret position, in scrolled-window coordinates (tests). */
    public bool caret_point_in_view (out double x, out double y) {
        x = y = 0;
        if (edit_state == null || !edit_state.has_caret) {
            return false;
        }
        var page = page_at (edit_state.caret.page);
        if (page == null) {
            return false;
        }
        Graphene.Rect r;
        Graphene.Rect b;
        page.caret_rect (out r);
        if (!page.compute_bounds (scrolled, out b)) {
            return false;
        }
        x = b.origin.x + r.origin.x;
        y = b.origin.y + r.origin.y;
        return true;
    }

    /** Simulates a click on page `index` at a point in points (tests). */
    public void click_page_at (int index, double pt_x, double pt_y, bool extend = false) {
        run.begin ("caret.set", point_params (index, pt_x, pt_y, extend), false);
    }

    /** Clicks a point on a page the way the mouse does: an object there is selected (tests). */
    public async void click_at (int index, double pt_x, double pt_y) {
        yield click_text_or_object (index, pt_x, pt_y, false);
    }

    public async void double_click_at (int index, double pt_x, double pt_y) {
        yield select_unit (index, pt_x, pt_y, "select.word");
    }

    /** Feeds a key through the same handler the key controller uses (tests). */
    public bool press_key (uint keyval, Gdk.ModifierType state = 0) {
        return on_key_pressed (keyval, 0, state);
    }

    // ---- Context menu: spelling suggestions and the edit commands -------------------------------

    private Gtk.PopoverMenu? context_popover = null;
    private string context_word = "";

    private void install_context_actions () {
        var group = new SimpleActionGroup ();
        var suggest = new SimpleAction ("suggest", VariantType.STRING);
        suggest.activate.connect ((p) => {
            var b = new Json.Builder ();
            b.begin_object ().set_member_name ("text").add_string_value (p.get_string ()).end_object ();
            run.begin ("review.applySuggestion", Json.to_string (b.get_root (), false));
        });
        group.add_action (suggest);
        var ignore = new SimpleAction ("ignore-all", null);
        ignore.activate.connect (() => run.begin ("review.ignoreAll", spell_word_params (), false));
        group.add_action (ignore);
        var add = new SimpleAction ("add-word", null);
        add.activate.connect (() => run.begin ("review.addToDictionary", spell_word_params (), false));
        group.add_action (add);
        var cut = new SimpleAction ("cut", null);
        cut.activate.connect (() => this.cut ());
        group.add_action (cut);
        var copy = new SimpleAction ("copy", null);
        copy.activate.connect (() => this.copy ());
        group.add_action (copy);
        var paste = new SimpleAction ("paste", null);
        paste.activate.connect (() => this.paste ());
        group.add_action (paste);
        var paste_text = new SimpleAction ("paste-text", null);
        paste_text.activate.connect (() => this.paste_as_text ());
        group.add_action (paste_text);
        var select = new SimpleAction ("select-all", null);
        select.activate.connect (() => this.select_all ());
        group.add_action (select);
        pages_box.insert_action_group ("ctx", group);
    }

    private string spell_word_params () {
        var b = new Json.Builder ();
        b.begin_object ().set_member_name ("word").add_string_value (context_word).end_object ();
        return Json.to_string (b.get_root (), false);
    }

    /** The context menu for the keyboard: at the selected object, or else at the caret. */
    public void show_context_menu_at_caret () {
        var state = edit_state;
        if (state == null || pages.length == 0) {
            return;
        }
        double px_per_pt = zoom * 96.0 / 72.0;
        var at_object = state.object_selected;
        var index = at_object ? state.object_rect.page : state.caret.page;
        if (index < 0 || index >= pages.length) {
            return;
        }
        if (!at_object) {
            scroll_to_caret ();
        }
        Graphene.Rect bounds;
        if (!pages[index].compute_bounds (pages_box, out bounds)) {
            return;
        }
        var r = at_object ? state.object_rect : state.caret;
        show_context_menu.begin (bounds.origin.x + r.x * px_per_pt, bounds.origin.y + (r.y + r.h) * px_per_pt, false);
    }

    private async void show_context_menu (double x, double y, bool move_caret = true) {
        if (edit_state == null) {
            return;
        }
        canvas.grab_focus ();
        int page;
        double px, py;
        if (!locate (x, y, out page, out px, out py)) {
            return;
        }
        // A right-click inside the selection keeps it; elsewhere it moves the caret first.
        // A right-click on a picture or shape selects it, so its own commands are in the menu.
        if (move_caret && !has_selection) {
            var hit = yield run ("quill.selectObjectAt", point_params (page, px, py, false), false);
            if (!(hit.ok && hit.result != null && hit.result.contains ("true"))) {
                yield run ("caret.set", point_params (page, px, py, false), false);
            }
        }

        var menu = new Menu ();
        context_word = "";
        var spelling = yield run ("review.suggestions", null, false);
        if (spelling.ok && spelling.result != null && spelling.result != "null") {
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (spelling.result);
                var issue = parser.get_root ().get_object ();
                context_word = issue.get_string_member_with_default ("text", "");
                var suggestions = new Menu ();
                var found = issue.has_member ("suggestions") ? issue.get_array_member ("suggestions") : null;
                if (found != null) {
                    foreach (var node in found.get_elements ()) {
                        var item = new MenuItem (node.get_string (), null);
                        item.set_action_and_target_value ("ctx.suggest", new Variant.string (node.get_string ()));
                        suggestions.append_item (item);
                    }
                }
                if (suggestions.get_n_items () == 0) {
                    suggestions.append (_("No Suggestions"), "ctx.none");
                }
                menu.append_section (null, suggestions);
                if (issue.get_string_member_with_default ("kind", "") == "spelling") {
                    var words = new Menu ();
                    words.append (_("Ignore All"), "ctx.ignore-all");
                    words.append (_("Add to Dictionary"), "ctx.add-word");
                    menu.append_section (null, words);
                }
            } catch (Error e) {
                debug ("bad suggestions: %s", e.message);
            }
        }

        var edit = new Menu ();
        edit.append (_("Cut"), "ctx.cut");
        edit.append (_("Copy"), "ctx.copy");
        edit.append (_("Paste"), "ctx.paste");
        edit.append (_("Paste as Plain Text"), "ctx.paste-text");
        menu.append_section (null, edit);
        if (edit_state.object_selected) {
            var object_section = new Menu ();
            object_section.append (_("Format Object…"), "win.format-object");
            if (edit_state.object_is_picture) {
                object_section.append (_("Crop…"), "win.crop-picture");
            }
            if ((yield WordFeatures.embedded_name (this)) != null) {
                object_section.append (_("Save Embedded File…"), "win.save-embedded");
                object_section.append (_("Open Embedded File"), "win.open-embedded");
            }
            object_section.append (_("Insert Caption…"), "win.insert-caption");
            menu.append_section (null, object_section);
        }
        if (edit_state.in_table) {
            var table_section = new Menu ();
            table_section.append (_("Table Style…"), "win.table-style");
            table_section.append (_("Repeat Header Row"), "win.repeat-header");
            table_section.append (_("Sort…"), "win.table-sort");
            menu.append_section (null, table_section);
        }
        var more = new Menu ();
        more.append (_("Thesaurus…"), "win.thesaurus");
        more.append (_("Font…"), "win.font-dialog");
        more.append (_("Paragraph…"), "win.paragraph-dialog");
        more.append (_("Link…"), "win.insert-link");
        more.append (_("Select All"), "ctx.select-all");
        more.append (_("New Comment"), "win.new-comment");
        menu.append_section (null, more);

        if (context_popover != null) {
            context_popover.unparent ();
        }
        context_popover = new Gtk.PopoverMenu.from_model (menu) {
            has_arrow = false,
            halign = Gtk.Align.START
        };
        context_popover.set_parent (pages_box);
        context_popover.pointing_to = { (int) x, (int) y, 1, 1 };
        // Typing goes on in the document once the menu is gone, unless it opened a dialog.
        context_popover.closed.connect (() => canvas.grab_focus ());
        context_popover.popup ();
        // pages_box does not lay out popovers, so ask for the menu's full size here or it shows clipped.
        context_popover.present ();
    }
}
