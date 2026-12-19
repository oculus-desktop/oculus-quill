/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

namespace Quill.Style {
    /**
     * The header bar colour. The dark shade is the AppStream branding colour; the light shade is the branding
     * colour darkened only where the store colour has too little contrast with white text (WCAG AA).
     */
    public OculusCraft.Brand brand () {
        return new OculusCraft.Brand ("#426fc2", "#2b579a");
    }

    /** Loads the app's CSS (the shared rules come from liboculuscraft). Call once the display exists. */
    public void load () {
        OculusCraft.Style.load ("quill", """
            quill-page {
                box-shadow: 0 0 0 1px alpha(black, 0.10),
                            0 1px 3px alpha(black, 0.16),
                            0 6px 18px alpha(black, 0.16);
            }

            .quill-canvas {
                background-color: alpha(currentColor, 0.06);
            }

            /* Keyboard focus on the document is visible, as it is on any other control. */
            /* Links in About: the theme's accent alone is hard to read on the dialog. */
            window.aboutdialog link,
            window.aboutdialog button.link > label {
                color: mix(@accent_color, @theme_fg_color, 0.55);
            }

            /* The squares of the table size grid. */
            button.quill-cell {
                min-width: 16px;
                min-height: 16px;
                padding: 0;
                border: 1px solid #8a8a8a;
                border-radius: 2px;
                background: #ffffff;
            }

            button.quill-cell.picked {
                border-color: #1d5fb4;
                background: #a8ccf0;
            }

            .quill-canvas:focus-visible {
                outline: 2px solid @accent_color;
                outline-offset: -2px;
            }
        """, brand ());
    }
}
