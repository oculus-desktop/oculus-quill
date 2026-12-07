/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Speaks text through Speech Dispatcher, the desktop's speech service, by talking its SSIP protocol
// over the session's socket directly (no extra library). In the Flatpak the socket is shared with
// `--filesystem=xdg-run/speech-dispatcher:ro`; nothing else about the host is needed.
public class Quill.Speech : Object {
    private SocketConnection? connection = null;
    private DataInputStream? reader = null;
    private OutputStream? writer = null;
    private SourceFunc? waiting = null;
    private bool finished_normally = false;
    private bool speaking = false;

    private static string socket_path () {
        return Path.build_filename (Environment.get_user_runtime_dir (), "speech-dispatcher", "speechd.sock");
    }

    /** True when Speech Dispatcher can be reached. */
    public async bool connect_service () {
        if (connection != null) {
            return true;
        }
        try {
            var client = new SocketClient ();
            connection = yield client.connect_async (new UnixSocketAddress (socket_path ()));
            reader = new DataInputStream (connection.input_stream);
            writer = connection.output_stream;
            send ("SET SELF CLIENT_NAME user:quill:main");
            send ("SET SELF NOTIFICATION ALL on");
            listen.begin ();
            return true;
        } catch (Error e) {
            debug ("Speech Dispatcher unavailable: %s", e.message);
            connection = null;
            return false;
        }
    }

    private void send (string line) {
        try {
            writer.write_all ((line + "\r\n").data, null);
        } catch (Error e) {
            debug ("Speech write: %s", e.message);
        }
    }

    /** Reads the server's lines; the end or cancellation of the message being spoken wakes `say`. */
    private async void listen () {
        try {
            while (connection != null) {
                var line = yield reader.read_line_async ();
                if (line == null) {
                    break;
                }
                // Final lines of events look like "702 END"; earlier ones have a dash after the code.
                if (line.has_prefix ("702 ")) {
                    wake (true);
                } else if (line.has_prefix ("703 ")) {
                    wake (false);
                }
            }
        } catch (Error e) {
            debug ("Speech read: %s", e.message);
        }
        connection = null;
        wake (false);
    }

    private void wake (bool completed) {
        if (waiting != null && speaking) {
            finished_normally = completed;
            speaking = false;
            var callback = (owned) waiting;
            waiting = null;
            Idle.add ((owned) callback);
        }
    }

    /** Reading speed as the engine states it (0.5 to 3, 1 = normal), mapped to SSIP's -100…100. */
    public void set_rate (double rate) {
        var ssip = rate >= 1.0 ? (rate - 1.0) * 50.0 : (rate - 1.0) * 200.0;
        send ("SET SELF RATE %d".printf ((int) Math.round (ssip.clamp (-100, 100))));
    }

    /** Speaks `text`; true when it was spoken to the end, false when stopped or on error. */
    public async bool say (string text) {
        if (connection == null) {
            return false;
        }
        speaking = true;
        waiting = say.callback;
        send ("SPEAK");
        foreach (var line in text.split ("\n")) {
            // A line holding only "." ends the text, so such lines are escaped.
            send (line.has_prefix (".") ? "." + line : line);
        }
        send (".");
        yield;
        return finished_normally;
    }

    public void stop () {
        if (connection != null) {
            send ("STOP SELF");
        }
        wake (false);
    }

    public void close () {
        stop ();
        if (connection != null) {
            try {
                connection.close ();
            } catch (Error e) {
                debug ("Speech close: %s", e.message);
            }
            connection = null;
        }
    }
}
