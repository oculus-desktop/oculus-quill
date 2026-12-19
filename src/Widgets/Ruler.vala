/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// The ruler above the document: the text area between the margins, a scale, the paragraph's
// indent markers and its tab stops. Dragging a marker changes the paragraph; clicking an empty
// spot sets a tab stop of the chosen kind, and dragging a tab stop off the ruler clears it.
public class Quill.Ruler : Gtk.DrawingArea {
    public struct Tab {
        public double pos;
        public string align;
    }

    private enum Hit { NONE, FIRST, LEFT, RIGHT, TAB }

    /** New indents in points: left, right and first line (relative to left), or a tab change. */
    public signal void indents_changed (double left, double right, double first);
    public signal void tab_set (double pos, string align, double? clear_old);
    public signal void tab_cleared (double pos);
    /** Escape: the keyboard goes back to the document. */
    public signal void done ();

    /** The kind of tab a click adds: "left", "center", "right" or "decimal". */
    public string tab_kind { get; set; default = "left"; }

    private double page_left = 0;      // x of the page's left edge, in widget pixels
    private double scale = 1.0;        // pixels per point
    private double page_w = 612;
    private double margin_l = 72;
    private double margin_r = 72;
    private double indent_l = 0;
    private double indent_r = 0;
    private double indent_f = 0;
    private double default_tab = 36;
    private Tab[] tabs = {};
    private bool metric;

    private Hit drag_hit = Hit.NONE;
    private int drag_tab = -1;
    private double drag_value = 0;
    private double drag_start_x = 0;
    private bool dragged = false;
    private bool off_ruler = false;

    // The marker the keyboard moves: 0 first line, 1 left indent, 2 right indent, 3 and up the tab stops.
    private int key_marker = 0;

    public Ruler () {
        Object (height_request: 26, hexpand: true);
        metric = !uses_inches ();
        set_draw_func (draw);
        add_css_class ("quill-ruler");
        update_property (Gtk.AccessibleProperty.LABEL, _("Ruler"), -1);
        focusable = true;
        tooltip_text = _("Up and Down choose a marker, Left and Right move it. Insert adds a tab stop, Delete removes it.");

        var keys = new Gtk.EventControllerKey ();
        keys.key_pressed.connect ((keyval) => press_key (keyval));
        add_controller (keys);
        notify["has-focus"].connect (() => {
            describe_marker ();
            queue_draw ();
        });

        var drag = new Gtk.GestureDrag ();
        drag.drag_begin.connect (on_begin);
        drag.drag_update.connect (on_update);
        drag.drag_end.connect (on_end);
        add_controller (drag);
    }

    private static bool uses_inches () {
        foreach (var name in new string[] { "LC_ALL", "LC_MEASUREMENT", "LANG" }) {
            var value = Environment.get_variable (name);
            if (value != null && value != "") {
                var territory = value.split (".")[0];
                var i = territory.index_of_char ('_');
                var t = i >= 0 ? territory.substring (i + 1) : "";
                return t == "US" || t == "LR" || t == "MM" || t == "" || value == "C";
            }
        }
        return true;
    }

    /** Takes the page geometry (points), the scale (pixels per point) and the paragraph's state. */
    public void update_state (double page_left_px, double px_per_pt, double page_width, double margin_left,
                              double margin_right, double left, double right, double first, double default_tab,
                              Tab[] tab_list) {
        if (drag_hit != Hit.NONE) {
            return;
        }
        page_left = page_left_px;
        scale = px_per_pt;
        page_w = page_width;
        margin_l = margin_left;
        margin_r = margin_right;
        indent_l = left;
        indent_r = right;
        indent_f = first;
        this.default_tab = default_tab;
        tabs = tab_list;
        key_marker = key_marker.clamp (0, 2 + tabs.length);
        describe_marker ();
        queue_draw ();
    }

    // --- Keyboard --------------------------------------------------------------------------

    private double step () {
        return metric ? 72.0 / 25.4 * 2.0 : 72.0 / 16.0; // 2 mm or a sixteenth of an inch
    }

    private double marker_value () {
        switch (key_marker) {
            case 0: return indent_l + indent_f;
            case 1: return indent_l;
            case 2: return indent_r;
            default: return tabs[key_marker - 3].pos;
        }
    }

