/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Async facade over the Rust engine (vapi/quill-engine.vapi).
//
// The engine session is not thread-safe, and layout plus rasterising a page can take long enough
// to freeze the UI. So one dedicated worker thread creates, uses and frees the engine session;
// every other thread talks to it through a job queue and gets results back on the main loop.
public class Quill.Engine.Session : OculusCraft.EngineSession {
    /** A page's size in CSS pixels (96 per inch) at 100% zoom. */
    public struct PageSize {
        public int width;
        public int height;
    }

    public class OpenResult : Object {
        public bool ok { get; set; }
        public string? error { get; set; }
        public PageSize[] sizes { get; set; default = {}; }
        public EditState? state { get; set; }
    }

    /** The outcome of an editing command. */
    public class ExecResult : Object {
        public bool ok { get; set; }
        public string? error { get; set; }
        /** The command's JSON result (e.g. {"text": …} for a copy), or null. */
        public string? result { get; set; }
        /** State after the command, whether it worked or not. */
        public EditState? state { get; set; }
        /** Set when the number of pages changed: the new page sizes. */
        public PageSize[]? sizes { get; set; default = null; }
    }

    /** A rendered page and the document revision it shows. */
    public class Rendered : Object {
        public Gdk.Texture texture { get; set; }
        public uint64 revision { get; set; }
    }

    private int known_pages = 0;

    private delegate void JobFunc (QuillEngine.Session handle);

    /** The engine handle, wrapped so the worker can own and free it on its own thread. */
    private class Handle : Object {
        public QuillEngine.Session engine = new QuillEngine.Session ();
    }

    public Session () {
        base ("quill-engine", create_handle);
    }

    // Static, so it holds no reference to the session: a lambda here would capture `this` before it exists.
    private static Object create_handle () {
        return new Handle ();
    }

    private async void on_engine (owned JobFunc func) {
        yield run_on_worker ((handle) => func (((Handle) handle).engine));
    }

    /**
     * Opens a document, replacing the current one. On failure the previous document is kept and
     * `ok` is false with an `error` message.
     */
    public async OpenResult open (string path) {
        var result = new OpenResult ();
        yield on_engine ((handle) => {
            var status = handle.open (path);
            if (status == QuillEngine.Status.OK) {
                result.ok = true;
                result.sizes = read_sizes (handle);
                known_pages = result.sizes.length;
                var state = EditState.parse (handle.get_state () ?? "");
                result.state = state;
            } else {
                result.ok = false;
                result.error = handle.error ();
            }
        });
        return result;
    }

    /**
     * Replaces the document with a new untitled one. `template` is null for a blank page, or one of
     * "sample", "letter", "resume", "report".
     */
    public async OpenResult new_document (string? template = null) {
        var result = new OpenResult ();
        yield on_engine ((handle) => {
            var status = handle.new_document (template);
            if (status == QuillEngine.Status.OK) {
                result.ok = true;
                result.sizes = read_sizes (handle);
                known_pages = result.sizes.length;
                result.state = EditState.parse (handle.get_state () ?? "");
            } else {
                result.ok = false;
                result.error = handle.error ();
            }
        });
        return result;
    }

    /**
     * Renders a page. `scale` is device pixels per CSS pixel at 100% (zoom times display scale).
     * Returns null if cancelled before the worker reached it, or on error.
     */
    public async Rendered? render (int page, double scale, Cancellable? cancellable = null) {
        Rendered? texture = null;
        yield on_engine ((handle) => {
            if (cancellable == null || !cancellable.is_cancelled ()) {
                texture = rasterise (handle, page, scale);
            }
        });
        return texture;
    }

    /**
     * Renders a `w` x `h` pixel tile whose top-left is pixel (`x`, `y`) of the page at `scale` (as for
     * `render`). Returns null if cancelled before the worker reached it, or on error.
     */
    public async Rendered? render_tile (int page, double scale, int x, int y, int w, int h,
                                        Cancellable? cancellable = null) {
        Rendered? texture = null;
        yield on_engine ((handle) => {
            if (cancellable == null || !cancellable.is_cancelled ()) {
                var image = handle.render_tile (page, (float) (scale * 96.0 / 72.0), x, y, w, h);
                texture = image != null ? to_rendered (image) : null;
            }
        });
        return texture;
    }

    // Runs on the worker thread. GdkTexture is immutable and thread-safe, so it is built here and
    // the main thread only has to hand it to a widget.
    private static PageSize[] read_sizes (QuillEngine.Session handle) {
        var count = int.max (0, handle.page_count ());
        var sizes = new PageSize[count];
        for (int i = 0; i < count; i++) {
            float w, h;
            if (handle.page_size (i, out w, out h) == QuillEngine.Status.OK) {
                sizes[i] = PageSize () {
                    width = (int) Math.ceilf (w * 96.0f / 72.0f),
                    height = (int) Math.ceilf (h * 96.0f / 72.0f)
                };
            } else {
                sizes[i] = PageSize () { width = 816, height = 1056 };
            }
        }
        return sizes;
    }

    /**
     * Runs an editing command, e.g. execute ("text.insert", "{\"text\":\"hi\"}"). Commands run in
     * order. The result carries the new editing state, and new page sizes if the page count changed.
     */
    public async ExecResult execute (string command, string? params_json = null) {
        var result = new ExecResult ();
        yield on_engine ((handle) => {
            var status = handle.run (command, params_json);
            result.ok = status == QuillEngine.Status.OK;
            if (result.ok) {
                result.result = handle.result ();
            } else {
                result.error = handle.error () ?? "unknown error";
            }
            result.state = EditState.parse (handle.get_state () ?? "");
            // View and layout commands can resize pages without changing how many there are.
            var relayout = command.has_prefix ("view.") || command.has_prefix ("layout.");
            if (result.state != null && (result.state.pages != known_pages || relayout)) {
                result.sizes = read_sizes (handle);
                known_pages = result.sizes.length;
            }
        });
        return result;
    }

    private static Rendered? rasterise (QuillEngine.Session handle, int page, double scale) {
        var image = handle.render_page (page, (float) (scale * 96.0 / 72.0));
        return image != null ? to_rendered (image) : null;
    }

    private static Rendered to_rendered (QuillEngine.Image image) {
        unowned uint8[] pixels = (uint8[]) image.pixels ();
        pixels.length = (int) image.len ();
        // Copied: the image is freed when the caller's job ends.
        var texture = OculusCraft.Raster.texture (pixels, (int) image.width (), (int) image.height (), image.stride ());
        return new Rendered () { texture = texture, revision = image.revision () };
    }
}
