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
public class Quill.DocumentView : Gtk.Box {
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

    /** Emitted when the zoom, the current page or the page count changes. */
    public signal void state_changed ();
    /** Emitted whenever the editing state (caret, format, undo, dirty) changes. */
    public signal void edit_state_changed ();

    /** The latest editing state from the engine; null before a document is open. */
    public Engine.EditState? edit_state { get; private set; }

    private Gtk.ScrolledWindow scrolled;
    private Gtk.Box pages_box;
    private Gtk.Label page_label;
    private Gtk.Button zoom_label_button;
    private Gtk.Stack content_stack;

    private PageWidget[] pages = {};
    private Engine.Session.PageSize[] sizes = {};
    private ViewMath.PageSlot[] slots = {};

    private int generation = 0;
    private bool opening = false;
    private uint refresh_source = 0;
    private bool refresh_is_idle = false;
    private double pending_anchor = -1;
    private int64 reveal_until = 0;

    private Gtk.IMMulticontext im;
    private Gtk.SearchBar search_bar;
    private Gtk.SearchEntry search_entry;
    private Gtk.Label search_status;
    private Gtk.ToggleButton bold_button;
    private Gtk.ToggleButton italic_button;
    private Gtk.ToggleButton underline_button;
    private Gtk.SpinButton size_spin;
    private Gtk.Revealer format_revealer;
    private bool syncing_format = false;
    private uint blink_source = 0;
    private bool blink_on = true;

    // Mouse selection.
    private int press_page = -1;
    private double press_x;
    private double press_y;
    private bool dragging = false;
    private bool drag_in_flight = false;
    private bool drag_dirty = false;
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
        scrolled.add_css_class ("quill-canvas");

        var spinner = new Gtk.Spinner () {
            spinning = true,
            width_request = 32,
            height_request = 32,
            halign = Gtk.Align.CENTER,
            valign = Gtk.Align.CENTER
        };
        content_stack = new Gtk.Stack ();
        content_stack.add_named (scrolled, "pages");
        content_stack.add_named (spinner, "loading");
        content_stack.visible_child_name = "pages";
        content_stack.vexpand = true;

        append (build_format_bar ());
        append (build_search_bar ());
        append (content_stack);
        append (build_status_bar ());
        setup_input ();

        var vadj = scrolled.vadjustment;
        vadj.value_changed.connect (() => schedule_refresh (0));
        vadj.changed.connect (on_adjustment_changed);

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

    private Gtk.Widget build_status_bar () {
        page_label = new Gtk.Label ("") {
            halign = Gtk.Align.START,
            margin_start = 6
        };
        page_label.add_css_class ("numeric");

        var zoom_out = new Gtk.Button.from_icon_name ("zoom-out-symbolic") {
            action_name = "win.zoom-out",
            tooltip_text = _("Zoom Out")
        };
        zoom_out.add_css_class ("flat");

        zoom_label_button = new Gtk.Button.with_label ("100%") {
            action_name = "win.zoom-reset",
            tooltip_text = _("Reset Zoom")
        };
        zoom_label_button.add_css_class ("flat");
        zoom_label_button.add_css_class ("numeric");

        var zoom_in = new Gtk.Button.from_icon_name ("zoom-in-symbolic") {
            action_name = "win.zoom-in",
            tooltip_text = _("Zoom In")
        };
        zoom_in.add_css_class ("flat");

        var fit_width = new Gtk.Button.from_icon_name ("zoom-fit-best-symbolic") {
            action_name = "win.zoom-fit-width",
            tooltip_text = _("Fit Page Width")
        };
        fit_width.add_css_class ("flat");

        var bar = new Gtk.ActionBar ();
        bar.pack_start (page_label);
        bar.pack_end (zoom_in);
        bar.pack_end (zoom_label_button);
        bar.pack_end (zoom_out);
        bar.pack_end (fit_width);

        update_status ();
        return bar;
    }

    // --- Opening ---------------------------------------------------------------------------

