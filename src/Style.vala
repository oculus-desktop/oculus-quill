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

            /* The header bar's popover colour would otherwise make disabled entries look usable. */
            window.oculus-brand headerbar popover modelbutton:disabled {
                opacity: 0.45;
            }

            button.quill-swatch {
                min-width: 18px;
                min-height: 18px;
                padding: 0;
                border: 1px solid #8a8a8a;
                border-radius: 3px;
            }

            button.quill-swatch-D9D9D9 { background: #d9d9d9; }
            button.quill-swatch-BDD7EE { background: #bdd7ee; }
            button.quill-swatch-C6EFCE { background: #c6efce; }
            button.quill-swatch-FFF2CC { background: #fff2cc; }
            button.quill-swatch-F8CBAD { background: #f8cbad; }
            button.quill-swatch-E2D0F0 { background: #e2d0f0; }
            button.quill-swatch-none { background: #ffffff; }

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
