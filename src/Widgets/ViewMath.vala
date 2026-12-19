/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Pure arithmetic for the paged document view: no GTK, so it is unit-tested without a display.
namespace Quill.ViewMath {
    public const double MIN_ZOOM = 0.25;
    public const double MAX_ZOOM = 4.0;

    /** Largest raster we ask the engine for, in pixels. 36 MP is about 144 MB as RGBA8. */
    public const double MAX_RENDER_PIXELS = 36000000.0;
    /** Longest raster side the engine handles well. */
    public const double MAX_RENDER_SIDE = 12000.0;

    private const double[] ZOOM_STEPS = {
        0.25, 0.33, 0.5, 0.67, 0.75, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 4.0
    };

    public struct PageSlot {
        public int y;
        public int height;
    }

    public double clamp_zoom (double zoom) {
        if (!(zoom == zoom)) { // NaN
            return 1.0;
        }
        return zoom.clamp (MIN_ZOOM, MAX_ZOOM);
    }

    /** The next preset above (direction > 0) or below (direction < 0) `current`. */
    public double step_zoom (double current, int direction) {
        const double EPSILON = 0.005;

        if (direction > 0) {
            foreach (var step in ZOOM_STEPS) {
                if (step > current + EPSILON) {
                    return step;
                }
            }
            return MAX_ZOOM;
        }

        for (int i = ZOOM_STEPS.length - 1; i >= 0; i--) {
            if (ZOOM_STEPS[i] < current - EPSILON) {
                return ZOOM_STEPS[i];
            }
        }
        return MIN_ZOOM;
    }

    /**
     * Device pixels per unzoomed CSS pixel to ask the engine for, reduced when the raster would
     * exceed the pixel or side budget. The view stretches the texture, so a capped page is soft
     * rather than missing.
     */
    public double render_scale (int page_width, int page_height, double zoom, double device_scale) {
        double scale = zoom * device_scale;
        if (page_width <= 0 || page_height <= 0 || !(scale > 0)) {
            return 1.0;
        }

        double pixels = (double) page_width * scale * page_height * scale;
        if (pixels > MAX_RENDER_PIXELS) {
            scale *= Math.sqrt (MAX_RENDER_PIXELS / pixels);
        }

        double longest = (double) int.max (page_width, page_height) * scale;
        if (longest > MAX_RENDER_SIDE) {
            scale *= MAX_RENDER_SIDE / longest;
        }
        return scale;
    }

    // --- Tiles ---------------------------------------------------------------------------------
    //
    // A page too big to raster whole at the zoom asked for is drawn as tiles, only where it is seen. A small
    // raster of the whole page lies under them, so a page that is still being drawn is never blank.

    /** Side of a tile, in device pixels. */
    public const int TILE_SIZE = 512;
    /** A page whose full raster would be larger than this is drawn in tiles. 8 MP is about 32 MB as RGBA8. */
    public const double TILE_MODE_PIXELS = 8000000.0;
    /** Size of the whole-page raster under the tiles. */
    public const double BASE_PIXELS = 2000000.0;
    /** The engine draws at most 16 device pixels per point, which is 12 per CSS pixel. */
    public const double MAX_TILE_SCALE = 12.0;

    public struct TileRange {
        public int first_column;
        public int last_column;
        public int first_row;
        public int last_row;

        public bool is_empty () {
            return last_column < first_column || last_row < first_row;
        }

        public int count () {
            return is_empty () ? 0 : (last_column - first_column + 1) * (last_row - first_row + 1);
        }
    }

    /** True when the page at this zoom is too big to raster whole, so it is drawn in tiles. */
    public bool use_tiles (int page_width, int page_height, double zoom, double device_scale) {
        double scale = zoom * device_scale;
        if (page_width <= 0 || page_height <= 0 || !(scale > 0)) {
            return false;
        }
        return (double) page_width * scale * page_height * scale > TILE_MODE_PIXELS;
    }

    /** The scale tiles are drawn at: the page's full scale, bounded by what the engine draws. */
    public double tile_scale (double zoom, double device_scale) {
        double scale = zoom * device_scale;
        return !(scale > 0) ? 1.0 : double.min (scale, MAX_TILE_SCALE);
    }

    /** The scale of the whole-page raster under the tiles: small enough to draw quickly and keep in memory. */
    public double base_scale (int page_width, int page_height, double zoom, double device_scale) {
        double scale = zoom * device_scale;
        if (page_width <= 0 || page_height <= 0 || !(scale > 0)) {
            return 1.0;
        }
        double pixels = (double) page_width * scale * page_height * scale;
        return pixels > BASE_PIXELS ? scale * Math.sqrt (BASE_PIXELS / pixels) : scale;
    }

