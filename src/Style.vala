/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

namespace Quill.Style {
    /** Loads the app's few CSS rules. Call once the display exists. */
    public void load () {
        var provider = new Gtk.CssProvider ();
        provider.load_from_string ("""
            quill-page {
                box-shadow: 0 0 0 1px alpha(black, 0.10),
                            0 1px 3px alpha(black, 0.16),
                            0 6px 18px alpha(black, 0.16);
            }

            /* The text colour is a small round swatch, like the other colour buttons. */
            colorbutton.quill-swatch button {
                min-width: 0;
                padding: 4px 6px;
            }

            colorbutton.quill-swatch colorswatch {
                min-width: 18px;
                min-height: 18px;
                border-radius: 50%;
            }

            .quill-canvas {
                background-color: alpha(currentColor, 0.06);
            }

            /* Keyboard focus on the document is visible, as it is on any other control. */
            .quill-canvas:focus-visible {
                outline: 2px solid @accent_color;
                outline-offset: -2px;
            }
        """);

        Gtk.StyleContext.add_provider_for_display (
            Gdk.Display.get_default (),
            provider,
            Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
        );
    }
}
