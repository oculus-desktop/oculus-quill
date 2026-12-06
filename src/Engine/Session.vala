/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Async facade over the Rust engine (vapi/quill-engine.vapi).
//
// The engine session is not thread-safe, and layout plus rasterising a page can take long enough
// to freeze the UI. So one dedicated worker thread creates, uses and frees the engine session;
// every other thread talks to it through a job queue and gets results back on the main loop.
public class Quill.Engine.Session : Object {
    /** A page's size in CSS pixels (96 per inch) at 100% zoom. */
    public struct PageSize {
        public int width;
        public int height;
    }

    public class OpenResult : Object {
        public bool ok { get; set; }
        public string? error { get; set; }
        public PageSize[] sizes { get; set; default = {}; }
    }

    private delegate void JobFunc (QuillEngine.Session handle);

    private class Job {
        public JobFunc? func;
        public bool quit;

        public Job (owned JobFunc? func, bool quit = false) {
            this.func = (owned) func;
            this.quit = quit;
        }
    }

    private AsyncQueue<Job> queue = new AsyncQueue<Job> ();
    private Thread<void*>? worker;

    construct {
        worker = new Thread<void*> ("quill-engine", run_worker);
    }

    private void* run_worker () {
        // Created, used and freed on this thread only.
        var handle = new QuillEngine.Session ();
        while (true) {
            var job = queue.pop ();
            if (job.quit) {
                break;
            }
            job.func (handle);
        }
        return null;
    }

    public override void dispose () {
        if (worker != null) {
            queue.push (new Job (null, true));
            worker.join ();
            worker = null;
        }
        base.dispose ();
    }

    private void submit (owned JobFunc func) {
        queue.push (new Job ((owned) func));
    }

    /**
     * Opens a document, replacing the current one. On failure the previous document is kept and
     * `ok` is false with an `error` message.
     */
    public async OpenResult open (string path) {
        var result = new OpenResult ();
        SourceFunc resume = open.callback;

        submit ((handle) => {
            var status = handle.open (path);
            if (status == QuillEngine.Status.OK) {
                result.ok = true;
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
                result.sizes = sizes;
            } else {
                result.ok = false;
                result.error = handle.error ();
            }
            Idle.add ((owned) resume);
        });

        yield;
        return result;
    }

    /**
     * Renders a page. `scale` is device pixels per CSS pixel at 100% (zoom times display scale).
     * Returns null if cancelled before the worker reached it, or on error.
     */
    public async Gdk.Texture? render (int page, double scale, Cancellable? cancellable = null) {
        Gdk.Texture? texture = null;
        SourceFunc resume = render.callback;

        submit ((handle) => {
            if (cancellable == null || !cancellable.is_cancelled ()) {
                texture = rasterise (handle, page, scale);
            }
            Idle.add ((owned) resume);
        });

        yield;
        return texture;
    }

    // Runs on the worker thread. GdkTexture is immutable and thread-safe, so it is built here and
    // the main thread only has to hand it to a widget.
    private static Gdk.Texture? rasterise (QuillEngine.Session handle, int page, double scale) {
        var image = handle.render_page (page, (float) (scale * 96.0 / 72.0));
        if (image == null) {
            return null;
        }

        unowned uint8[] pixels = (uint8[]) image.pixels ();
        pixels.length = (int) image.len ();
        // Copy: the image is freed when this function returns.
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
