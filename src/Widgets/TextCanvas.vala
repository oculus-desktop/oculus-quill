/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// The scrolling document canvas as assistive technology sees it: a multi-line text box whose text
// is the paragraph at the caret, with the caret and selection inside it. Screen readers such as Orca
// read from this when the caret moves or text changes. Offsets are in characters.
public class Quill.TextCanvas : Gtk.Widget, Gtk.AccessibleText {
    /** The scrolling area; the canvas around it takes the keyboard focus. */
    public Gtk.ScrolledWindow scroller { get; construct; }

    private string text = "";
    private uint caret = 0;
    private uint anchor = 0;

    public TextCanvas (Gtk.ScrolledWindow scroller) {
        Object (scroller: scroller, accessible_role: Gtk.AccessibleRole.TEXT_BOX, focusable: true);
    }

    construct {
        layout_manager = new Gtk.BinLayout ();
        scroller.set_parent (this);
        scroller.focusable = false;
        add_css_class ("quill-canvas");
        update_property (Gtk.AccessibleProperty.MULTI_LINE, true,
            Gtk.AccessibleProperty.LABEL, _("Document"), -1);
    }

    public override void dispose () {
        if (scroller.get_parent () == this) {
            scroller.unparent ();
        }
        base.dispose ();
    }

    /** Takes the paragraph at the caret and announces what changed. */
    public void sync (string new_text, uint new_caret, uint new_anchor) {
        var old_length = (uint) text.char_count ();
        var changed = new_text != text;
        if (changed) {
            if (old_length > 0) {
                update_contents (Gtk.AccessibleTextContentChange.REMOVE, 0, old_length);
            }
            text = new_text;
            var length = (uint) text.char_count ();
            if (length > 0) {
                update_contents (Gtk.AccessibleTextContentChange.INSERT, 0, length);
            }
        }
        var caret_moved = new_caret != caret;
        var selection_moved = new_anchor != anchor;
        caret = new_caret;
        anchor = new_anchor;
        if (caret_moved || changed) {
            update_caret_position ();
        }
        if (selection_moved || changed) {
            update_selection_bound ();
        }
    }

    private string slice (uint start, uint end) {
        var length = (uint) text.char_count ();
        start = uint.min (start, length);
        end = uint.min (end, length);
        if (end <= start) {
            return "";
        }
        var from = text.index_of_nth_char (start);
        var to = text.index_of_nth_char (end);
        return text.substring (from, to - from);
    }

    private static Bytes to_bytes (string s) {
        return new Bytes (s.data);
    }

    public Bytes get_contents (uint start, uint end) {
        return to_bytes (slice (start, end));
    }

    public Bytes get_contents_at (uint offset, Gtk.AccessibleTextGranularity granularity, out uint start, out uint end) {
        var length = (uint) text.char_count ();
        offset = uint.min (offset, length);
        switch (granularity) {
            case Gtk.AccessibleTextGranularity.CHARACTER:
                start = offset;
                end = uint.min (offset + 1, length);
                break;
            case Gtk.AccessibleTextGranularity.WORD:
                start = offset;
                while (start > 0 && !text.get_char (text.index_of_nth_char (start - 1)).isspace ()) {
                    start--;
                }
                end = offset;
                while (end < length && !text.get_char (text.index_of_nth_char (end)).isspace ()) {
                    end++;
                }
                // A word includes the space after it, as screen readers expect.
                while (end < length && text.get_char (text.index_of_nth_char (end)).isspace ()) {
                    end++;
                }
                break;
            default:
                // Sentence, line and paragraph: the paragraph is the unit the engine gives us.
                start = 0;
                end = length;
                break;
        }
        return to_bytes (slice (start, end));
    }

    public uint get_caret_position () {
        return caret;
    }

    public bool get_selection (out Gtk.AccessibleTextRange[] ranges) {
        if (caret == anchor) {
            ranges = {};
            return false;
        }
        ranges = { Gtk.AccessibleTextRange () {
            start = uint.min (caret, anchor),
            length = caret > anchor ? caret - anchor : anchor - caret
        } };
        return true;
    }

    public bool get_accessible_text_attributes (uint offset, out Gtk.AccessibleTextRange[] ranges,
                                                out string[] attribute_names, out string[] attribute_values) {
        ranges = {};
        attribute_names = {};
        attribute_values = {};
        return false;
    }

    public void get_default_attributes (out string[] attribute_names, out string[] attribute_values) {
        attribute_names = {};
        attribute_values = {};
    }

    public bool get_extents (uint start, uint end, Graphene.Rect extents) {
        return false;
    }

    public bool get_offset (Graphene.Point point, out uint offset) {
        offset = 0;
        return false;
    }

    // Moving the caret from assistive technology is not supported yet.
    public bool set_caret_position (uint offset) {
        return false;
    }

    public bool set_selection (size_t i, Gtk.AccessibleTextRange range) {
        return false;
    }
}
