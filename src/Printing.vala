/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Printing: the engine writes the document as a PDF; liboculuscraft prints its pages through poppler.
namespace Quill.Printing {
    public async void print (DocumentView view, Gtk.Window parent, string job_name) throws Error {
        var temp = OculusCraft.Printing.temp_path ("quill");
        var exported = yield view.export_pdf (temp);
        if (!exported.ok) {
            throw new IOError.FAILED (exported.error ?? "could not prepare the document");
        }
        yield OculusCraft.Printing.print ("quill", temp, parent, job_name, "document");
    }
}