    private void describe_marker () {
        string[] names = { _("First line indent"), _("Left indent"), _("Right indent") };
        var name = key_marker < 3 ? names[key_marker] : _("Tab stop");
        var unit = metric ? _("%.1f cm") : _("%.2f in");
        var value = marker_value () / (metric ? 72.0 / 2.54 : 72.0);
        update_property (Gtk.AccessibleProperty.DESCRIPTION, "%s: %s".printf (name, unit.printf (value)), -1);
    }

    /** Handles a key on the focused ruler. */
    public bool press_key (uint keyval) {
        double direction = 0;
        switch (keyval) {
            case Gdk.Key.Up:
                key_marker = (key_marker + 2 + tabs.length) % (3 + tabs.length);
                break;
            case Gdk.Key.Down:
                key_marker = (key_marker + 1) % (3 + tabs.length);
                break;
            case Gdk.Key.Left:
                direction = -1;
                break;
            case Gdk.Key.Right:
                direction = 1;
                break;
            case Gdk.Key.Insert:
            case Gdk.Key.plus:
            case Gdk.Key.KP_Add:
                add_tab ();
                break;
            case Gdk.Key.Delete:
                if (key_marker >= 3) {
                    var pos = tabs[key_marker - 3].pos;
                    Tab[] left = {};
                    for (int i = 0; i < tabs.length; i++) {
                        if (i != key_marker - 3) {
                            left += tabs[i];
                        }
                    }
                    tabs = left;
                    key_marker = key_marker.clamp (0, 2 + tabs.length);
                    tab_cleared (pos);
                }
                break;
            case Gdk.Key.Escape:
                done ();
                break;
            default:
                return false;
        }
        if (direction != 0) {
            move_marker (direction);
        }
        describe_marker ();
        queue_draw ();
        return true;
    }

    // The right indent counts from the right margin inwards, so moving it right makes it smaller.
    private void move_marker (double direction) {
        var by = direction * step ();
        switch (key_marker) {
            case 0:
                indent_f = (indent_l + indent_f + by).clamp (-margin_l, text_width ()) - indent_l;
                indents_changed (indent_l, indent_r, indent_f);
                break;
            case 1:
                indent_l = (indent_l + by).clamp (-margin_l, text_width ());
                indents_changed (indent_l, indent_r, indent_f);
                break;
            case 2:
                indent_r = (indent_r - by).clamp (-margin_r, text_width ());
                indents_changed (indent_l, indent_r, indent_f);
                break;
            default:
                var i = key_marker - 3;
                var old = tabs[i].pos;
                var moved = (old + by).clamp (0, text_width ());
                if (moved != old) {
                    tabs[i].pos = moved;
                    tab_set (moved, tabs[i].align, old);
                }
                break;
        }
    }

    private void add_tab () {
        double pos = double.max (0, indent_l);
        foreach (var tab in tabs) {
            pos = double.max (pos, tab.pos);
        }
        pos += default_tab > 0 ? default_tab : 36;
        if (pos > text_width ()) {
            return;
        }
        tabs += Tab () { pos = pos, align = tab_kind };
        key_marker = 2 + tabs.length;
        tab_set (pos, tab_kind, null);
    }

    private double origin () {
        return page_left + margin_l * scale;
    }

    private double text_width () {
        return page_w - margin_l - margin_r;
    }

    private double x_of (double pt) {
        return origin () + pt * scale;
    }

    private double pt_of (double x) {
        return (x - origin ()) / scale;
    }

    private double snap (double pt) {
        var step = metric ? 72.0 / 25.4 * 2.0 : 72.0 / 16.0; // 2 mm or a sixteenth of an inch
        return Math.round (pt / step) * step;
    }

    // --- Drawing ---------------------------------------------------------------------------

