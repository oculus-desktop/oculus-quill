/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// GObject-friendly wrapper over the Rust engine's C ABI (vapi/quill-engine.vapi).
// Not thread-safe: use from the main thread only.
public class Quill.Engine.Session : Object {
    private QuillEngine.Session handle = new QuillEngine.Session ();

    /** Opens a document, replacing the current one. On failure the old document is kept. */
    public bool open (string path, out string? error) {
        var status = handle.open (path);
        error = status == QuillEngine.Status.OK ? null : handle.error ();
        return status == QuillEngine.Status.OK;
    }

    public int page_count () {
        return int.max (0, handle.page_count ());
    }

    /** Page size in CSS pixels (96 per inch). */
    public bool page_size (int page, out int width, out int height) {
        float w, h;
        width = 0;
        height = 0;
        if (handle.page_size (page, out w, out h) != QuillEngine.Status.OK) {
            return false;
        }
        width = (int) Math.ceilf (w * 96.0f / 72.0f);
        height = (int) Math.ceilf (h * 96.0f / 72.0f);
        return true;
    }

    /** Renders a page; `scale` is device pixels per CSS pixel (the widget's scale factor times zoom). */
    public Gdk.Texture? render_page (int page, double scale) {
        var image = handle.render_page (page, (float) (scale * 96.0 / 72.0));
        if (image == null) {
            return null;
        }

        unowned uint8[] pixels = (uint8[]) image.pixels ();
        pixels.length = (int) image.len ();
        // Copy: the image is freed when this method returns.
        var bytes = new Bytes (pixels);

        return new Gdk.MemoryTexture (
            (int) image.width (),
            (int) image.height (),
            Gdk.MemoryFormat.R8G8B8A8_PREMULTIPLIED,
            bytes,
            image.stride ()
        );
    }
}
