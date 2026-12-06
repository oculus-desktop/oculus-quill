/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Crash recovery. While a document has unsaved changes a window keeps a copy of it, and a small
// description of it, under the app's data folder. A clean save or close removes both; whatever is
// left over when Quill starts belongs to a session that did not finish, and is offered back.
namespace Quill.Recovery {
    public struct Entry {
        public string id;
        public string name;
    }

    public string folder () {
        var dir = Path.build_filename (Environment.get_user_data_dir (), "quill", "recovery");
        DirUtils.create_with_parents (dir, 0700);
        return dir;
    }

    public string new_id () {
        return "%lld-%08x".printf (get_real_time () / 1000000, Random.next_int ());
    }

    public string document_path (string id) {
        return Path.build_filename (folder (), id + ".docx");
    }

    private string info_path (string id) {
        return Path.build_filename (folder (), id + ".json");
    }

    public void write_info (string id, string name) {
        var b = new Json.Builder ();
        b.begin_object ().set_member_name ("name").add_string_value (name).end_object ();
        try {
            FileUtils.set_contents (info_path (id), Json.to_string (b.get_root (), false));
        } catch (Error e) {
            warning ("Recovery info: %s", e.message);
        }
    }

    public void discard (string id) {
        FileUtils.unlink (document_path (id));
        FileUtils.unlink (info_path (id));
    }

    /** Documents left behind by sessions that did not finish. */
    public Entry[] pending () {
        Entry[] found = {};
        try {
            var dir = Dir.open (folder ());
            string? file;
            while ((file = dir.read_name ()) != null) {
                if (!file.has_suffix (".json")) {
                    continue;
                }
                var id = file.substring (0, file.length - 5);
                if (!FileUtils.test (document_path (id), FileTest.EXISTS)) {
                    FileUtils.unlink (info_path (id));
                    continue;
                }
                var name = _("Untitled Document");
                try {
                    var parser = new Json.Parser ();
                    parser.load_from_file (info_path (id));
                    name = parser.get_root ().get_object ().get_string_member_with_default ("name", name);
                } catch (Error e) {
                    debug ("Recovery info unreadable: %s", e.message);
                }
                found += Entry () { id = id, name = name };
            }
        } catch (Error e) {
            debug ("Recovery folder: %s", e.message);
        }
        return found;
    }
}