    private void draw (Gtk.DrawingArea area, Cairo.Context cr, int width, int height) {
        var fg = area.get_color ();
        double top = 3;
        double bottom = height - 3;

        // The page, with the margins shaded and the text area open.
        cr.set_source_rgba (fg.red, fg.green, fg.blue, 0.10);
        cr.rectangle (page_left, top, page_w * scale, bottom - top);
        cr.fill ();
        cr.set_source_rgba (fg.red, fg.green, fg.blue, 0.10);
        cr.rectangle (origin (), top, text_width () * scale, bottom - top);
        cr.fill ();

        // The scale, from the left margin in both directions.
        cr.set_source_rgba (fg.red, fg.green, fg.blue, 0.65);
        cr.set_line_width (1);
        var unit = metric ? 72.0 / 2.54 : 72.0;
        var minor = metric ? unit / 10.0 : unit / 8.0;
        var layout = area.create_pango_layout (null);
        var fd = Pango.FontDescription.from_string ("Sans 7");
        layout.set_font_description (fd);
        int first = (int) Math.floor (-margin_l / minor);
        int last = (int) Math.ceil ((text_width () + margin_r) / minor);
        for (int i = first; i <= last; i++) {
            double pt = i * minor;
            double x = Math.round (x_of (pt)) + 0.5;
            if (x < 0 || x > width) {
                continue;
            }
            int steps = metric ? 10 : 8;
            if (i % steps == 0) {
                int n = (int) Math.fabs (i / steps);
                if (n > 0) {
                    layout.set_text ("%d".printf (n), -1);
                    int lw, lh;
                    layout.get_pixel_size (out lw, out lh);
                    cr.move_to (x - lw / 2.0, (height - lh) / 2.0);
                    Pango.cairo_show_layout (cr, layout);
                }
            } else {
                bool half = i % (steps / 2) == 0;
                double len = half ? 5 : 2.5;
                cr.move_to (x, height / 2.0 - len / 2.0);
                cr.line_to (x, height / 2.0 + len / 2.0);
                cr.stroke ();
            }
        }

        // Tab stops.
        cr.set_source_rgba (fg.red, fg.green, fg.blue, 0.9);
        for (int i = 0; i < tabs.length; i++) {
            double pos = (drag_hit == Hit.TAB && i == drag_tab) ? drag_value : tabs[i].pos;
            if (drag_hit == Hit.TAB && i == drag_tab && off_ruler) {
                continue;
            }
            draw_tab (cr, x_of (pos), bottom, tabs[i].align);
        }

        // Indent markers: first line points down from the top, left and right point up from the bottom.
        double f = indent_f, l = indent_l, r = indent_r;
        if (drag_hit == Hit.FIRST) {
            f = drag_value - indent_l;
        } else if (drag_hit == Hit.LEFT) {
            l = drag_value;
        } else if (drag_hit == Hit.RIGHT) {
            r = drag_value;
        }
        var accent = Gdk.RGBA ();
        if (!get_style_context ().lookup_color ("accent_color", out accent)) {
            accent = Adw.StyleManager.get_default ().get_accent_color ().to_rgba ();
        }
        cr.set_source_rgba (accent.red, accent.green, accent.blue, 1);
        triangle (cr, x_of (l + f), top, true);
        triangle (cr, x_of (l), bottom, false);
        triangle (cr, x_of (text_width () - r), bottom, false);

        // The marker the keyboard would move is ringed while the ruler has the focus.
        if (has_focus) {
            double[] at = { x_of (l + f), x_of (l), x_of (text_width () - r) };
            double x = key_marker < 3 ? at[key_marker] : x_of (tabs[key_marker - 3].pos);
            cr.set_line_width (2);
            cr.arc (x, key_marker == 0 ? top + 4 : bottom - 4, 8, 0, 2 * Math.PI);
            cr.stroke ();
        }
    }

    private static void triangle (Cairo.Context cr, double x, double y, bool down) {
        double s = 4.5;
        if (down) {
            cr.move_to (x - s, y);
            cr.line_to (x + s, y);
            cr.line_to (x, y + s * 1.6);
        } else {
            cr.move_to (x - s, y);
            cr.line_to (x + s, y);
            cr.line_to (x, y - s * 1.6);
        }
        cr.close_path ();
        cr.fill ();
    }

    private static void draw_tab (Cairo.Context cr, double x, double bottom, string align) {
        cr.set_line_width (1.6);
        x = Math.round (x);
        cr.move_to (x, bottom - 7);
        cr.line_to (x, bottom);
        switch (align) {
            case "center": break;
            case "right":
                cr.line_to (x - 5, bottom);
                break;
            case "decimal":
                cr.move_to (x, bottom);
                cr.line_to (x + 5, bottom);
                cr.move_to (x + 3, bottom - 4);
                cr.line_to (x + 3.2, bottom - 4);
                break;
            default:
                cr.line_to (x + 5, bottom);
                break;
        }
        if (align == "center") {
            cr.move_to (x - 5, bottom);
            cr.line_to (x + 5, bottom);
        }
        cr.stroke ();
    }

    // --- Mouse -----------------------------------------------------------------------------

