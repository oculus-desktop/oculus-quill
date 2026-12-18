/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

namespace Quill.Style {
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
            .quill-canvas:focus-visible {
                outline: 2px solid @accent_color;
                outline-offset: -2px;
            }
        """);
    }
}