    /** Opens `path`. Returns null on success or a message on failure; the old document stays. */
    public async string? open (string path) {
        opening = true;
        if (pages.length == 0) {
            content_stack.visible_child_name = "loading";
        }

        return adopt (yield session.open (path));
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
        load (result.sizes);
        update_cursor ();
        sync_format ();
        edit_state_changed ();
        scrolled.grab_focus ();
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

    private void update_status () {
        if (pages.length == 0) {
            page_label.label = "";
        } else {
            page_label.label = _("Page %d of %d").printf (current_page + 1, pages.length);
        }
        zoom_label_button.label = "%d%%".printf ((int) Math.round (zoom * 100));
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
        double want = ViewMath.render_scale (sizes[index].width, sizes[index].height, zoom, device_scale ());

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
                page.show_texture (rendered.texture, want, rendered.revision);
            }
        });
    }

    private void cancel_all () {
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
        if (result.state != null) {
            apply_state (result.state, result.sizes, reveal);
        }
        return result;
    }

    private void apply_state (Engine.EditState state, Engine.Session.PageSize[]? new_sizes, bool reveal) {
        var old = edit_state;
        edit_state = state;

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
        if (edit_state == null || !edit_state.has_caret || !scrolled.has_focus) {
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

        if (top - margin < vadj.value) {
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

    public void cut () {
        copy_selection.begin (true);
    }

    private async void copy_selection (bool remove) {
        var result = yield run (remove ? "edit.cut" : "edit.copy");
        var text = text_of (result);
        if (text != null && text != "") {
            get_clipboard ().set_text (text);
        }
    }

    public void paste () {
        paste_clipboard.begin ();
    }

    private async void paste_clipboard () {
        try {
            var text = yield get_clipboard ().read_text_async (null);
            if (text != null && text != "") {
                var params = new Json.Builder ();
                params.begin_object ().set_member_name ("text").add_string_value (text).end_object ();
                yield run ("edit.paste", Json.to_string (params.get_root (), false));
            }
        } catch (Error e) {
            debug ("paste: %s", e.message);
        }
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
        search_entry.text = text;
    }

    public void show_find () {
        search_bar.search_mode_enabled = true;
        search_entry.grab_focus ();
    }

    private Gtk.Widget build_search_bar () {
        search_entry = new Gtk.SearchEntry () {
            placeholder_text = _("Find in document"),
            width_chars = 32
        };
        search_status = new Gtk.Label ("");
        search_status.add_css_class ("dim-label");
        search_status.add_css_class ("numeric");

        var previous = new Gtk.Button.from_icon_name ("go-up-symbolic") {
            tooltip_text = _("Previous Match")
        };
        var next = new Gtk.Button.from_icon_name ("go-down-symbolic") {
            tooltip_text = _("Next Match")
        };

        var box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
        box.append (search_entry);
        box.append (search_status);
        box.append (previous);
        box.append (next);

        search_bar = new Gtk.SearchBar () {
            child = box
        };
        search_bar.connect_entry (search_entry);

        search_entry.search_changed.connect (() => find_text.begin (true));
        search_entry.activate.connect (() => find_text.begin (true));
        next.clicked.connect (() => find_text.begin (true));
        previous.clicked.connect (() => find_text.begin (false));
        search_entry.next_match.connect (() => find_text.begin (true));
        search_entry.previous_match.connect (() => find_text.begin (false));
        search_bar.notify["search-mode-enabled"].connect (() => {
            if (!search_bar.search_mode_enabled) {
                search_status.label = "";
                scrolled.grab_focus ();
            }
        });
        return search_bar;
    }

    private async void find_text (bool forward) {
        var text = search_entry.text;
        if (text == "") {
            search_status.label = "";
            return;
        }
        var params = json_text (text);
        var counted = yield run ("edit.find", params, false);
        int count = -1;
        if (counted.ok && counted.result != null) {
            var parser = new Json.Parser ();
            try {
                parser.load_from_data (counted.result);
                count = (int) parser.get_root ().get_object ().get_int_member_with_default ("count", -1);
            } catch (Error e) {
                debug ("find result: %s", e.message);
            }
        }
        if (count == 0) {
            search_status.label = _("No matches");
            return;
        }
        search_status.label = count > 0 ? ngettext ("%d match", "%d matches", count).printf (count) : "";
        yield run (forward ? "edit.findNext" : "edit.findPrevious", params);
    }

    // --- Formatting bar ---------------------------------------------------------------------

    private Gtk.Widget build_format_bar () {
        bold_button = new Gtk.ToggleButton () {
            icon_name = "format-text-bold-symbolic",
            tooltip_text = Granite.markup_accel_tooltip ({ "<Control>b" }, _("Bold")),
            focus_on_click = false
        };
        italic_button = new Gtk.ToggleButton () {
            icon_name = "format-text-italic-symbolic",
            tooltip_text = Granite.markup_accel_tooltip ({ "<Control>i" }, _("Italic")),
            focus_on_click = false
        };
        underline_button = new Gtk.ToggleButton () {
            icon_name = "format-text-underline-symbolic",
            tooltip_text = Granite.markup_accel_tooltip ({ "<Control>u" }, _("Underline")),
            focus_on_click = false
        };
        bold_button.toggled.connect (() => { if (!syncing_format) toggle_bold (); });
        italic_button.toggled.connect (() => { if (!syncing_format) toggle_italic (); });
        underline_button.toggled.connect (() => { if (!syncing_format) toggle_underline (); });

        size_spin = new Gtk.SpinButton.with_range (6, 96, 1) {
            value = 11,
            tooltip_text = _("Font Size"),
            focus_on_click = false,
            width_chars = 3
        };
        size_spin.value_changed.connect (() => {
            if (!syncing_format) {
                set_font_size (size_spin.value);
                scrolled.grab_focus ();
            }
        });

        var styles = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
        styles.add_css_class ("linked");
        styles.append (bold_button);
        styles.append (italic_button);
        styles.append (underline_button);

        var bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 12) {
            margin_start = 6,
            margin_end = 6,
            margin_top = 4,
            margin_bottom = 4
        };
        bar.append (size_spin);
        bar.append (styles);

        format_revealer = new Gtk.Revealer () {
            child = bar,
            reveal_child = false
        };
        return format_revealer;
    }

    /** Reflects the formatting at the caret in the toolbar. */
    private void sync_format () {
        var state = edit_state;
        if (state == null) {
            return;
        }
        syncing_format = true;
        bold_button.active = state.bold;
        italic_button.active = state.italic;
        underline_button.active = state.underline;
        if (state.size > 0) {
            size_spin.value = state.size;
        }
        syncing_format = false;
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
        scrolled.add_controller (keys);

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
        scrolled.add_controller (focus);

        var click = new Gtk.GestureClick () { button = Gdk.BUTTON_PRIMARY };
        click.pressed.connect (on_pressed);
        click.released.connect (() => dragging = false);
        pages_box.add_controller (click);

        var drag = new Gtk.GestureDrag () { button = Gdk.BUTTON_PRIMARY };
        drag.drag_update.connect (on_drag_update);
        drag.drag_end.connect (() => dragging = false);
        pages_box.add_controller (drag);

        pages_box.cursor = new Gdk.Cursor.from_name ("text", null);
    }

    private bool on_key_pressed (uint keyval, uint keycode, Gdk.ModifierType state) {
        if (edit_state == null) {
            return false;
        }
        var ctrl = (state & Gdk.ModifierType.CONTROL_MASK) != 0;
        var shift = (state & Gdk.ModifierType.SHIFT_MASK) != 0;
        var alt = (state & Gdk.ModifierType.ALT_MASK) != 0;
        var ext = shift ? "{\"extend\":true}" : null;

        if (ctrl && !alt) {
            switch (Gdk.keyval_to_lower (keyval)) {
                case Gdk.Key.z:
                    if (shift) redo (); else undo ();
                    return true;
                case Gdk.Key.y:
                    redo ();
                    return true;
                case Gdk.Key.x:
                    cut ();
                    return true;
                case Gdk.Key.c:
                    copy ();
                    return true;
                case Gdk.Key.v:
                    paste ();
                    return true;
                case Gdk.Key.a:
                    select_all ();
                    return true;
                case Gdk.Key.b:
                    toggle_bold ();
                    return true;
                case Gdk.Key.i:
                    toggle_italic ();
                    return true;
                case Gdk.Key.u:
                    toggle_underline ();
                    return true;
                case Gdk.Key.f:
                    show_find ();
                    return true;
                case Gdk.Key.g:
                    find_text.begin (!shift);
                    return true;
                default:
                    break;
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
                if (edit_state.has_selection) {
                    run.begin ("select.collapse");
                    return true;
                }
                return false;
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
        scrolled.grab_focus ();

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

        switch (n_press) {
            case 1:
                run.begin ("caret.set", point_params (page, px, py, shift), false);
                break;
            case 2:
                select_unit.begin (page, px, py, "select.word");
                break;
            default:
                select_unit.begin (page, px, py, "select.paragraph");
                break;
        }
    }

    private async void select_unit (int page, double px, double py, string command) {
        yield run ("caret.set", point_params (page, px, py, false), false);
        yield run (command, null, false);
    }

    private Gdk.ModifierType get_current_modifiers () {
        var seat = pages_box.get_display ().get_default_seat ();
        var keyboard = seat != null ? seat.get_keyboard () : null;
        return keyboard != null ? keyboard.modifier_state : 0;
    }

    private void on_drag_update (double offset_x, double offset_y) {
        if (!dragging || edit_state == null) {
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

    /** Feeds a key through the same handler the key controller uses (tests). */
    public bool press_key (uint keyval, Gdk.ModifierType state = 0) {
        return on_key_pressed (keyval, 0, state);
    }
}