    private Hit hit_test (double x, double y, out int tab_index) {
        tab_index = -1;
        double mid = get_height () / 2.0;
        if (y < mid && Math.fabs (x - x_of (indent_l + indent_f)) <= 6) {
            return Hit.FIRST;
        }
        if (y >= mid) {
            if (Math.fabs (x - x_of (indent_l)) <= 6) {
                return Hit.LEFT;
            }
            if (Math.fabs (x - x_of (text_width () - indent_r)) <= 6) {
                return Hit.RIGHT;
            }
            for (int i = 0; i < tabs.length; i++) {
                if (Math.fabs (x - x_of (tabs[i].pos)) <= 5) {
                    tab_index = i;
                    return Hit.TAB;
                }
            }
        }
        return Hit.NONE;
    }

    private void on_begin (double x, double y) {
        int tab;
        drag_hit = hit_test (x, y, out tab);
        drag_tab = tab;
        drag_start_x = x;
        dragged = false;
        off_ruler = false;
        switch (drag_hit) {
            case Hit.FIRST: drag_value = indent_l + indent_f; break;
            case Hit.LEFT: drag_value = indent_l; break;
            case Hit.RIGHT: drag_value = indent_r; break;
            case Hit.TAB: drag_value = tabs[tab].pos; break;
            default: drag_value = snap (pt_of (x)); break;
        }
    }

    private void on_update (double dx, double dy) {
        if (drag_hit == Hit.NONE) {
            return;
        }
        if (Math.fabs (dx) > 2 || Math.fabs (dy) > 2) {
            dragged = true;
        }
        double pt = snap (pt_of (drag_start_x + dx));
        switch (drag_hit) {
            case Hit.FIRST:
            case Hit.LEFT:
                drag_value = pt.clamp (-margin_l, text_width ());
                break;
            case Hit.RIGHT:
                // The right indent counts from the right margin inwards.
                drag_value = snap (text_width () - pt_of (drag_start_x + dx)).clamp (-margin_r, text_width ());
                break;
            case Hit.TAB:
                drag_value = pt.clamp (0, text_width ());
                off_ruler = Math.fabs (dy) > 14;
                break;
            default:
                break;
        }
        queue_draw ();
    }

    private void on_end (double dx, double dy) {
        var hit = drag_hit;
        var value = drag_value;
        var index = drag_tab;
        var was_off = off_ruler;
        var moved = dragged;
        drag_hit = Hit.NONE;
        drag_tab = -1;
        off_ruler = false;
        switch (hit) {
            case Hit.FIRST:
                indents_changed (indent_l, indent_r, value - indent_l);
                break;
            case Hit.LEFT:
                indents_changed (value, indent_r, indent_f);
                break;
            case Hit.RIGHT:
                indents_changed (indent_l, value, indent_f);
                break;
            case Hit.TAB:
                if (was_off) {
                    tab_cleared (tabs[index].pos);
                } else if (moved && Math.fabs (value - tabs[index].pos) > 0.5) {
                    tab_set (value, tabs[index].align, tabs[index].pos);
                }
                break;
            default:
                // A click on an empty spot of the text area sets a tab there.
                if (!moved && value >= 0 && value <= text_width ()) {
                    tab_set (value, tab_kind, null);
                }
                break;
        }
        queue_draw ();
    }
}

/** The ruler with the button that picks which kind of tab a click sets. */
public class Quill.RulerBar : Gtk.Box {
    public Ruler ruler { get; private set; }

    public RulerBar () {
        Object (orientation: Gtk.Orientation.HORIZONTAL, spacing: 6);
        ruler = new Ruler ();
        string[] kinds = { "left", "center", "right", "decimal" };
        string[] glyphs = { "⌞", "⊥", "⌟", "⊡" };
        string[] names = { _("Left Tab"), _("Centre Tab"), _("Right Tab"), _("Decimal Tab") };
        int index = 0;
        var kind = new Gtk.Button.with_label (glyphs[0]) {
            tooltip_text = _("Tab Stop Type: %s. Click to change.").printf (names[0]),
            margin_start = 6,
            valign = Gtk.Align.CENTER
        };
        kind.add_css_class ("flat");
        kind.update_property (Gtk.AccessibleProperty.LABEL, _("Tab Stop Type"), -1);
        kind.clicked.connect (() => {
            index = (index + 1) % kinds.length;
            kind.label = glyphs[index];
            kind.tooltip_text = _("Tab Stop Type: %s. Click to change.").printf (names[index]);
            ruler.tab_kind = kinds[index];
        });
        append (kind);
        append (ruler);
    }
}
