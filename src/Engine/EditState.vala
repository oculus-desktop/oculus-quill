/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Immutable snapshot of the document's editing state, parsed from the engine's JSON. All
// positions are in points (1/72 inch) on their page, y down from the page's top edge.
public class Quill.Engine.EditState : Object {
    public struct Rect {
        public int page;
        public double x;
        public double y;
        public double w;
        public double h;
    }

    public uint64 revision { get; private set; }
    public bool dirty { get; private set; }
    /** The file the document is saved to, or null for a document that has none yet. */
    public string? path { get; private set; }
    public int pages { get; private set; }
    public bool can_undo { get; private set; }
    public bool can_redo { get; private set; }
    public string? undo_label { get; private set; }
    public string? redo_label { get; private set; }

    public bool has_caret { get; private set; }
    public Rect caret { get; private set; }

    public bool has_selection { get; private set; }
    public Rect[] selection { get; private set; default = {}; }

    public bool bold { get; private set; }
    public bool italic { get; private set; }
    public bool underline { get; private set; }
    public bool strike { get; private set; }
    /** Font size in points at the caret, or 0 if unknown. */
    public double size { get; private set; }
    public string? font { get; private set; }
    public bool subscript { get; private set; }
    public bool superscript { get; private set; }
    /** Text colour as "RRGGBB", "auto", or null where the selection mixes colours. */
    public string? color { get; private set; }
    /** Highlight colour as "RRGGBB", or null for none (or a mix). */
    public string? highlight { get; private set; }
    /** Id and display name of the character style at the caret, if any. */
    public string? char_style { get; private set; }
    public string? char_style_name { get; private set; }

    /** "left", "center", "right", "justify" or "distribute" for the paragraph at the caret. */
    public string paragraph_align { get; private set; default = "left"; }
    public double indent_left { get; private set; }
    public double indent_first { get; private set; }
    public double indent_right { get; private set; }
    public Ruler.Tab[] tabs { get; private set; default = {}; }
    public double page_width { get; private set; default = 612; }
    public double margin_left { get; private set; default = 72; }
    public double margin_right { get; private set; default = 72; }
    public double default_tab { get; private set; default = 36; }
    public double space_before { get; private set; }
    public double space_after { get; private set; }
    /** Line spacing as a multiple of single, or 0 when it is fixed or unknown. */
    public double line_spacing_multiple { get; private set; }
    /** The paragraph is a bulleted or numbered list item. */
    public bool in_list { get; private set; }
    /** "bullet" or "number" for a list item, else null. */
    public string? list_kind { get; private set; }
    public int list_level { get; private set; }
    /** Paragraph style id at the caret ("Heading1", "Normal", …), or null. */
    public string? paragraph_style { get; private set; }
    /** "header", "footer", "footnote", "endnote", "comment" or "textbox"; null in the body. */
    public string? story { get; private set; }
    public bool tracking { get; private set; }
    /** The caret is inside a table cell. */
    public bool in_table { get; private set; }
    /** The paragraph at the caret, with the caret and selection anchor in it, in characters. */
    public string accessible_text { get; private set; default = ""; }
    public uint accessible_caret { get; private set; }
    public uint accessible_anchor { get; private set; }
    /** True when exactly one object (picture, shape, text box, chart…) is selected. */
    public bool object_selected { get; private set; }
    /** The selected object's bounds on its page; meaningful when `object_selected`. */
    public Rect object_rect { get; private set; }
    public bool object_is_picture { get; private set; }

