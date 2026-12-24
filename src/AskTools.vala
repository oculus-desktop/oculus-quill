/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// What Quill gives Marble's shared document pack: the open document. Every change goes through the engine's own undo stack.
// Nothing here reacts to model output: Marble's ToolRunner calls these only after its policy allows a call, and a suggestion's
// apply step only after the person pressed Accept.
public class Quill.AskDocument : Object, Marble.DocumentProvider, Marble.ContextProvider {
    private DocumentView view;
    /** The selection as it was when the question was asked: a suggestion made for it is not put over other words. */
    public string asked_selection { get; set; default = ""; }

    public AskDocument (DocumentView view) {
        this.view = view;
    }

    public async string outline () throws Error {
        var result = yield view.session.execute ("link.targets", "{\"name\":\"\"}");
        if (!result.ok || result.result == null) {
            throw new Marble.ToolError.FAILED ("The outline is not available.");
        }
        var parser = new Json.Parser ();
        parser.load_from_data (result.result);
        var root = parser.get_root ().get_object ();
        var text = new StringBuilder ();
        if (root.has_member ("headings")) {
            foreach (var node in root.get_array_member ("headings").get_elements ()) {
                var h = node.get_object ();
                var level = (int) h.get_int_member_with_default ("level", 1);
                text.append ("%s %s\n".printf (string.nfill (level, '#'), h.get_string_member_with_default ("text", "")));
            }
        }
        return text.len > 0 ? text.str : "The document has no headings.";
    }

    public async string find (string query) throws Error {
        var b = new Json.Builder ();
        b.begin_object ().set_member_name ("text").add_string_value (query).end_object ();
        var result = yield view.run ("edit.find", Json.to_string (b.get_root (), false), false);
        if (!result.ok || result.result == null) return "No matches.";
        var parser = new Json.Parser ();
        parser.load_from_data (result.result);
        var count = (int) parser.get_root ().get_object ().get_int_member_with_default ("count", 0);
        return count == 0 ? "No matches." : "%d matches.".printf (count);
    }

    public async bool replace_selection (string text) throws Error {
        // The suggestion was made for the text that was selected when the question was asked
        if ((yield view.selected_text ()) != asked_selection) return false;
        return yield view.replace_selection (text);
    }

    public async void insert (string text, string where) throws Error {
        if (where != "cursor") throw new Marble.ToolError.FAILED ("Quill inserts at the cursor only.");
        var result = yield view.run ("text.insert", Json.to_string (text_params (text), false));
        if (!result.ok) throw new Marble.ToolError.FAILED (result.error ?? "The text was not inserted.");
    }

    private static Json.Node text_params (string text) {
        var b = new Json.Builder ();
        b.begin_object ().set_member_name ("text").add_string_value (text).end_object ();
        return b.get_root ();
    }

    public async void edit_range (int start, int end, string text) throws Error {
        throw new Marble.ToolError.FAILED ("Quill does not edit by offsets.");
    }

    public async void apply_style (string style) throws Error {
        var styles = yield view.session.execute ("styles.list", null);
        if (!styles.ok || styles.result == null) throw new Marble.ToolError.FAILED ("The styles are not available.");
        var parser = new Json.Parser ();
        parser.load_from_data (styles.result);
        var wanted = style.down ();
        foreach (var node in parser.get_root ().get_array ().get_elements ()) {
            var o = node.get_object ();
            var id = o.get_string_member_with_default ("id", "");
            if (id.down () == wanted || o.get_string_member_with_default ("name", "").down () == wanted) {
                var b = new Json.Builder ();
                b.begin_object ().set_member_name ("style").add_string_value (id).end_object ();
                var done = yield view.run ("styles.apply", Json.to_string (b.get_root (), false));
                if (!done.ok) throw new Marble.ToolError.FAILED (done.error ?? "The style was not applied.");
                return;
            }
        }
        throw new Marble.ToolError.FAILED ("There is no style called %s.".printf (style));
    }

    public async string run_command (string command, string arguments) throws Error {
        throw new Marble.ToolError.FAILED ("Quill has no engine commands for tools.");
    }

    public async void undo () throws Error {
        view.undo ();
    }

    public async string read_context () throws Error {
        return yield view.selected_text ();
    }

    public async string read_selection () throws Error {
        return yield view.selected_text ();
    }
}
