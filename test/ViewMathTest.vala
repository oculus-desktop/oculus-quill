/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

using Quill;

void assert_close (double actual, double expected, double tolerance = 1e-6) {
    if (Math.fabs (actual - expected) > tolerance) {
        Test.fail_printf ("expected %f, got %f", expected, actual);
    }
}

void test_clamp_zoom () {
    assert_close (ViewMath.clamp_zoom (0.01), ViewMath.MIN_ZOOM);
    assert_close (ViewMath.clamp_zoom (99), ViewMath.MAX_ZOOM);
    assert_close (ViewMath.clamp_zoom (1.5), 1.5);
    assert_close (ViewMath.clamp_zoom (double.NAN), 1.0);
}

void test_step_zoom () {
    assert_close (ViewMath.step_zoom (1.0, 1), 1.1);
    assert_close (ViewMath.step_zoom (1.0, -1), 0.9);
    // Between presets, stepping lands on the next preset rather than skipping one.
    assert_close (ViewMath.step_zoom (1.18, 1), 1.25);
    assert_close (ViewMath.step_zoom (1.18, -1), 1.1);
    // Ends are sticky.
    assert_close (ViewMath.step_zoom (ViewMath.MAX_ZOOM, 1), ViewMath.MAX_ZOOM);
    assert_close (ViewMath.step_zoom (ViewMath.MIN_ZOOM, -1), ViewMath.MIN_ZOOM);
    // A value within rounding error of a preset steps past it.
    assert_close (ViewMath.step_zoom (1.0000001, 1), 1.1);
}

void test_step_zoom_walks_every_preset () {
    double z = ViewMath.MIN_ZOOM;
    int steps = 0;
    while (z < ViewMath.MAX_ZOOM && steps < 100) {
        double next = ViewMath.step_zoom (z, 1);
        assert (next > z);
        z = next;
        steps++;
    }
    assert_close (z, ViewMath.MAX_ZOOM);
    assert (steps < 30);
}

void test_render_scale_is_unchanged_when_within_budget () {
    // Letter at 96 dpi, 100%, 2x display: 1632 x 2112 px.
    assert_close (ViewMath.render_scale (816, 1056, 1.0, 2.0), 2.0);
    assert_close (ViewMath.render_scale (816, 1056, 1.5, 1.0), 1.5);
}

void test_render_scale_respects_pixel_budget () {
    double scale = ViewMath.render_scale (816, 1056, 4.0, 2.0);
    assert (scale < 8.0);
    double pixels = 816.0 * scale * 1056.0 * scale;
    assert (pixels <= ViewMath.MAX_RENDER_PIXELS * 1.001);
    // Still as large as the budget allows (not needlessly tiny).
    assert (pixels >= ViewMath.MAX_RENDER_PIXELS * 0.95);
}

void test_render_scale_respects_side_limit () {
    // A very tall page: the side limit bites before the pixel budget does.
    double scale = ViewMath.render_scale (100, 20000, 1.0, 1.0);
    assert (20000.0 * scale <= ViewMath.MAX_RENDER_SIDE * 1.001);
}

void test_render_scale_bad_input () {
    assert_close (ViewMath.render_scale (0, 100, 1.0, 1.0), 1.0);
    assert_close (ViewMath.render_scale (100, 100, 0.0, 1.0), 1.0);
    assert_close (ViewMath.render_scale (100, 100, double.NAN, 1.0), 1.0);
}

void test_same_scale () {
    assert (ViewMath.same_scale (2.0, 2.0));
    assert (ViewMath.same_scale (2.0, 2.03));
    assert (!ViewMath.same_scale (2.0, 2.5));
}

void test_layout_pages () {
    var slots = ViewMath.layout_pages ({ 100, 200, 50 }, 10, 20);
    assert (slots.length == 3);
    assert (slots[0].y == 20 && slots[0].height == 100);
    assert (slots[1].y == 130 && slots[1].height == 200);
    assert (slots[2].y == 340 && slots[2].height == 50);
    // bottom margin included
    assert (ViewMath.content_height (slots, 20) == 340 + 50 + 20);
    assert (ViewMath.content_height (ViewMath.layout_pages ({}, 10, 20), 20) == 40);
}

void test_visible_range () {
    // Five 1000px pages, 10px apart, 20px margin: y = 20, 1030, 2040, 3050, 4060.
    var slots = ViewMath.layout_pages ({ 1000, 1000, 1000, 1000, 1000 }, 10, 20);
    int first, last;

    ViewMath.visible_range (slots, 0, 700, 0, out first, out last);
    assert (first == 0 && last == 0);

    // Scrolled so the viewport straddles pages 1 and 2.
    ViewMath.visible_range (slots, 1700, 700, 0, out first, out last);
    assert (first == 1 && last == 2);

    // Overscan pulls in neighbours.
    ViewMath.visible_range (slots, 0, 700, 700, out first, out last);
    assert (first == 0 && last == 1);

    // Bottom of the document.
    ViewMath.visible_range (slots, 4400, 700, 0, out first, out last);
    assert (first == 4 && last == 4);

    // Past the end: nothing visible.
    ViewMath.visible_range (slots, 99999, 700, 0, out first, out last);
    assert (last < first);

    // Empty document.
    ViewMath.visible_range (ViewMath.layout_pages ({}, 10, 20), 0, 700, 0, out first, out last);
    assert (last < first);
}

void test_visible_range_edges_are_exclusive () {
    var slots = ViewMath.layout_pages ({ 100, 100 }, 0, 0); // y = 0, 100
    int first, last;
    // Viewport ends exactly where page 1 begins: page 1 is not visible.
    ViewMath.visible_range (slots, 0, 100, 0, out first, out last);
    assert (first == 0 && last == 0);
}

