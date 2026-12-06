/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Read-only paged view.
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

        append (content_stack);
        append (build_status_bar ());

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

        var result = yield session.open (path);

        opening = false;
        content_stack.visible_child_name = "pages";

        if (!result.ok) {
            schedule_refresh (0);
            return result.error ?? _("The document could not be read.");
        }

        load (result.sizes);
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

        if (page.texture != null && ViewMath.same_scale (page.texture_scale, want)) {
            return;
        }
        if (page.pending != null && ViewMath.same_scale (page.pending_scale, want)) {
            return;
        }
        if (page.pending != null) {
            page.pending.cancel ();
        }

        var cancellable = new Cancellable ();
        page.pending = cancellable;
        page.pending_scale = want;
        int started_in = generation;

        session.render.begin (index, want, cancellable, (obj, res) => {
            var texture = session.render.end (res);

            // A newer document, a newer request for this page, or a release since: drop the result.
            if (started_in != generation || page.pending != cancellable) {
                return;
            }
            page.pending = null;
            if (texture != null && !cancellable.is_cancelled ()) {
                page.show_texture (texture, want);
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

    // --- Introspection (tests) -------------------------------------------------------------

    public PageWidget? page_at (int index) {
        return index >= 0 && index < pages.length ? pages[index] : null;
    }

    public Gtk.Adjustment vertical_adjustment {
        get { return scrolled.vadjustment; }
    }
}
