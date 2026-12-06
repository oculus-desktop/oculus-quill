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

    public void show_texture (Gdk.Texture? new_texture, double scale) {
        texture = new_texture;
        texture_scale = scale;
        queue_draw ();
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
    }
}