void test_current_page () {
    var slots = ViewMath.layout_pages ({ 1000, 1000, 1000 }, 10, 20);
    assert (ViewMath.current_page (slots, 0, 700) == 0);
    // Mostly page 1.
    assert (ViewMath.current_page (slots, 1000, 700) == 1);
    // Straddling with more of page 2.
    assert (ViewMath.current_page (slots, 1700, 700) == 2);
    assert (ViewMath.current_page (ViewMath.layout_pages ({}, 10, 20), 0, 700) == 0);
}

void test_tile_mode_starts_when_the_raster_is_big () {
    // Letter at 100%: 1 MP, whole. At 4x on a 1x display: 13.8 MP, tiles.
    assert (!ViewMath.use_tiles (816, 1056, 1.0, 1.0));
    assert (!ViewMath.use_tiles (816, 1056, 2.0, 1.0));
    assert (ViewMath.use_tiles (816, 1056, 4.0, 1.0));
    assert (ViewMath.use_tiles (816, 1056, 2.0, 2.0));
    assert (!ViewMath.use_tiles (0, 0, 1.0, 1.0));
}

void test_base_raster_is_small () {
    var scale = ViewMath.base_scale (816, 1056, 4.0, 2.0);
    assert (816 * scale * 1056 * scale <= ViewMath.BASE_PIXELS * 1.01);
    // A page that is small anyway keeps its scale.
    assert_close (ViewMath.base_scale (100, 100, 1.0, 1.0), 1.0);
    assert_close (ViewMath.tile_scale (4.0, 2.0), 8.0);
    assert_close (ViewMath.tile_scale (4.0, 4.0), ViewMath.MAX_TILE_SCALE);
}

void test_tile_range () {
    // A 2000 x 3000 raster is 4 x 6 tiles of 512.
    var all = ViewMath.tile_range (0, 0, 2000, 3000, 2000, 3000);
    assert (all.first_column == 0 && all.last_column == 3 && all.first_row == 0 && all.last_row == 5);
    assert (all.count () == 24);

    // Inside one tile.
    var one = ViewMath.tile_range (10, 10, 100, 100, 2000, 3000);
    assert (one.count () == 1);

    // Exactly one tile's edge: x1 = 512 is the end of tile 0, not the start of tile 1.
    var edge = ViewMath.tile_range (0, 0, 512, 512, 2000, 3000);
    assert (edge.count () == 1);
    var crossing = ViewMath.tile_range (500, 0, 520, 10, 2000, 3000);
    assert (crossing.first_column == 0 && crossing.last_column == 1);

    // A margin of one tile, kept inside the page.
    var padded = ViewMath.tile_range (600, 1100, 700, 1200, 2000, 3000, 1);
    assert (padded.first_column == 0 && padded.last_column == 2 && padded.first_row == 1 && padded.last_row == 3);
    var corner = ViewMath.tile_range (0, 0, 10, 10, 2000, 3000, 2);
    assert (corner.first_column == 0 && corner.first_row == 0 && corner.last_column == 2 && corner.last_row == 2);

    // Nothing to see, or off the page.
    assert (ViewMath.tile_range (-50, -50, 0, 0, 2000, 3000).is_empty ());
    assert (ViewMath.tile_range (2000, 0, 2100, 100, 2000, 3000).is_empty ());
    assert (ViewMath.tile_range (5, 5, 5, 50, 2000, 3000).is_empty ());
}

void test_tile_extent_and_key () {
    assert (ViewMath.tile_extent (0, 2000) == 512);
    assert (ViewMath.tile_extent (3, 2000) == 2000 - 3 * 512);
    assert (ViewMath.tile_extent (4, 2000) == 0);
    assert (ViewMath.raster_side (816, 4.0) == 3264);
    assert (ViewMath.tile_key (2, 1.5, 3, 4) == "2:1500:3:4");
    assert (ViewMath.tile_key (2, 1.5, 3, 4) != ViewMath.tile_key (2, 2.0, 3, 4));
}

void main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/viewmath/clamp-zoom", test_clamp_zoom);
    Test.add_func ("/viewmath/step-zoom", test_step_zoom);
    Test.add_func ("/viewmath/step-zoom-walk", test_step_zoom_walks_every_preset);
    Test.add_func ("/viewmath/render-scale/within-budget", test_render_scale_is_unchanged_when_within_budget);
    Test.add_func ("/viewmath/render-scale/pixel-budget", test_render_scale_respects_pixel_budget);
    Test.add_func ("/viewmath/render-scale/side-limit", test_render_scale_respects_side_limit);
    Test.add_func ("/viewmath/render-scale/bad-input", test_render_scale_bad_input);
    Test.add_func ("/viewmath/same-scale", test_same_scale);
    Test.add_func ("/viewmath/tiles/mode", test_tile_mode_starts_when_the_raster_is_big);
    Test.add_func ("/viewmath/tiles/base", test_base_raster_is_small);
    Test.add_func ("/viewmath/tiles/range", test_tile_range);
    Test.add_func ("/viewmath/tiles/extent-key", test_tile_extent_and_key);
    Test.add_func ("/viewmath/layout", test_layout_pages);
    Test.add_func ("/viewmath/visible-range", test_visible_range);
    Test.add_func ("/viewmath/visible-range/edges", test_visible_range_edges_are_exclusive);
    Test.add_func ("/viewmath/current-page", test_current_page);
    Test.run ();
}
