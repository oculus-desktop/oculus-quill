/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// One page sheet. Its size is the page's size at the current zoom, independent of the size of the
// raster it shows, so a page keeps its place while a sharper raster renders and the old one is
// stretched in the meantime. With no raster it shows blank white paper.
public class Quill.PageWidget : Gtk.Widget {
    public int index { get; construct; }

    /** The raster being shown, or null. */
    public Gdk.Texture? texture { get; private set; }
    /** Scale (device pixels per CSS pixel at 100%) `texture` was rendered at. */
    public double texture_scale { get; private set; }

    /** Outstanding render request, or null. */
    public Cancellable? pending { get; set; }
    public double pending_scale { get; set; }

    /** Document revision `texture` shows; older than the document's means it is stale. */
    public uint64 texture_revision { get; set; }
    public uint64 pending_revision { get; set; }

    // Caret and selection, in points on this page. Drawn over the raster so they respond
    // instantly, whatever the raster's age.
    private bool has_caret = false;
    private double caret_x;
    private double caret_y;
    private double caret_w;
    private double caret_h;
    private bool caret_on = true;
    private Engine.EditState.Rect[] selection = {};
    /** Widget pixels per point: zoom * 96 / 72. */
    private double px_per_pt = 96.0 / 72.0;

    private int page_width = 816;
    private int page_height = 1056;

    public PageWidget (int index) {
        // Reading order for assistive technology comes with text support (a later milestone).
        Object (index: index, accessible_role: Gtk.AccessibleRole.IMG);
    }

    static construct {
        set_css_name ("quill-page");
    }

    construct {
        halign = Gtk.Align.CENTER;
        valign = Gtk.Align.START;
        add_css_class ("quill-page");
    }

    public void set_page_size (int width, int height) {
        if (width == page_width && height == page_height) {
            return;
        }
        page_width = width;
        page_height = height;
        queue_resize ();
    }

    public void show_texture (Gdk.Texture? new_texture, double scale, uint64 revision = 0) {
        texture = new_texture;
        texture_scale = scale;
        texture_revision = revision;
        queue_draw ();
    }

    public void set_zoom (double zoom) {
        px_per_pt = zoom * 96.0 / 72.0;
        queue_draw ();
    }

    /** Sets (or with null clears) the caret and the selection rectangles that lie on this page. */
    public void set_selection_state (Engine.EditState.Rect? caret, Engine.EditState.Rect[] rects) {
        has_caret = caret != null;
        if (caret != null) {
            caret_x = caret.x;
            caret_y = caret.y;
            caret_w = caret.w;
            caret_h = caret.h;
        }
        selection = rects;
        caret_on = true;
        queue_draw ();
    }

    public void set_caret_visible (bool visible) {
        if (caret_on != visible) {
            caret_on = visible;
            if (has_caret) {
                queue_draw ();
            }
        }
    }

    public bool has_caret_here {
        get { return has_caret; }
    }

    /** The caret's rectangle in this widget's coordinates, or false if it is not on this page. */
    public bool caret_rect (out Graphene.Rect rect) {
        rect = Graphene.Rect ().init (
            (float) (caret_x * px_per_pt), (float) (caret_y * px_per_pt),
            (float) double.max (1.0, caret_w * px_per_pt), (float) (caret_h * px_per_pt));
        return has_caret;
    }

    /** Drops the raster and cancels any render in flight, to bound memory for far-away pages. */
    public void release () {
        if (pending != null) {
            pending.cancel ();
            pending = null;
        }
        if (texture != null) {
            texture = null;
            texture_scale = 0;
            texture_revision = 0;
            queue_draw ();
        }
    }

    public override Gtk.SizeRequestMode get_request_mode () {
        return Gtk.SizeRequestMode.CONSTANT_SIZE;
    }

    public override void measure (Gtk.Orientation orientation, int for_size, out int minimum, out int natural, out int minimum_baseline, out int natural_baseline) {
        minimum = natural = orientation == Gtk.Orientation.HORIZONTAL ? page_width : page_height;
        minimum_baseline = natural_baseline = -1;
    }

    public override void snapshot (Gtk.Snapshot snapshot) {
        var bounds = Graphene.Rect ().init (0, 0, get_width (), get_height ());

        // The paper is white in light and dark mode alike, as on a printed page.
        snapshot.append_color (Gdk.RGBA () { red = 1, green = 1, blue = 1, alpha = 1 }, bounds);

        if (texture != null) {
            snapshot.append_scaled_texture (texture, Gsk.ScalingFilter.TRILINEAR, bounds);
        }

        // Selection: the accent colour, see-through so the text stays readable.
        if (selection.length > 0) {
            var accent = Adw.StyleManager.get_default ().get_accent_color ().to_rgba ();
            accent.alpha = 0.32f;
            foreach (var r in selection) {
                snapshot.append_color (accent, Graphene.Rect ().init (
                    (float) (r.x * px_per_pt), (float) (r.y * px_per_pt),
                    (float) (r.w * px_per_pt), (float) (r.h * px_per_pt)));
            }
        }

        if (has_caret && caret_on && selection.length == 0) {
            Graphene.Rect c;
            caret_rect (out c);
            // At least one device pixel wide, however far out the document is zoomed.
            snapshot.append_color (Gdk.RGBA () { red = 0, green = 0, blue = 0, alpha = 1 }, c);
        }
    }
}