    /** Parses the engine's state JSON; null if it is malformed. */
    public static EditState? parse (string json) {
        var parser = new Json.Parser ();
        try {
            parser.load_from_data (json);
        } catch (Error e) {
            warning ("Bad engine state: %s", e.message);
            return null;
        }
        var root = parser.get_root ();
        if (root == null || root.get_node_type () != Json.NodeType.OBJECT) {
            return null;
        }
        var o = root.get_object ();

        var s = new EditState ();
        s.revision = (uint64) o.get_int_member_with_default ("rev", 0);
        s.dirty = o.get_boolean_member_with_default ("dirty", false);
        s.path = string_member (o, "path");
        s.pages = (int) o.get_int_member_with_default ("pages", 0);
        s.can_undo = o.get_boolean_member_with_default ("can_undo", false);
        s.can_redo = o.get_boolean_member_with_default ("can_redo", false);
        s.undo_label = string_member (o, "undo_label");
        s.redo_label = string_member (o, "redo_label");

        if (o.has_member ("caret") && o.get_member ("caret").get_node_type () == Json.NodeType.OBJECT) {
            var c = o.get_object_member ("caret");
            s.has_caret = true;
            s.caret = Rect () {
                page = (int) c.get_int_member_with_default ("page", 0),
                x = c.get_double_member_with_default ("x", 0),
                y = c.get_double_member_with_default ("y", 0),
                w = c.get_double_member_with_default ("w", 1),
                h = c.get_double_member_with_default ("h", 14)
            };
        }

        s.has_selection = o.get_boolean_member_with_default ("has_selection", false);
        if (o.has_member ("selection") && o.get_member ("selection").get_node_type () == Json.NodeType.ARRAY) {
            var array = o.get_array_member ("selection");
            Rect[] rects = {};
            for (uint i = 0; i < array.get_length (); i++) {
                var r = array.get_object_element (i);
                rects += Rect () {
                    page = (int) r.get_int_member_with_default ("page", 0),
                    x = r.get_double_member_with_default ("x", 0),
                    y = r.get_double_member_with_default ("y", 0),
                    w = r.get_double_member_with_default ("w", 0),
                    h = r.get_double_member_with_default ("h", 0)
                };
            }
            s.selection = rects;
        }

        if (o.has_member ("format") && o.get_member ("format").get_node_type () == Json.NodeType.OBJECT) {
            var f = o.get_object_member ("format");
            s.bold = f.get_boolean_member_with_default ("bold", false);
            s.italic = f.get_boolean_member_with_default ("italic", false);
            s.underline = f.get_boolean_member_with_default ("underline", false);
            s.strike = f.get_boolean_member_with_default ("strike", false);
            s.size = f.get_double_member_with_default ("size", 0);
            s.font = string_member (f, "font");
            s.subscript = f.get_boolean_member_with_default ("subscript", false);
            s.superscript = f.get_boolean_member_with_default ("superscript", false);
            s.color = string_member (f, "color");
            s.highlight = string_member (f, "highlight");
            s.char_style = string_member (f, "style");
            s.char_style_name = string_member (f, "style_name");
        }

        s.in_table = o.get_boolean_member_with_default ("in_table", false);
        s.story = string_member (o, "story");
        s.tracking = o.get_boolean_member_with_default ("tracking", false);
        if (o.has_member ("accessible") && o.get_member ("accessible").get_node_type () == Json.NodeType.OBJECT) {
            var a = o.get_object_member ("accessible");
            s.accessible_text = string_member (a, "text") ?? "";
            s.accessible_caret = (uint) a.get_int_member_with_default ("caret", 0);
            s.accessible_anchor = (uint) a.get_int_member_with_default ("anchor", 0);
        }
        if (o.has_member ("object") && o.get_member ("object").get_node_type () == Json.NodeType.OBJECT) {
            var r = o.get_object_member ("object");
            s.object_selected = true;
            s.object_is_picture = r.get_boolean_member_with_default ("picture", false);
            s.object_rect = Rect () {
                page = (int) r.get_int_member_with_default ("page", 0),
                x = r.get_double_member_with_default ("x", 0),
                y = r.get_double_member_with_default ("y", 0),
                w = r.get_double_member_with_default ("w", 0),
                h = r.get_double_member_with_default ("h", 0)
            };
        }
        if (o.has_member ("section") && o.get_member ("section").get_node_type () == Json.NodeType.OBJECT) {
            var sec = o.get_object_member ("section");
            s.page_width = number_member (sec, "page_w");
            s.margin_left = number_member (sec, "margin_left");
            s.margin_right = number_member (sec, "margin_right");
            s.default_tab = number_member (sec, "default_tab");
        }
        if (o.has_member ("paragraph") && o.get_member ("paragraph").get_node_type () == Json.NodeType.OBJECT) {
            var p = o.get_object_member ("paragraph");
            s.paragraph_align = string_member (p, "align") ?? "left";
            s.indent_left = number_member (p, "indent_left");
            s.indent_first = number_member (p, "indent_first");
            s.indent_right = number_member (p, "indent_right");
            if (p.has_member ("tabs") && p.get_member ("tabs").get_node_type () == Json.NodeType.ARRAY) {
                Ruler.Tab[] list = {};
                foreach (var node in p.get_array_member ("tabs").get_elements ()) {
                    var t = node.get_object ();
                    var align = string_member (t, "align") ?? "left";
                    if (align != "clear" && align != "bar") {
                        list += Ruler.Tab () { pos = number_member (t, "pos"), align = align };
                    }
                }
                s.tabs = list;
            }
            s.space_before = number_member (p, "space_before");
            s.space_after = number_member (p, "space_after");
            s.in_list = p.get_boolean_member_with_default ("list", false);
            s.list_level = (int) number_member (p, "list_level");
            s.list_kind = string_member (p, "list_kind");
            s.paragraph_style = string_member (p, "style");
            if (p.has_member ("line_spacing") && p.get_member ("line_spacing").get_node_type () == Json.NodeType.OBJECT) {
                var l = p.get_object_member ("line_spacing");
                if (string_member (l, "rule") == "multiple") {
                    s.line_spacing_multiple = number_member (l, "value");
                }
            }
        }
        return s;
    }

    private static double number_member (Json.Object o, string name) {
        if (o.has_member (name) && o.get_member (name).get_node_type () == Json.NodeType.VALUE) {
            return o.get_double_member (name);
        }
        return 0;
    }

    private static string? string_member (Json.Object o, string name) {
        if (o.has_member (name) && o.get_member (name).get_node_type () == Json.NodeType.VALUE) {
            return o.get_string_member (name);
        }
        return null;
    }
}
