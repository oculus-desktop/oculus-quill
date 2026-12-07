/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// A second, read-only view of the document being edited: the pane behind View ▸ Split (above and
// below) and View ▸ Side by Side. It shows the same pages at the same zoom as the editing view
// and follows every edit, but scrolls on its own, so one part of a document can be read while
// another is written. With synchronous scrolling on, it scrolls along with the editing view.
public class Quill.MirrorPane : Gtk.Box {
    private const int PAGE_SPACING = 12;
    private const int PAGE_MARGIN = 18;

    public DocumentView source { get; construct; }

    /** Scroll together with the editing view. */
    public bool synchronous {
        get { return _synchronous; }
        set {
            _synchronous = value;
            if (value) {
                follow ();
            }
        }
    }

    private bool _synchronous = false;
    private bool following = false;
    private Gtk.Box pages_box;
    private PageWidget[] pages = {};
    private ViewMath.PageSlot[] slots = {};
    private uint refresh_source = 0;

    public MirrorPane (DocumentView source) {
        Object (source: source, hexpand: true, vexpand: true);
    }

    private Gtk.ScrolledWindow scrolled;
    private Gtk.Adjustment vadjustment { get { return scrolled.vadjustment; } }

    construct {
        add_css_class ("quill-mirror");
        update_property (Gtk.AccessibleProperty.LABEL, _("Second view of the document"), -1);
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
            hscrollbar_policy = Gtk.PolicyType.AUTOMATIC,
            vscrollbar_policy = Gtk.PolicyType.AUTOMATIC
        };
        append (scrolled);

        vadjustment.value_changed.connect (() => {
            schedule_refresh ();
            if (_synchronous && !following) {
                push ();
            }
        });
        vadjustment.changed.connect (schedule_refresh);
        source.edit_state_changed.connect (rebuild);
        source.state_changed.connect (rebuild);
        source.vadjustment.value_changed.connect (follow);
        rebuild ();
    }

    public override void dispose () {
        if (refresh_source != 0) {
            Source.remove (refresh_source);
            refresh_source = 0;
        }
        source.edit_state_changed.disconnect (rebuild);
        source.state_changed.disconnect (rebuild);
        source.vadjustment.value_changed.disconnect (follow);
        base.dispose ();
    }

    /** Number of pages shown; the same as the editing view's once it has caught up. */
    public int page_count { get { return pages.length; } }

    private void follow () {
        if (!_synchronous) {
            return;
        }
        following = true;
        copy_scroll (source.vadjustment, vadjustment);
        following = false;
    }

    private void push () {
        // Scrolling the second view drags the editing view along as well.
        following = true;
        copy_scroll (vadjustment, source.vadjustment);
        following = false;
    }

    private static void copy_scroll (Gtk.Adjustment from, Gtk.Adjustment to) {
        var range_from = from.upper - from.page_size;
        var range_to = to.upper - to.page_size;
        if (range_from <= 0 || range_to <= 0) {
            return;
        }
        to.value = (from.value / range_from) * range_to;
    }

    /** Brings the page list, sizes and rasters in line with the editing view. */
    private void rebuild () {
        var sizes = source.page_sizes;
        var old_count = pages.length;
        var list = new PageWidget[sizes.length];
        for (int i = 0; i < list.length; i++) {
            if (i < old_count) {
                list[i] = pages[i];
            } else {
                list[i] = new PageWidget (i);
                pages_box.append (list[i]);
            }
        }
        for (int i = sizes.length; i < old_count; i++) {
            pages[i].release ();
            pages_box.remove (pages[i]);
        }
        pages = list;

        var zoom = source.zoom;
        var heights = new int[sizes.length];
        for (int i = 0; i < sizes.length; i++) {
            int w = (int) Math.round (sizes[i].width * zoom);
            int h = (int) Math.round (sizes[i].height * zoom);
            pages[i].set_page_size (w, h);
            pages[i].set_zoom (zoom);
            pages[i].update_property (Gtk.AccessibleProperty.LABEL,
                _("Page %d of %d").printf (i + 1, sizes.length), -1);
            heights[i] = h;
        }
        slots = ViewMath.layout_pages (heights, PAGE_SPACING, PAGE_MARGIN);
        schedule_refresh ();
    }

    private void schedule_refresh () {
        if (refresh_source != 0) {
            return;
        }
        refresh_source = Idle.add (() => {
            refresh_source = 0;
            refresh ();
            return Source.REMOVE;
        });
    }

    private void refresh () {
        if (pages.length == 0 || source.edit_state == null) {
            return;
        }
        var height = vadjustment.page_size;
        if (height <= 1) {
            return;
        }
        int first, last;
        ViewMath.visible_range (slots, vadjustment.value, height, height, out first, out last);
        for (int i = 0; i < pages.length; i++) {
            if (i < first - 1 || i > last + 1) {
                pages[i].release ();
            }
        }
        for (int i = first; i <= last; i++) {
            render_page (i);
        }
    }

    private void render_page (int index) {
        if (index < 0 || index >= pages.length) {
            return;
        }
        var page = pages[index];
        var size = source.page_sizes[index];
        double want = ViewMath.render_scale (size.width, size.height, source.zoom, scale_factor);
        uint64 revision = source.edit_state.revision;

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
        source.session.render.begin (index, want, cancellable, (obj, res) => {
            var rendered = source.session.render.end (res);
            if (page.pending != cancellable) {
                return;
            }
            page.pending = null;
            if (rendered != null && !cancellable.is_cancelled ()) {
                page.show_texture (rendered.texture, want, rendered.revision);
            }
        });
    }
}