    /** Pixels along one side of a page raster at `scale`. */
    public int raster_side (int css_side, double scale) {
        return int.max (1, (int) Math.ceil (css_side * scale));
    }

    /**
     * The tiles that cover the rectangle (`x0`, `y0`) to (`x1`, `y1`) of a `raster_width` x `raster_height`
     * raster, plus `margin` tiles all round so a little scrolling finds them ready.
     */
    public TileRange tile_range (double x0, double y0, double x1, double y1,
                                 int raster_width, int raster_height, int margin = 0) {
        var range = TileRange () { first_column = 0, last_column = -1, first_row = 0, last_row = -1 };
        if (x1 <= 0 || y1 <= 0 || x0 >= raster_width || y0 >= raster_height || x1 <= x0 || y1 <= y0) {
            return range;
        }
        int columns = (raster_width + TILE_SIZE - 1) / TILE_SIZE;
        int rows = (raster_height + TILE_SIZE - 1) / TILE_SIZE;
        range.first_column = int.max (0, (int) Math.floor (x0 / TILE_SIZE) - margin);
        range.last_column = int.min (columns - 1, (int) Math.floor ((x1 - 1) / TILE_SIZE) + margin);
        range.first_row = int.max (0, (int) Math.floor (y0 / TILE_SIZE) - margin);
        range.last_row = int.min (rows - 1, (int) Math.floor ((y1 - 1) / TILE_SIZE) + margin);
        return range;
    }

    /** The pixels a tile covers along one axis: a full tile, or what is left at the page's edge. */
    public int tile_extent (int index, int raster_side) {
        return int.max (0, int.min (TILE_SIZE, raster_side - index * TILE_SIZE));
    }

    /** Cache key of a tile: page, scale (to 1/1000), column and row. */
    public string tile_key (int page, double scale, int column, int row) {
        return "%d:%d:%d:%d".printf (page, (int) Math.round (scale * 1000), column, row);
    }

    /** True when two render scales are close enough that a raster at `a` serves a request for `b`. */
    public bool same_scale (double a, double b) {
        return Math.fabs (a - b) <= 0.02 * b;
    }

    /** Vertical positions of pages stacked top to bottom after `margin`, `spacing` apart. */
    public PageSlot[] layout_pages (int[] heights, int spacing, int margin) {
        var slots = new PageSlot[heights.length];
        int y = margin;
        for (int i = 0; i < heights.length; i++) {
            slots[i] = PageSlot () { y = y, height = heights[i] };
            y += heights[i] + spacing;
        }
        return slots;
    }

    /** Total scrollable height for `slots`, including the bottom margin. */
    public int content_height (PageSlot[] slots, int margin) {
        if (slots.length == 0) {
            return 2 * margin;
        }
        var last = slots[slots.length - 1];
        return last.y + last.height + margin;
    }

    /**
     * Pages intersecting [scroll_y - overscan, scroll_y + viewport + overscan]. `last < first`
     * when there are none.
     */
    public void visible_range (PageSlot[] slots, double scroll_y, double viewport, double overscan, out int first, out int last) {
        double top = scroll_y - overscan;
        double bottom = scroll_y + viewport + overscan;

        first = int.MAX;
        last = -1;
        for (int i = 0; i < slots.length; i++) {
            double page_top = slots[i].y;
            double page_bottom = page_top + slots[i].height;
            if (page_bottom > top && page_top < bottom) {
                if (i < first) {
                    first = i;
                }
                last = i;
            }
            if (page_top >= bottom) {
                break;
            }
        }
        if (last < 0) {
            first = 0;
        }
    }

    /** The page showing the most of the viewport (the first on a tie). 0 when there are no pages. */
    public int current_page (PageSlot[] slots, double scroll_y, double viewport) {
        double bottom = scroll_y + viewport;
        double best_overlap = -1;
        int best = 0;

        for (int i = 0; i < slots.length; i++) {
            double page_top = slots[i].y;
            double page_bottom = page_top + slots[i].height;
            double overlap = double.min (page_bottom, bottom) - double.max (page_top, scroll_y);
            if (overlap > best_overlap) {
                best_overlap = overlap;
                best = i;
            }
            if (page_top >= bottom) {
                break;
            }
        }
        return best;
    }
}
