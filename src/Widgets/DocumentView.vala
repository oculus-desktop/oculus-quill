/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Read-only paged view (milestone 2). Pages are rendered one per idle callback so a long
// document never freezes the window. Milestone 3 replaces this with a virtualised view that
// renders only visible pages on a worker thread.
public class Quill.DocumentView : Gtk.Box {
    private Engine.Session session;
    private uint render_source = 0;
    private int next_page = 0;
    private int total_pages = 0;

    public DocumentView (Engine.Session session) {
        Object (orientation: Gtk.Orientation.VERTICAL, spacing: 12);
        this.session = session;
    }

    construct {
        halign = Gtk.Align.CENTER;
        margin_top = 18;
        margin_bottom = 18;
        margin_start = 18;
        margin_end = 18;
    }

    public override void dispose () {
        cancel_rendering ();
        base.dispose ();
    }

    public void reload () {
        cancel_rendering ();

        Gtk.Widget? child;
        while ((child = get_first_child ()) != null) {
            remove (child);
        }

        total_pages = session.page_count ();
        for (int i = 0; i < total_pages; i++) {
            int w, h;
            if (!session.page_size (i, out w, out h)) {
                w = 816;
                h = 1056;
            }

            var picture = new Gtk.Picture () {
                can_shrink = false,
                content_fit = Gtk.ContentFit.FILL,
                width_request = w,
                height_request = h,
                halign = Gtk.Align.CENTER
            };
            picture.add_css_class (Granite.CssClass.CARD);
            append (picture);
        }

        next_page = 0;
        render_source = Idle.add (render_next);
    }

    private bool render_next () {
        if (next_page >= total_pages) {
            render_source = 0;
            return Source.REMOVE;
        }

        var picture = get_nth_child (next_page) as Gtk.Picture;
        if (picture != null) {
            picture.paintable = session.render_page (next_page, scale_factor);
        }

        next_page++;
        return Source.CONTINUE;
    }

    private Gtk.Widget? get_nth_child (int n) {
        var child = get_first_child ();
        while (child != null && n > 0) {
            child = child.get_next_sibling ();
            n--;
        }
        return child;
    }

    private void cancel_rendering () {
        if (render_source != 0) {
            Source.remove (render_source);
            render_source = 0;
        }
    }
}
