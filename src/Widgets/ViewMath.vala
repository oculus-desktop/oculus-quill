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
