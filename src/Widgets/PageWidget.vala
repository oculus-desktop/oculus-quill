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
    private double zoom_now = 1.0;

    // Tiles: a page too big to raster whole is drawn in tiles over the small raster of the whole page.
    // `tile_layers` holds the scale tiles are being drawn at and the one before it, so a zoom keeps showing
    // the old tiles, stretched, until the new ones arrive.
    private struct TileLayer {
        public double scale;    // tile raster scale (device pixels per CSS pixel at 100%)
        public double zoom;     // the view's zoom when this layer was set
        public int raster_width;
        public int raster_height;
    }
    private OculusCraft.LruCache<Engine.Session.Rendered>? tile_cache = null;
    private TileLayer current_layer;
    private TileLayer previous_layer;
    private bool has_tiles = false;
    private bool has_previous_tiles = false;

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
        zoom_now = zoom;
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

    private bool has_object = false;
    private Engine.EditState.Rect object_rect;
    private bool has_ghost = false;
    private Engine.EditState.Rect ghost_rect;

    /** Marks the selected object on this page (null clears), drawn with resize handles. */
    public void set_object (Engine.EditState.Rect? rect) {
        has_object = rect != null;
        if (rect != null) {
            object_rect = rect;
        }
        queue_draw ();
    }

    /** Shows where a dragged object would land (null clears). */
    public void set_ghost (Engine.EditState.Rect? rect) {
        has_ghost = rect != null;
        if (rect != null) {
            ghost_rect = rect;
        }
        queue_draw ();
    }

    /** The eight handle centres of an object's bounds, in points: corners and edge midpoints. */
    public static void handle_points (Engine.EditState.Rect r, double[] xs, double[] ys) {
        xs[0] = r.x;             ys[0] = r.y;
        xs[1] = r.x + r.w / 2;   ys[1] = r.y;
        xs[2] = r.x + r.w;       ys[2] = r.y;
        xs[3] = r.x + r.w;       ys[3] = r.y + r.h / 2;
        xs[4] = r.x + r.w;       ys[4] = r.y + r.h;
        xs[5] = r.x + r.w / 2;   ys[5] = r.y + r.h;
        xs[6] = r.x;             ys[6] = r.y + r.h;
        xs[7] = r.x;             ys[7] = r.y + r.h / 2;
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

    /**
     * Draws this page in tiles from `cache` at `scale` (the view's zoom is `zoom`); `raster_width` x
     * `raster_height` is the page's raster at that scale.
     */
    public void use_tiles (OculusCraft.LruCache<Engine.Session.Rendered> cache, double scale, double zoom,
                           int raster_width, int raster_height) {
        tile_cache = cache;
        if (has_tiles && ViewMath.same_scale (current_layer.scale, scale)) {
            current_layer.zoom = zoom;
            current_layer.raster_width = raster_width;
            current_layer.raster_height = raster_height;
            return;
        }
        if (has_tiles) {
            previous_layer = current_layer;
            has_previous_tiles = true;
        }
        current_layer = TileLayer () { scale = scale, zoom = zoom, raster_width = raster_width, raster_height = raster_height };
        has_tiles = true;
        queue_draw ();
    }

    /** Goes back to one raster for the whole page. */
    public void stop_tiles () {
        if (has_tiles) {
            has_tiles = false;
            has_previous_tiles = false;
            tile_cache = null;
            queue_draw ();
        }
    }

    public bool tiled {
        get { return has_tiles; }
    }

    public string tile_key_for (double scale, int column, int row) {
        return ViewMath.tile_key (index, scale, column, row);
    }

    private void draw_tiles (Gtk.Snapshot snapshot, TileLayer layer) {
        int columns = (layer.raster_width + ViewMath.TILE_SIZE - 1) / ViewMath.TILE_SIZE;
        int rows = (layer.raster_height + ViewMath.TILE_SIZE - 1) / ViewMath.TILE_SIZE;
        // Widget pixels per raster pixel at the zoom now, so tiles from an earlier zoom are stretched to fit.
        double per_raster_px = zoom_now / layer.scale;
        for (int row = 0; row < rows; row++) {
            for (int column = 0; column < columns; column++) {
                // peek: drawing what is cached must not count as using it, or off-screen tiles would never age out.
                var tile = tile_cache.peek (tile_key_for (layer.scale, column, row));
                if (tile == null) {
                    continue;
                }
                var rect = Graphene.Rect ().init (
                    (float) (column * ViewMath.TILE_SIZE * per_raster_px),
                    (float) (row * ViewMath.TILE_SIZE * per_raster_px),
                    (float) (tile.texture.get_width () * per_raster_px),
                    (float) (tile.texture.get_height () * per_raster_px));
                snapshot.append_scaled_texture (tile.texture, Gsk.ScalingFilter.TRILINEAR, rect);
            }
        }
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

    // The colour of the selection, the handles and the drag outline. It is looked up by name: a theme
    // that leaves the accent pale or grey would make them invisible on the white page.
    private Gdk.RGBA highlight_color () {
        Gdk.RGBA found;
        if (get_style_context ().lookup_color ("accent_color", out found)) {
            var hi = float.max (found.red, float.max (found.green, found.blue));
            var lo = float.min (found.red, float.min (found.green, found.blue));
            if (hi - lo > 0.25f) {
                return found;
            }
        }
        return Gdk.RGBA () { red = 0.21f, green = 0.54f, blue = 0.90f, alpha = 1 };
    }

    public override void snapshot (Gtk.Snapshot snapshot) {
        var bounds = Graphene.Rect ().init (0, 0, get_width (), get_height ());

        // The paper is white in light and dark mode alike, as on a printed page.
        snapshot.append_color (Gdk.RGBA () { red = 1, green = 1, blue = 1, alpha = 1 }, bounds);

        if (texture != null) {
            snapshot.append_scaled_texture (texture, Gsk.ScalingFilter.TRILINEAR, bounds);
        }
        if (has_tiles && tile_cache != null) {
            if (has_previous_tiles) {
                draw_tiles (snapshot, previous_layer);
            }
            draw_tiles (snapshot, current_layer);
        }

        // Selection: the accent colour, see-through so the text stays readable.
        if (has_object) {
            var accent = highlight_color ();
            var frame = Graphene.Rect ().init ((float) (object_rect.x * px_per_pt), (float) (object_rect.y * px_per_pt),
                (float) (object_rect.w * px_per_pt), (float) (object_rect.h * px_per_pt));
            var colors = new Gdk.RGBA[] { accent, accent, accent, accent };
            var widths = new float[] { 2, 2, 2, 2 };
            snapshot.append_border (Gsk.RoundedRect ().init_from_rect (frame, 0), widths, colors);
            var xs = new double[8];
            var ys = new double[8];
            handle_points (object_rect, xs, ys);
            var white = Gdk.RGBA () { red = 1, green = 1, blue = 1, alpha = 1 };
            for (int i = 0; i < 8; i++) {
                var box = Graphene.Rect ().init ((float) (xs[i] * px_per_pt) - 5, (float) (ys[i] * px_per_pt) - 5, 10, 10);
                snapshot.append_color (white, box);
                snapshot.append_border (Gsk.RoundedRect ().init_from_rect (box, 0), widths, colors);
            }
        } else if (selection.length > 0) {
            var accent = highlight_color ();
            accent.alpha = 0.32f;
            foreach (var r in selection) {
                snapshot.append_color (accent, Graphene.Rect ().init (
                    (float) (r.x * px_per_pt), (float) (r.y * px_per_pt),
                    (float) (r.w * px_per_pt), (float) (r.h * px_per_pt)));
            }
        }

        if (has_ghost) {
            var accent = highlight_color ();
            var frame = Graphene.Rect ().init ((float) (ghost_rect.x * px_per_pt), (float) (ghost_rect.y * px_per_pt),
                (float) (ghost_rect.w * px_per_pt), (float) (ghost_rect.h * px_per_pt));
            var fill = accent;
            fill.alpha = 0.18f;
            snapshot.append_color (fill, frame);
            snapshot.append_border (Gsk.RoundedRect ().init_from_rect (frame, 0),
                new float[] { 1, 1, 1, 1 }, new Gdk.RGBA[] { accent, accent, accent, accent });
        }

        if (has_caret && caret_on && selection.length == 0 && !has_object) {
            Graphene.Rect c;
            caret_rect (out c);
            // At least one device pixel wide, however far out the document is zoomed.
            snapshot.append_color (Gdk.RGBA () { red = 0, green = 0, blue = 0, alpha = 1 }, c);
        }
    }
}
