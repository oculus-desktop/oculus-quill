/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Read Aloud: the engine walks the document sentence by sentence and this speaks each one.
public class Quill.ReadAloud : Object {
    public DocumentView view { get; construct; }

    /** Emitted with a short message when reading cannot start. */
    public signal void problem (string message);
    /** Emitted when reading starts, pauses or ends. */
    public signal void state_changed ();

    public enum Mode {
        STOPPED,
        PLAYING,
        PAUSED
    }

    public Mode mode { get; private set; default = Mode.STOPPED; }

    private Speech speech = new Speech ();
    private double rate = 1.0;
    // Where the sentence being read begins, so the caret can go back there when reading ends.
    private Json.Node? resume_pos = null;
    private uint run_id = 0;

    public ReadAloud (DocumentView view) {
        Object (view: view);
    }

    public override void dispose () {
        speech.close ();
        base.dispose ();
    }

    /** Starts from the caret (or the selection); pauses while playing; carries on while paused. */
    public async void toggle () {
        switch (mode) {
            case Mode.PLAYING:
                mode = Mode.PAUSED;
                run_id++;
                speech.stop ();
                yield view.run ("readAloud.playPause", null, false);
                state_changed ();
                break;
            case Mode.PAUSED:
                yield view.run ("readAloud.playPause", null, false);
                yield play ();
                break;
            default:
                yield start ();
                break;
        }
    }

    public async void stop () {
        run_id++;
        speech.stop ();
        mode = Mode.STOPPED;
        yield view.run ("readAloud.stop", null, false);
        yield clear_highlight ();
        state_changed ();
    }

    /** Selects the sentence being read, so it is shown as it is spoken. */
    private async void highlight (Json.Object? current) {
        if (current == null || !current.has_member ("start") || !current.has_member ("end")) {
            return;
        }
        var b = new Json.Builder ();
        b.begin_object ();
        b.set_member_name ("anchor").add_value (current.get_member ("start").copy ());
        b.set_member_name ("focus").add_value (current.get_member ("end").copy ());
        b.end_object ();
        resume_pos = current.get_member ("start").copy ();
        yield view.run ("select.range", Json.to_string (b.get_root (), false), true);
    }

    /** Collapses the highlighted sentence to a caret where it began. */
    private async void clear_highlight () {
        if (resume_pos == null) {
            return;
        }
        var b = new Json.Builder ();
        b.begin_object ();
        b.set_member_name ("pos").add_value (resume_pos);
        b.end_object ();
        resume_pos = null;
        yield view.run ("caret.set", Json.to_string (b.get_root (), false), false);
    }

    public async void skip (bool forward) {
        if (mode == Mode.STOPPED) {
            return;
        }
        var was_playing = mode == Mode.PLAYING;
        run_id++;
        speech.stop ();
        yield view.run (forward ? "readAloud.next" : "readAloud.previous", null, false);
        if (!was_playing) {
            var status = yield view.run ("readAloud.status", null, false);
            var info = parse (status.result);
            if (info != null && info.has_member ("current")
                && info.get_member ("current").get_node_type () == Json.NodeType.OBJECT) {
                yield highlight (info.get_object_member ("current"));
            }
        }
        if (was_playing) {
            yield play ();
        }
    }

    public async void set_speed (double value) {
        rate = value;
        speech.set_rate (value);
        yield view.run ("readAloud.speed", "{\"value\":%s}".printf (value.to_string ().replace (",", ".")), false);
    }

    private async void start () {
        if (!(yield speech.connect_service ())) {
            problem (_("Speech isn’t available. Check that Speech Dispatcher is running."));
            return;
        }
        speech.set_rate (rate);
        var result = yield view.run ("review.readAloud", null, false);
        if (!result.ok) {
            problem (result.error ?? _("There is nothing to read."));
            return;
        }
        yield play ();
    }

    private async void play () {
        mode = Mode.PLAYING;
        var mine = ++run_id;
        state_changed ();
        while (mode == Mode.PLAYING && mine == run_id) {
            var status = yield view.run ("readAloud.status", null, false);
            var info = parse (status.result);
            if (info == null || !info.has_member ("current") || info.get_member ("current").get_node_type () != Json.NodeType.OBJECT) {
                break;
            }
            yield highlight (info.get_object_member ("current"));
            var text = info.get_object_member ("current").get_string_member_with_default ("text", "");
            var index = info.get_int_member_with_default ("index", 0);
            var count = info.get_int_member_with_default ("count", 0);
            if (text != "") {
                var finished = yield speech.say (text);
                if (!finished || mine != run_id) {
                    return;
                }
            }
            if (index + 1 >= count) {
                break;
            }
            yield view.run ("readAloud.next", null, false);
        }
        if (mine == run_id) {
            mode = Mode.STOPPED;
            yield view.run ("readAloud.stop", null, false);
            yield clear_highlight ();
            state_changed ();
        }
    }

    private static Json.Object? parse (string? json) {
        if (json == null) {
            return null;
        }
        try {
            var parser = new Json.Parser ();
            parser.load_from_data (json);
            return parser.get_root ().get_object ();
        } catch (Error e) {
            return null;
        }
    }
}
