/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Printing: the engine writes the document as a PDF, and GTK prints its pages as vectors through
// poppler. In a sandbox the print dialog and the job go through the print portal.
namespace Quill.Printing {
    public async void print (DocumentView view, Gtk.Window parent, string job_name) throws Error {
        var temp = Path.build_filename (Environment.get_user_cache_dir (), "quill-print-%u.pdf".printf (Random.next_int ()));
        var exported = yield view.export_pdf (temp);
        if (!exported.ok) {
            throw new IOError.FAILED (exported.error ?? "could not prepare the document");
        }
        Poppler.Document? loaded = null;
        try {
            loaded = new Poppler.Document.from_file (File.new_for_path (temp).get_uri (), null);
        } finally {
            FileUtils.unlink (temp);
        }
        Poppler.Document pdf = loaded;

        var operation = new Gtk.PrintOperation () {
            job_name = job_name,
            n_pages = pdf.get_n_pages (),
            embed_page_setup = true,
            use_full_page = false
        };
        // Pages keep their own size; the printer's margins are not applied on top of them.
        operation.begin_print.connect (() => operation.n_pages = pdf.get_n_pages ());
        operation.request_page_setup.connect ((ctx, page_nr, setup) => {
            var page = pdf.get_page (page_nr);
            if (page != null) {
                double w, h;
                page.get_size (out w, out h);
                setup.set_orientation (w > h ? Gtk.PageOrientation.LANDSCAPE : Gtk.PageOrientation.PORTRAIT);
                var shorter = double.min (w, h);
                var longer = double.max (w, h);
                setup.set_paper_size (new Gtk.PaperSize.custom ("quill", "Page", shorter, longer, Gtk.Unit.POINTS));
            }
        });
        operation.draw_page.connect ((ctx, page_nr) => {
            var page = pdf.get_page (page_nr);
            if (page == null) {
                return;
            }
            double w, h;
            page.get_size (out w, out h);
            var cr = ctx.get_cairo_context ();
            var scale = double.min (ctx.get_width () / w, ctx.get_height () / h);
            cr.scale (scale, scale);
            page.render_for_printing (cr);
        });

        var finished = false;
        Error? failure = null;
        operation.done.connect ((result) => {
            if (result == Gtk.PrintOperationResult.ERROR) {
                try {
                    operation.get_error ();
                } catch (Error e) {
                    failure = e;
                }
            }
            finished = true;
            print.callback ();
        });
        operation.run (Gtk.PrintOperationAction.PRINT_DIALOG, parent);
        if (!finished) {
            yield;
        }
        if (failure != null) {
            throw failure;
        }
    }
}
