/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Dialogs the elementary way: Granite.MessageDialog for questions and Granite.Dialog for forms,
// so they follow the system stylesheet instead of looking like libadwaita sheets.
namespace Quill {
    public enum Appearance { DEFAULT, SUGGESTED, DESTRUCTIVE }

    private Gtk.Window? window_of (Gtk.Widget? widget) {
        return widget != null ? widget.get_root () as Gtk.Window : null;
    }

    /** A message dialog with named responses and an optional widget under the text. */
    public class AlertDialog : Object {
        public signal void response (string id);

        public string? default_response { get; set; }
        public string? close_response { get; set; }
        public Gtk.Widget? extra_child { get; set; }
        public string icon_name { get; set; default = "dialog-question"; }

        private string heading;
        private string body;
        private string[] ids = {};
        private string[] labels = {};
        private Appearance[] looks = {};

        public AlertDialog (string heading, string? body) {
            this.heading = heading;
            this.body = body ?? "";
        }

        public void add_response (string id, string label) {
            ids += id;
            labels += label;
            looks += Appearance.DEFAULT;
        }

        public void set_response_appearance (string id, Appearance look) {
            for (int i = 0; i < ids.length; i++) {
                if (ids[i] == id) {
                    looks[i] = look;
                }
            }
        }

        /** Presents the dialog and returns the id of the response. */
        public async string choose (Gtk.Widget? parent, Cancellable? cancellable = null) {
            string answer = close_response ?? "";
            ulong handler = response.connect ((id) => {
                answer = id;
                choose.callback ();
            });
            present (parent);
            yield;
            disconnect (handler);
            return answer;
        }

        public void present (Gtk.Widget? parent) {
            var dialog = new Granite.MessageDialog.with_image_from_icon_name (heading, body, icon_name,
                                                                             Gtk.ButtonsType.NONE) {
                transient_for = window_of (parent),
                modal = true
            };
            if (body == "") {
                dialog.secondary_label.visible = false;
            }
            if (extra_child != null) {
                dialog.custom_bin.append (extra_child);
            }
            for (int i = 0; i < ids.length; i++) {
                var button = dialog.add_button (labels[i], i);
                if (looks[i] == Appearance.SUGGESTED) {
                    button.add_css_class ("suggested-action");
                } else if (looks[i] == Appearance.DESTRUCTIVE) {
                    button.add_css_class ("destructive-action");
                }
                if (ids[i] == default_response) {
                    dialog.set_default_response (i);
                }
            }
            // The dialog keeps this object alive until it is answered.
            dialog.response.connect ((code) => {
                string? id = null;
                if (code >= 0 && code < ids.length) {
                    id = ids[code];
                } else {
                    id = close_response;
                }
                dialog.destroy ();
                if (id != null) {
                    response (id);
                }
            });
            dialog.present ();
        }
    }

    /** A titled form or list in a dialog of its own; with an apply label it also gets Cancel. */
    public class Panel : Granite.Dialog {
        public signal void applied ();

        public Panel (string title, Gtk.Widget body, int width = 0, string? apply_label = null) {
            Object (title: title, modal: true, resizable: false);
            if (width > 0) {
                default_width = width;
            }
            var heading = new Gtk.Label (title) { halign = Gtk.Align.START, margin_bottom = 12 };
            heading.add_css_class ("title-3");
            var content = get_content_area ();
            content.append (heading);
            content.append (body);
            if (apply_label != null) {
                add_button (_("Cancel"), Gtk.ResponseType.CANCEL);
                var apply = add_button (apply_label, Gtk.ResponseType.ACCEPT);
                apply.add_css_class ("suggested-action");
                set_default_response (Gtk.ResponseType.ACCEPT);
            } else {
                add_button (_("Close"), Gtk.ResponseType.CLOSE);
            }
            response.connect ((code) => {
                destroy ();
                if (code == Gtk.ResponseType.ACCEPT) {
                    applied ();
                }
            });
        }

        public void show_over (Gtk.Widget? parent) {
            transient_for = window_of (parent);
            present ();
        }
    }

    /** Right-aligned labels beside their controls, grouped under header labels. */
    public class Form : Gtk.Grid {
        private int next_row = 0;

        public Form () {
            Object (column_spacing: 12, row_spacing: 6, hexpand: true);
        }

        public void section (string title) {
            var header = new Granite.HeaderLabel (title) { margin_top = next_row > 0 ? 12 : 0 };
            attach (header, 0, next_row++, 2);
        }

        /** A shortcut row: the label, and the accelerator of an action or a literal one. */
        public void shortcut (string label, string? action, string? accel) {
            string text = "";
            if (action != null) {
                var app = GLib.Application.get_default () as Gtk.Application;
                var accels = app != null ? app.get_accels_for_action (action) : null;
                if (accels != null && accels.length > 0) {
                    text = accel_label (accels[0]);
                }
            } else if (accel != null) {
                text = accel_label (accel);
            }
            var l = new Gtk.Label (label) { halign = Gtk.Align.START, xalign = 0, hexpand = true };
            var k = new Gtk.Label (text) { halign = Gtk.Align.END };
            k.add_css_class ("dim-label");
            attach (l, 0, next_row);
            attach (k, 1, next_row++);
        }

        private static string accel_label (string accel) {
            uint key;
            Gdk.ModifierType mods;
            if (Gtk.accelerator_parse (accel, out key, out mods)) {
                return Gtk.accelerator_get_label (key, mods);
            }
            return accel;
        }

        public void row (string label, Gtk.Widget control) {
            var l = new Gtk.Label (label) { halign = Gtk.Align.END, xalign = 1 };
            l.mnemonic_widget = control;
            // Text fields fill the column; switches, drop-downs and spin buttons keep their size.
            var fills = control is Gtk.Editable || control is Gtk.ScrolledWindow;
            control.halign = fills ? Gtk.Align.FILL : Gtk.Align.START;
            control.hexpand = fills;
            attach (l, 0, next_row);
            attach (control, 1, next_row++);
            control.update_property (Gtk.AccessibleProperty.LABEL, label, -1);
        }
    }
}
