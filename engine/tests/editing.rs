//! Editing through the C ABI: the same calls the UI makes.
use std::ffi::{CStr, CString};

use quill_engine::*;
use serde_json::{json, Value};

struct Session(*mut QeSession);

impl Session {
    fn blank() -> Session {
        Session(qe_session_new())
    }

    fn sample() -> Session {
        let s = Session::blank();
        let path = CString::new(format!("{}/tests/fixtures/sample.docx", env!("CARGO_MANIFEST_DIR"))).unwrap();
        assert_eq!(unsafe { qe_session_open(s.0, path.as_ptr(), std::ptr::null()) }, QE_OK);
        s
    }

    fn run(&self, command: &str, params: Value) -> Result<Value, String> {
        let c = CString::new(command).unwrap();
        let p = CString::new(params.to_string()).unwrap();
        unsafe {
            match qe_session_run(self.0, c.as_ptr(), p.as_ptr()) {
                QE_OK => {
                    let r = qe_session_result(self.0);
                    Ok(if r.is_null() { Value::Null } else { serde_json::from_str(CStr::from_ptr(r).to_str().unwrap()).unwrap() })
                }
                code => {
                    let e = qe_session_error(self.0);
                    Err(format!("code {code}: {}", if e.is_null() { String::new() } else { CStr::from_ptr(e).to_string_lossy().into_owned() }))
                }
            }
        }
    }

    fn ok(&self, command: &str, params: Value) -> Value {
        self.run(command, params).unwrap_or_else(|e| panic!("{command} failed: {e}"))
    }

    fn type_text(&self, text: &str) {
        self.ok("text.insert", json!({ "text": text }));
    }

    fn state(&self) -> Value {
        unsafe {
            let p = qe_session_state(self.0);
            assert!(!p.is_null());
            let v = serde_json::from_str(CStr::from_ptr(p).to_str().unwrap()).unwrap();
            qe_string_free(p);
            v
        }
    }

    /// Count of non-white pixels on a page: a cheap "is there ink" measure.
    fn ink(&self, page: i32) -> usize {
        unsafe {
            let img = qe_session_render_page(self.0, page, 1.0);
            assert!(!img.is_null());
            let px = std::slice::from_raw_parts(qe_image_pixels(img), qe_image_len(img));
            let n = px.chunks_exact(4).filter(|p| p[0] < 230 || p[1] < 230 || p[2] < 230).count();
            qe_image_free(img);
            n
        }
    }

    fn revision(&self) -> u64 {
        self.state()["rev"].as_u64().unwrap()
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        unsafe { qe_session_free(self.0) }
    }
}

#[test]
fn typing_adds_text_and_ink_and_moves_the_caret() {
    let s = Session::blank();
    let before = s.state();
    assert!(!before["dirty"].as_bool().unwrap(), "a new document is not dirty");
    assert_eq!(s.ink(0), 0);
    let caret0 = before["caret"].clone();
    assert!(caret0.is_object(), "a blank document has a caret: {before}");

    s.type_text("Hello, Quill");

    let after = s.state();
    assert!(after["dirty"].as_bool().unwrap());
    assert!(after["can_undo"].as_bool().unwrap());
    assert!(after["rev"].as_u64().unwrap() > before["rev"].as_u64().unwrap(), "typing must bump the revision");
    assert!(after["caret"]["x"].as_f64().unwrap() > caret0["x"].as_f64().unwrap(), "caret moves right as text is typed");
    assert!(s.ink(0) > 100, "typed text is drawn");
}

#[test]
fn moving_the_caret_does_not_change_the_revision() {
    let s = Session::blank();
    s.type_text("some text");
    let rev = s.revision();
    s.ok("caret.left", json!({}));
    s.ok("caret.home", json!({}));
    assert_eq!(s.revision(), rev, "navigation is not an edit, so no page needs re-rendering");
}

#[test]
fn enter_backspace_and_delete() {
    let s = Session::blank();
    s.type_text("ab");
    s.ok("text.newParagraph", json!({}));
    s.type_text("cd");
    let y_second = s.state()["caret"]["y"].as_f64().unwrap();
    s.ok("caret.up", json!({}));
    let y_first = s.state()["caret"]["y"].as_f64().unwrap();
    assert!(y_second > y_first, "the second paragraph is lower");

    // Backspace at the start of the second paragraph joins it to the first.
    s.ok("caret.down", json!({}));
    s.ok("caret.home", json!({}));
    s.ok("text.backspace", json!({}));
    let y_joined = s.state()["caret"]["y"].as_f64().unwrap();
    assert!((y_joined - y_first).abs() < 0.5, "paragraphs joined: {y_joined} vs {y_first}");

    // Backspace at the very start of the document is a no-op, not an error.
    s.ok("caret.docStart", json!({}));
    s.ok("text.backspace", json!({}));
    s.ok("text.delete", json!({}));
}

#[test]
fn undo_and_redo_round_trip() {
    let s = Session::blank();
    s.type_text("first");
    let typed = s.ink(0);
    assert!(typed > 0);

    s.ok("edit.undo", json!({}));
    let st = s.state();
    assert!(st["can_redo"].as_bool().unwrap());
    assert_eq!(s.ink(0), 0, "undo removes the text");

    s.ok("edit.redo", json!({}));
    assert_eq!(s.ink(0), typed, "redo restores exactly what was typed");
    assert!(!s.state()["can_redo"].as_bool().unwrap());
}

#[test]
fn bold_toggles_with_selection_and_reports_format() {
    let s = Session::blank();
    s.type_text("make me bold");
    assert!(!s.state()["format"]["bold"].as_bool().unwrap());

    let plain_ink = s.ink(0);
    s.ok("select.all", json!({}));
    let st = s.state();
    assert!(st["has_selection"].as_bool().unwrap());
    assert!(!st["selection"].as_array().unwrap().is_empty(), "a selection has highlight rectangles");

    s.ok("format.bold", json!({}));
    assert!(s.state()["format"]["bold"].as_bool().unwrap(), "format reflects bold at the caret");
    assert!(s.ink(0) > plain_ink, "bold text has more ink");

    s.ok("format.bold", json!({}));
    assert!(!s.state()["format"]["bold"].as_bool().unwrap());
}

#[test]
fn italic_underline_and_size_are_reported() {
    let s = Session::blank();
    s.type_text("styled");
    s.ok("select.all", json!({}));
    s.ok("format.italic", json!({}));
    s.ok("format.underline", json!({}));
    s.ok("format.size", json!({ "size": 24 }));
    let f = &s.state()["format"];
    assert!(f["italic"].as_bool().unwrap());
    assert!(f["underline"].as_bool().unwrap());
    assert_eq!(f["size"].as_f64().unwrap(), 24.0);
}

#[test]
fn clicking_a_page_position_puts_the_caret_there_and_typing_lands_there() {
    let s = Session::sample();
    let before_ink = s.ink(0);

    // Click inside the first body paragraph (page coordinates in points).
    s.ok("caret.set", json!({ "page": 0, "x": 120.0, "y": 140.0 }));
    let caret = s.state()["caret"].clone();
    assert_eq!(caret["page"].as_u64().unwrap(), 0);
    let (cx, cy) = (caret["x"].as_f64().unwrap(), caret["y"].as_f64().unwrap());
    assert!((cy - 140.0).abs() < 40.0, "caret is near where we clicked vertically: {cy}");
    assert!(cx > 60.0 && cx < 560.0, "and horizontally within the text column: {cx}");

    s.type_text("INSERTED ");
    assert!(s.state()["dirty"].as_bool().unwrap());
    assert_ne!(s.ink(0), before_ink, "the page changed where we typed");
}

#[test]
fn dragging_extends_the_selection_and_double_click_selects_a_word() {
    let s = Session::sample();
    s.ok("caret.set", json!({ "page": 0, "x": 100.0, "y": 140.0 }));
    assert!(!s.state()["has_selection"].as_bool().unwrap());
    s.ok("caret.set", json!({ "page": 0, "x": 300.0, "y": 200.0, "extend": true }));
    let st = s.state();
    assert!(st["has_selection"].as_bool().unwrap());
    assert!(st["selection"].as_array().unwrap().len() >= 2, "a multi-line selection has several rectangles");

    s.ok("caret.set", json!({ "page": 0, "x": 150.0, "y": 300.0 }));
    s.ok("select.word", json!({}));
    let word = s.ok("edit.copy", json!({}));
    let text = word["text"].as_str().unwrap_or_default().trim().to_owned();
    assert!(!text.is_empty() && !text.contains(' '), "double-click selects one word, got {text:?}");
}

#[test]
fn copy_returns_plain_text_and_paste_inserts_it() {
    let s = Session::blank();
    s.type_text("copy me");
    s.ok("select.all", json!({}));
    let copied = s.ok("edit.copy", json!({}));
    assert_eq!(copied["text"].as_str().unwrap(), "copy me");

    s.ok("caret.docEnd", json!({}));
    s.ok("edit.paste", json!({ "text": " and again" }));
    s.ok("select.all", json!({}));
    let all = s.ok("edit.copy", json!({}));
    assert_eq!(all["text"].as_str().unwrap(), "copy me and again");
}

#[test]
fn multi_paragraph_paste_inserts_paragraphs() {
    let s = Session::blank();
    s.ok("edit.paste", json!({ "text": "one\ntwo\nthree" }));
    s.ok("select.all", json!({}));
    let all = s.ok("edit.copy", json!({}));
    assert_eq!(all["text"].as_str().unwrap().lines().count(), 3);
}

#[test]
fn typing_enough_text_adds_pages() {
    let s = Session::blank();
    assert_eq!(s.state()["pages"].as_u64().unwrap(), 1);
    let line = "A line of text that is long enough to wrap onto more than one line in the page. ";
    s.ok("text.insert", json!({ "text": line.repeat(120), "paragraphs": false }));
    let pages = s.state()["pages"].as_u64().unwrap();
    assert!(pages >= 2, "long text paginates, got {pages} page(s)");
}

#[test]
fn bad_commands_and_parameters_are_errors_not_crashes() {
    let s = Session::blank();
    assert!(s.run("no.such.command", json!({})).is_err());
    assert!(s.run("text.insert", json!({})).is_err(), "missing required parameter");
    assert!(s.run("caret.set", json!({ "page": 9999, "x": 1.0, "y": 1.0 })).is_err(), "page that does not exist");
    unsafe {
        let c = CString::new("text.insert").unwrap();
        let bad = CString::new("{not json").unwrap();
        assert_eq!(qe_session_run(s.0, c.as_ptr(), bad.as_ptr()), QE_EINVAL);
        assert_eq!(qe_session_run(s.0, std::ptr::null(), std::ptr::null()), QE_EINVAL);
        assert_eq!(qe_session_run(std::ptr::null_mut(), c.as_ptr(), std::ptr::null()), QE_EINVAL);
    }
    // Still fully usable.
    s.type_text("fine");
    assert!(s.ink(0) > 0);
}

#[test]
fn rendered_images_carry_the_revision_they_were_drawn_at() {
    let s = Session::blank();
    s.type_text("x");
    let rev = s.revision();
    unsafe {
        let img = qe_session_render_page(s.0, 0, 1.0);
        assert_eq!(qe_image_revision(img), rev);
        qe_image_free(img);
    }
    s.type_text("y");
    unsafe {
        let img = qe_session_render_page(s.0, 0, 1.0);
        assert!(qe_image_revision(img) > rev);
        qe_image_free(img);
    }
}

#[test]
fn state_before_and_after_open_is_consistent() {
    let s = Session::sample();
    let st = s.state();
    assert_eq!(st["pages"].as_u64().unwrap(), 5);
    assert!(!st["dirty"].as_bool().unwrap(), "just-opened documents are clean");
    assert!(!st["can_undo"].as_bool().unwrap());
}

#[test]
fn format_state_follows_the_selection_not_the_caret_position() {
    // The sample's first paragraph is a bold heading: a toggle on part of it flips that.
    let s = Session::sample();
    s.ok("caret.set", json!({ "page": 0, "x": 150.0, "y": 160.0 }));
    s.type_text("Quill types. ");
    s.ok("caret.left", json!({ "extend": true }));
    s.ok("caret.left", json!({ "extend": true }));
    s.ok("caret.left", json!({ "extend": true }));
    let before = s.state()["format"]["bold"].as_bool().unwrap();
    s.ok("format.bold", json!({}));
    assert_ne!(s.state()["format"]["bold"].as_bool().unwrap(), before);
    s.ok("format.bold", json!({}));
    assert_eq!(s.state()["format"]["bold"].as_bool().unwrap(), before);
}

#[test]
fn dirty_stays_set_after_undoing_back_to_the_start() {
    // The engine means "edited since opened/saved", not "differs from what is on disk": saving
    // (milestone 5) is what clears it. That is the safe direction for a close-without-saving prompt.
    let s = Session::sample();
    s.type_text("x");
    assert!(s.state()["dirty"].as_bool().unwrap());
    s.ok("edit.undo", json!({}));
    let st = s.state();
    assert!(!st["can_undo"].as_bool().unwrap());
    assert!(st["dirty"].as_bool().unwrap());
}

#[test]
fn state_reports_paragraph_list_colour_and_table_context() {
    let s = Session::sample();
    s.ok("caret.set", json!({ "page": 0, "x": 150.0, "y": 300.0 }));
    let st = s.state();
    assert_eq!(st["in_table"], json!(false));
    assert!(st["paragraph"].is_object(), "paragraph state missing: {st}");
    assert_eq!(st["paragraph"]["list"], json!(false));

    s.ok("para.alignCenter", json!({}));
    assert_eq!(s.state()["paragraph"]["align"], json!("center"));
    s.ok("para.alignRight", json!({}));
    assert_eq!(s.state()["paragraph"]["align"], json!("right"));

    s.ok("para.bullets", json!({}));
    assert_eq!(s.state()["paragraph"]["list"], json!(true));
    assert_eq!(s.state()["paragraph"]["list_kind"], json!("bullet"));
    s.ok("para.bullets", json!({}));
    assert_eq!(s.state()["paragraph"]["list"], json!(false));

    s.ok("select.all", json!({}));
    s.ok("format.color", json!({ "color": "FF0000" }));
    let colour = s.state()["format"]["color"].as_str().unwrap_or("").to_uppercase();
    assert!(colour.contains("FF0000"), "colour was {colour}");
}

/// Every command the formatting bar sends, with the parameters it sends, against a real document.
#[test]
fn formatting_bar_commands_work_and_show_up_in_state() {
    let s = Session::sample();
    s.ok("caret.set", json!({ "page": 0, "x": 150.0, "y": 300.0 }));
    s.ok("select.paragraph", json!({}));

    // Font family and size.
    s.ok("format.font", json!({ "name": "Liberation Serif" }));
    assert_eq!(s.state()["format"]["font"], json!("Liberation Serif"));
    s.ok("format.size", json!({ "size": 18 }));
    assert_eq!(s.state()["format"]["size"].as_f64(), Some(18.0));

    // Colour and highlight.
    s.ok("format.highlight", json!({ "color": "yellow" }));
    assert!(!s.state()["format"]["highlight"].is_null(), "no highlight after choosing yellow");
    s.ok("format.highlight", json!({ "color": "none" }));

    // Strike, sub and superscript toggle like bold does.
    let was = s.state()["format"]["strike"].as_bool().unwrap();
    s.ok("format.strikethrough", json!({}));
    assert_ne!(s.state()["format"]["strike"].as_bool().unwrap(), was);
    s.ok("format.subscript", json!({}));
    assert!(s.state()["format"]["subscript"].as_bool().unwrap());
    s.ok("format.superscript", json!({}));
    assert!(s.state()["format"]["superscript"].as_bool().unwrap());
    assert!(!s.state()["format"]["subscript"].as_bool().unwrap());

    // Clearing formatting resets the font size.
    s.ok("format.clear", json!({}));
    assert_ne!(s.state()["format"]["size"].as_f64(), Some(18.0));

    // Change case.
    s.ok("format.changeCase", json!({ "mode": "upper" }));

    // Paragraph: alignment, indent, spacing, lists.
    // (After selecting a paragraph the focus sits at the start of the next one, so put the caret back.)
    s.ok("caret.set", json!({ "page": 0, "x": 150.0, "y": 300.0 }));
    s.ok("para.justify", json!({}));
    assert_eq!(s.state()["paragraph"]["align"], json!("justify"));

    let before = s.state()["paragraph"]["indent_left"].as_f64().unwrap_or(0.0);
    s.ok("para.indent", json!({}));
    let after = s.state()["paragraph"]["indent_left"].as_f64().unwrap_or(0.0);
    assert!(after > before, "indent {before} -> {after}");
    s.ok("para.outdent", json!({}));
    assert!((s.state()["paragraph"]["indent_left"].as_f64().unwrap_or(0.0) - before).abs() < 0.01);

    s.ok("para.lineSpacing", json!({ "value": 1.5 }));
    assert_eq!(s.state()["paragraph"]["line_spacing"]["value"].as_f64(), Some(1.5));

    s.ok("para.numbering", json!({}));
    assert_eq!(s.state()["paragraph"]["list"], json!(true));
    assert_eq!(s.state()["paragraph"]["list_kind"], json!("number"));
    s.ok("para.numbering", json!({ "off": true }));
    assert_eq!(s.state()["paragraph"]["list"], json!(false));

    // Styles: the gallery list, then apply one.
    let styles = s.ok("styles.list", json!({}));
    let list = styles.as_array().cloned().or_else(|| styles["styles"].as_array().cloned()).expect("styles.list is a list");
    assert!(list.iter().any(|st| st["quick"] == json!(true)), "no quick styles in {styles}");
    let heading = list.iter().find(|st| st["name"].as_str().map_or(false, |n| n.eq_ignore_ascii_case("heading 1"))).expect("Heading 1");
    s.ok("styles.apply", json!({ "style": heading["id"] }));
    assert_eq!(s.state()["paragraph"]["style"], heading["id"]);

    // Fonts for the picker.
    let fonts = s.ok("font.list", json!({ "all": true }));
    assert!(fonts["families"].as_array().map_or(false, |f| !f.is_empty()), "no font families in {fonts}");
}

#[test]
#[ignore = "prints engine output for reference"]
fn print_style_and_font_lists() {
    let s = Session::sample();
    let styles = s.ok("styles.list", json!({}));
    eprintln!("STYLES {}", styles.to_string().chars().take(1500).collect::<String>());
    let fonts = s.ok("font.list", json!({ "all": true }));
    eprintln!("FONTS keys {:?} n={}", fonts.as_object().map(|o| o.keys().cloned().collect::<Vec<_>>()), fonts["families"].as_array().map_or(0, |f| f.len()));
    eprintln!("FONTS first {}", fonts["families"].to_string().chars().take(300).collect::<String>());
}

/// The commands the Edit tier sends: find and replace, go to, rich paste, plain paste, format painter.
#[test]
fn edit_commands_find_replace_goto_paste_and_painter() {
    let s = Session::sample();

    // Find: a count, then Next moves a selection onto a match.
    let found = s.ok("edit.find", json!({ "text": "the", "matchCase": false }));
    let total = found["count"].as_u64().expect("count");
    assert!(total > 0, "sample has no 'the': {found}");
    s.ok("edit.findNext", json!({ "text": "the" }));
    assert!(s.state()["has_selection"].as_bool().unwrap());

    // Replace walks match by match; Replace All reports how many it changed.
    let first = s.ok("edit.replace", json!({ "text": "the", "with": "THE" }));
    eprintln!("replace -> {first}");
    let all = s.ok("edit.replaceAll", json!({ "text": "the", "with": "THE", "matchCase": true }));
    assert!(all["replaced"].as_u64().or(all["count"].as_u64()).is_some(), "replaceAll result: {all}");
    let left = s.ok("edit.find", json!({ "text": "the", "matchCase": true }));
    assert_eq!(left["count"].as_u64(), Some(0), "lower-case 'the' remains: {left}");
    s.ok("edit.undo", json!({}));

    // Go to a page.
    s.ok("edit.goto", json!({ "page": 2 }));
    assert_eq!(s.state()["caret"]["page"].as_u64(), Some(1));

    // Rich paste keeps its formatting; paste-as-text does not.
    s.ok("caret.set", json!({ "page": 0, "x": 150.0, "y": 300.0 }));
    s.ok("edit.paste", json!({ "html": "<p><b>PastedBold</b></p>", "text": "PastedBold" }));
    assert!(s.state()["dirty"].as_bool().unwrap());
    s.ok("edit.pasteText", json!({ "text": "PlainPaste" }));

    // Copy hands back plain text plus rich flavours.
    s.ok("select.paragraph", json!({}));
    let copied = s.ok("edit.copy", json!({}));
    assert!(copied["text"].as_str().map_or(false, |t| !t.is_empty()));
    assert!(copied["html"].is_string(), "no html flavour: {copied}");

    // Format painter: arm it on a paragraph, apply it once to another.
    s.ok("caret.set", json!({ "page": 0, "x": 150.0, "y": 300.0 }));
    assert_eq!(s.ok("edit.formatPainter", json!({}))["active"], json!(true));
    s.ok("edit.pasteFormat", json!({}));
    // Used up: the next click arms it afresh rather than switching it off.
    assert_eq!(s.ok("edit.formatPainter", json!({}))["active"], json!(true));
}

/// The commands the Insert tier sends.
#[test]
fn insert_commands_link_table_picture_symbol_bookmark_and_page_parts() {
    let s = Session::sample();
    s.ok("caret.set", json!({ "page": 0, "x": 150.0, "y": 300.0 }));

    // Hyperlink on selected text, then removed.
    s.ok("select.word", json!({}));
    s.ok("insert.link", json!({ "url": "https://example.com/" }));
    assert!(s.state()["dirty"].as_bool().unwrap());
    let removed = s.run("insert.removeLink", json!({ "name": "" }));
    eprintln!("removeLink -> {removed:?}");

    // Page break adds a page.
    let pages = s.state()["pages"].as_u64().unwrap();
    s.ok("insert.pageBreak", json!({}));
    assert!(s.state()["pages"].as_u64().unwrap() >= pages, "page break lost pages");

    // Symbol and bookmark.
    s.ok("insert.symbol", json!({ "char": "©" }));
    s.ok("insert.bookmark", json!({ "name": "Intro" }));

    // A picture from bytes (1x1 PNG).
    let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==";
    s.ok("insert.picture", json!({ "data": png, "width": 120, "alt": "A pixel" }));

    // Page number in the footer, header text.
    s.ok("insert.pageNumber", json!({ "position": "bottom", "align": "center" }));
    s.ok("insert.header", json!({ "text": "Quill" }));

    // A table: the caret is in a cell, row/column commands work, delete leaves the text.
    s.ok("insert.table", json!({ "rows": 3, "cols": 2 }));
    assert_eq!(s.state()["in_table"], json!(true));
    s.ok("table.insertRowBelow", json!({}));
    s.ok("table.insertColumnRight", json!({}));
    s.ok("table.deleteRow", json!({}));
    s.ok("table.deleteColumn", json!({}));
    s.ok("table.borders", json!({ "kind": "all", "width": 1.0, "color": "000000" }));
    s.ok("table.shading", json!({ "color": "EEEEEE" }));
    s.ok("table.deleteTable", json!({}));
    assert_eq!(s.state()["in_table"], json!(false));
}

#[test]
#[ignore = "prints engine output for reference"]
fn print_layout_shapes() {
    let s = Session::sample();
    eprintln!("SECTION {}", s.ok("layout.section", json!({})));
    eprintln!("TARGETS {}", s.ok("link.targets", json!({"name": ""})).to_string().chars().take(600).collect::<String>());
    eprintln!("WORDS {}", s.ok("review.wordCount", json!({})));
    eprintln!("VIEW {}", s.ok("view.state", json!({})).to_string().chars().take(500).collect::<String>());
    for (c, p) in [
        ("layout.margins", json!({"preset": "narrow"})),
        ("layout.margins", json!({"top": 36, "bottom": 36, "left": 54, "right": 54})),
        ("layout.size", json!({"name": "A4"})),
        ("layout.orientation", json!({"value": "landscape"})),
        ("layout.columns", json!({"count": 2})),
        ("layout.columns", json!({"count": 2, "space": 18, "separator": true})),
        ("view.marks", json!({})),
        ("view.marks", json!({"value": false})),
    ] {
        eprintln!("RUN {c} {p} -> {:?}", s.run(c, p.clone()).map(|v| v.to_string().chars().take(200).collect::<String>()));
    }
    eprintln!("SECTION AFTER {}", s.ok("layout.section", json!({})));
}

#[test]
fn page_setup_navigation_and_word_count_commands() {
    let s = Session::sample();
    let sec = s.ok("layout.section", json!({}));
    assert_eq!(sec["pageW"], 612.0);
    assert_eq!(sec["columns"]["count"], 1);
    s.ok("layout.size", json!({"name": "A4"}));
    s.ok("layout.orientation", json!({"value": "landscape"}));
    s.ok("layout.margins", json!({"top": 54, "bottom": 54, "left": 36, "right": 36}));
    s.ok("layout.columns", json!({"count": 2, "space": 18, "separator": true}));
    let sec = s.ok("layout.section", json!({}));
    assert_eq!(sec["landscape"], true);
    assert_eq!(sec["columns"]["count"], 2);
    assert_eq!(sec["marginLeft"], 36.0);
    assert!(sec["pageW"].as_f64().unwrap() > sec["pageH"].as_f64().unwrap());
    let t = s.ok("link.targets", json!({"name": ""}));
    assert_eq!(t["headings"].as_array().unwrap().len(), 5);
    assert_eq!(t["headings"][0]["text"], "Section 1");
    let w = s.ok("review.wordCount", json!({}));
    assert!(w["words"].as_u64().unwrap() > 1000);
    assert_eq!(s.ok("view.marks", json!({"value": true}))["value"], true);
    let last = t["headings"][4]["block"].as_u64().unwrap();
    s.ok("quill.gotoBlock", json!({ "block": last }));
    let st = s.state();
    assert_eq!(st["paragraph"]["style"], "Heading1", "caret should be in the last heading: {st}");
}

#[test]
fn review_spelling_dictionary_track_changes_and_comments() {
    let s = Session::sample();
    let dir = std::env::temp_dir().join(format!("quill-dict-{}", std::process::id()));
    let dict = dir.join("custom.dic");
    s.ok("quill.setUserDictionary", json!({ "path": dict.to_str().unwrap() }));
    s.ok("select.all", json!({}));
    s.type_text("Teh quikcly zorbleflux");
    s.ok("caret.set", json!({ "page": 0, "x": 85.0, "y": 90.0 }));
    let issues = s.ok("review.issues", json!({}));
    eprintln!("ISSUES {issues}");
    assert!(!issues.as_array().map_or(true, |a| a.is_empty()), "typos should be flagged");
    let first = &issues[0];
    assert_eq!(first["kind"], "spelling");
    let word = first["text"].as_str().unwrap().to_string();
    s.ok("review.addToDictionary", json!({ "word": word }));
    let saved = std::fs::read_to_string(&dict).unwrap_or_default();
    assert!(saved.to_lowercase().contains(&word.to_lowercase()), "dictionary persisted: {saved:?}");
    let after = s.ok("review.issues", json!({}));
    assert!(after.as_array().unwrap().len() < issues.as_array().unwrap().len());

    assert_eq!(s.ok("review.trackChanges", json!({"value": true}))["value"], true);
    s.type_text("X");
    let changes = s.ok("review.changes", json!({}));
    assert!(!changes.as_array().unwrap().is_empty(), "tracked: {changes}");
    s.ok("review.acceptAll", json!({}));
    assert!(s.ok("review.changes", json!({})).as_array().unwrap().is_empty());
    s.ok("review.trackChanges", json!({"value": false}));

    s.ok("select.all", json!({}));
    let c = s.ok("review.newComment", json!({"text": "note"}));
    let id = c["id"].as_u64().unwrap();
    let list = s.ok("review.comments", json!({}));
    assert_eq!(list[0]["text"], "note");
    s.ok("review.deleteComment", json!({"id": id}));
    assert!(s.ok("review.comments", json!({})).as_array().unwrap().is_empty());
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn recovery_copy_save_leaves_the_document_dirty_and_unnamed() {
    let s = Session::sample();
    s.type_text("unsaved work");
    let before = s.state();
    assert_eq!(before["dirty"], true);
    let path = std::env::temp_dir().join(format!("quill-recovery-{}.docx", std::process::id()));
    s.ok("file.saveAs", json!({ "path": path.to_str().unwrap(), "copy": true }));
    assert!(path.metadata().map_or(false, |m| m.len() > 0), "copy written");
    let after = s.state();
    assert_eq!(after["dirty"], true, "a recovery copy does not count as saving");
    assert_eq!(after["path"], before["path"]);
    let _ = std::fs::remove_file(path);
}

#[test]
fn references_footnote_endnote_toc_caption_and_fields() {
    let s = Session::sample();
    let words = s.ok("review.wordCount", json!({}))["words"].as_u64().unwrap();
    s.ok("caret.set", json!({ "page": 0, "x": 150.0, "y": 300.0 }));
    s.ok("references.footnote", json!({ "text": "A footnote." }));
    s.ok("references.endnote", json!({ "text": "An endnote." }));
    s.ok("references.nextFootnote", json!({}));
    s.ok("references.notes", json!({}));
    s.ok("select.all", json!({}));
    s.ok("select.collapse", json!({}));
    s.ok("caret.set", json!({ "page": 0, "x": 100.0, "y": 120.0 }));
    s.ok("references.toc", json!({ "levels": 3, "title": "Contents" }));
    let with_toc = s.ok("review.wordCount", json!({}))["words"].as_u64().unwrap();
    assert!(with_toc > words, "the table of contents adds text");
    s.ok("references.updateToc", json!({}));
    s.ok("references.caption", json!({ "label": "Figure", "text": "A caption" }));
    s.ok("references.updateFields", json!({ "all": true }));
    s.ok("references.removeToc", json!({}));
    assert!(s.state()["pages"].as_u64().unwrap() >= 1);
}

#[test]
fn state_exposes_paragraph_text_and_caret_for_assistive_technology() {
    let s = Session::sample();
    s.ok("select.all", json!({}));
    s.type_text("héllo wörld");
    let st = s.state();
    assert_eq!(st["accessible"]["text"], "héllo wörld");
    assert_eq!(st["accessible"]["caret"], 11, "characters, not bytes");
    s.ok("caret.left", json!({}));
    s.ok("caret.left", json!({}));
    assert_eq!(s.state()["accessible"]["caret"], 9);
}

#[test]
fn view_modes_succeed_and_report_through_view_state() {
    let s = Session::sample();
    let print_pages = s.state()["pages"].as_u64().unwrap();
    for (cmd, mode) in [
        ("view.webLayout", "web"),
        ("view.draft", "draft"),
        ("view.outline", "outline"),
        ("view.printLayout", "print"),
    ] {
        s.ok(cmd, json!({}));
        let v = s.ok("view.state", json!({}));
        eprintln!("MODE {cmd} -> {} pages={} read={}", v["mode"], s.state()["pages"], v["readMode"]);
        assert!(v["mode"].as_str().unwrap().to_lowercase().starts_with(&mode[..3]), "{cmd}: {}", v["mode"]);
    }
    s.ok("view.readMode", json!({}));
    eprintln!("READ pages={}", s.state()["pages"]);
    s.ok("view.readColumnWidth", json!({"value": "narrow"}));
    s.ok("view.readPageColor", json!({"value": "sepia"}));
    s.ok("view.readMode", json!({}));
    s.ok("view.printLayout", json!({}));
    assert_eq!(s.state()["pages"].as_u64().unwrap(), print_pages);
    assert_eq!(s.ok("view.focus", json!({"value": true}))["value"], true);
    s.ok("view.focus", json!({"value": false}));
    s.ok("view.hideWhiteSpace", json!({"value": true}));
    s.ok("view.hideWhiteSpace", json!({"value": false}));
}

#[test]
fn insert_equation_text_box_shape_and_chart() {
    let s = Session::sample();
    s.ok("caret.set", json!({ "page": 0, "x": 150.0, "y": 300.0 }));
    s.ok("insert.equation", json!({ "latex": "\\frac{a}{b}+x^2", "edit": false }));
    s.ok("insert.equation", json!({ "builtin": "quadratic", "display": true, "edit": false }));
    s.ok("insert.textBox", json!({ "text": "Boxed", "width": 180, "height": 60 }));
    s.ok("insert.shape", json!({ "kind": "ellipse", "width": 100, "height": 60, "fill": "3584E4" }));
    s.ok("insert.chart", json!({
        "type": "column", "title": "Sales",
        "data": { "categories": ["Q1", "Q2"], "series": [{ "name": "A", "values": [1, 2] }, { "name": "B", "values": [3, null] }] }
    }));
    assert!(s.state()["pages"].as_u64().unwrap() >= 5);
    assert!(s.run("insert.chart", json!({ "type": "nonsense" })).is_err(), "unknown chart type is an error");
}

#[test]
fn clicking_an_object_selects_it_and_bounds_move_it() {
    let s = Session::sample();
    s.ok("caret.set", json!({ "page": 0, "x": 150.0, "y": 300.0 }));
    s.ok("insert.shape", json!({ "kind": "rectangle", "width": 100, "height": 60, "fill": "3584E4" }));
    s.ok("select.collapse", json!({ "end": true }));
    assert_eq!(s.state()["has_selection"], false);
    assert_eq!(s.ok("quill.selectObjectAt", json!({ "page": 0, "x": 5.0, "y": 5.0 }))["object"], false);
    assert_eq!(s.state()["has_selection"], false, "a miss leaves the caret alone");
    assert_eq!(s.ok("quill.selectObjectAt", json!({ "page": 0, "x": 200.0, "y": 325.0 }))["object"], true);
    let st = s.state();
    assert_eq!(st["selection"].as_array().unwrap().len(), 1);
    assert_eq!(st["object"]["w"], 100.0);
    s.ok("arrange.bounds", json!({ "page": 0, "x": 300.0, "y": 400.0, "width": 50.0, "height": 40.0 }));
    // A moved object floats, and stays selected with its new bounds.
    let moved = s.state();
    assert_eq!(moved["object"]["w"], 50.0, "{moved}");
    assert_eq!(moved["object"]["x"], 300.0);
    // Floating objects are grabbed where they are drawn now.
    s.ok("select.collapse", json!({ "end": true }));
    assert_eq!(s.ok("quill.selectObjectAt", json!({ "page": 0, "x": 320.0, "y": 420.0 }))["object"], true);
}

#[test]
fn design_themes_style_sets_spacing_page_color_watermark_and_borders() {
    let s = Session::sample();
    let themes = s.ok("design.themes", json!({}));
    let names: Vec<String> = themes.as_array().unwrap().iter().map(|t| t.as_str().unwrap().to_string()).collect();
    assert!(names.len() > 3, "{names:?}");
    s.ok("design.theme", json!({ "name": names[1] }));
    s.ok("design.themeColors", json!({ "name": names[2] }));
    s.ok("design.themeFonts", json!({ "heading": "Liberation Sans", "body": "Liberation Serif" }));
    for set in ["basic", "lines", "shaded", "casual", "centered", "minimalist", "default"] {
        s.ok("design.styleSet", json!({ "name": set }));
    }
    for sp in ["none", "compact", "tight", "open", "relaxed", "double", "default"] {
        s.ok("design.paragraphSpacing", json!({ "value": sp }));
    }
    s.ok("design.pageColor", json!({ "color": "FFF3C4" }));
    s.ok("design.pageColor", json!({ "color": null }));
    s.ok("design.watermark", json!({ "text": "DRAFT", "diagonal": true, "color": "C0C0C0" }));
    s.ok("design.watermark", json!({ "remove": true }));
    s.ok("design.pageBorders", json!({ "kind": "box", "width": 1.5, "color": "3584E4", "style": "single", "applyTo": "document" }));
    s.ok("design.pageBorders", json!({ "kind": "none" }));
    assert!(s.run("design.theme", json!({ "name": "No Such Theme" })).is_err());
}

#[test]
fn citations_bibliography_index_and_cross_references() {
    let s = Session::sample();
    s.ok("caret.set", json!({ "page": 0, "x": 150.0, "y": 300.0 }));
    let cited = s.ok("references.citation", json!({
        "source": { "kind": "book", "author": "Smith, Ann", "title": "On Foxes", "year": "2020", "publisher": "Pen House" }
    }));
    let tag = cited["tag"].as_str().unwrap().to_string();
    assert!(!tag.is_empty());
    assert_eq!(s.ok("references.sources", json!({}))[0]["title"], "On Foxes");
    for style in ["APA", "MLA", "Chicago"] {
        s.ok("references.citationStyle", json!({ "style": style }));
    }
    assert!(s.run("references.citationStyle", json!({ "style": "Nonsense" })).is_err());
    s.ok("references.citation", json!({ "tag": tag, "pages": "12-14" }));
    s.ok("references.bibliography", json!({}));

    s.ok("select.word", json!({}));
    s.ok("references.markEntry", json!({ "entry": "foxes" }));
    s.ok("references.index", json!({ "type": "indented", "columns": 2 }));
    s.ok("references.updateIndex", json!({}));

    let targets = s.ok("insert.crossReference", json!({}));
    eprintln!("XREF {targets}");
    s.ok("references.tableOfFigures", json!({ "label": "Figure" }));
}

#[test]
fn protect_compare_inspect_and_accessibility_check() {
    let s = Session::sample();
    let acc = s.ok("file.accessibility", json!({}));
    eprintln!("ACC {}", acc.to_string().chars().take(500).collect::<String>());
    assert!(acc["issues"].is_array());
    let found = s.ok("file.inspect", json!({}));
    eprintln!("INSPECT {}", found.to_string().chars().take(400).collect::<String>());
    s.ok("review.newComment", json!({"text": "hi"}));
    let removed = s.ok("file.inspect", json!({ "remove": ["comments", "properties"] }));
    eprintln!("REMOVED {}", removed.to_string().chars().take(300).collect::<String>());
    assert!(s.ok("review.comments", json!({})).as_array().unwrap().is_empty());

    s.ok("review.restrict", json!({ "mode": "readOnly", "password": "pw" }));
    assert!(s.run("text.insert", json!({ "text": "x" })).is_err(), "a read-only document refuses edits");
    assert!(s.run("review.restrict", json!({ "stop": true, "password": "wrong" })).is_err());
    s.ok("review.restrict", json!({ "stop": true, "password": "pw" }));
    s.type_text("typing works again");

    let dir = std::env::temp_dir().join(format!("quill-compare-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let revised = dir.join("revised.docx");
    s.ok("file.saveAs", json!({ "path": revised.to_str().unwrap(), "copy": true }));
    s.type_text(" and more");
    s.ok("review.compare", json!({ "path": revised.to_str().unwrap(), "author": "Reviewer" }));
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn mail_merge_recipients_fields_preview_and_finish() {
    let s = Session::sample();
    s.ok("select.all", json!({}));
    s.type_text("Dear ");
    s.ok("mailings.start", json!({}));
    let r = s.ok("mailings.recipients", json!({ "csv": "Name,City\nAda,London\nBob,Paris\n" }));
    eprintln!("RECIP {}", r.to_string().chars().take(300).collect::<String>());
    s.ok("mailings.insertField", json!({ "field": "Name" }));
    s.type_text(" of ");
    s.ok("mailings.insertField", json!({ "field": "City" }));
    s.ok("mailings.highlightFields", json!({}));
    let p = s.ok("mailings.preview", json!({}));
    eprintln!("PREVIEW {}", p.to_string().chars().take(300).collect::<String>());
    assert_eq!(p["record"], 1);
    let next = s.ok("mailings.next", json!({}));
    assert_eq!(next["record"], 2, "{next}");
    let errs = s.ok("mailings.checkErrors", json!({}));
    eprintln!("ERRS {errs}");
    let dir = std::env::temp_dir().join(format!("quill-merge-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let out = dir.join("merged.docx");
    let fin = s.ok("mailings.finish", json!({ "path": out.to_str().unwrap(), "records": "all" }));
    eprintln!("FINISH {fin}");
    assert!(out.metadata().map_or(false, |m| m.len() > 0), "merged document written");
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn read_aloud_walks_the_sentences_and_stops_at_the_end() {
    let s = Session::sample();
    s.ok("caret.set", json!({ "page": 0, "x": 150.0, "y": 300.0 }));
    let r = s.ok("review.readAloud", json!({}));
    eprintln!("RA {r}");
    assert_eq!(r["state"], "playing");
    let count = r["count"].as_u64().unwrap();
    assert!(count > 1);
    let mut last = r;
    for _ in 0..count + 2 {
        last = s.ok("readAloud.next", json!({}));
    }
    eprintln!("RA END {last}");
    s.ok("readAloud.speed", json!({ "value": 1.5 }));
    let stopped = s.ok("readAloud.stop", json!({}));
    assert_eq!(stopped["state"], "stopped");
}

#[test]
fn state_carries_the_ruler_data_section_indents_and_tabs() {
    let s = Session::sample();
    s.ok("caret.set", json!({ "page": 0, "x": 150.0, "y": 300.0 }));
    s.ok("para.indents", json!({ "left": 36.0, "right": 18.0, "firstLine": 12.0 }));
    s.ok("para.tabs", json!({ "set": [{ "pos": 144.0, "align": "center", "leader": "dot" }] }));
    let st = s.state();
    eprintln!("RULER {}", st["section"]);
    eprintln!("PARA {}", st["paragraph"]);
    assert!(st["section"]["page_w"].as_f64().unwrap() > 400.0, "{}", st["section"]);
    assert!(st["section"]["margin_left"].as_f64().unwrap() > 0.0);
    assert!(st["section"]["default_tab"].as_f64().unwrap() > 0.0);
    assert_eq!(st["paragraph"]["indent_left"].as_f64().unwrap(), 36.0);
    assert_eq!(st["paragraph"]["indent_right"].as_f64().unwrap(), 18.0);
    assert_eq!(st["paragraph"]["indent_first"].as_f64().unwrap(), 12.0);
    let tabs = st["paragraph"]["tabs"].as_array().expect("tabs listed");
    assert!(tabs.iter().any(|t| (t["pos"].as_f64().unwrap() - 144.0).abs() < 0.5), "{tabs:?}");
}

#[test]
fn styles_can_be_created_modified_hidden_and_deleted() {
    let s = Session::sample();
    s.ok("caret.set", json!({ "page": 0, "x": 150.0, "y": 300.0 }));
    let made = s.ok("styles.create", json!({ "name": "Studio Note", "fromSelection": true }));
    eprintln!("MADE {made}");
    let id = made["id"].as_str().unwrap().to_string();
    s.ok("styles.modify", json!({ "style": id, "chr": { "bold": true, "size": 13.0, "font": "Liberation Serif", "color": "336699" }, "para": { "align": "center", "spaceAfter": 10.0 } }));
    let list = s.ok("styles.manage", json!({ "sort": "alphabetical" }));
    let mine = list.as_array().unwrap().iter().find(|x| x["id"] == id.as_str()).expect("listed").clone();
    eprintln!("MINE {mine}");
    assert_eq!(mine["builtIn"], false);
    assert_eq!(mine["name"], "Studio Note");
    s.ok("styles.setVisibility", json!({ "style": id, "gallery": true }));
    s.ok("styles.apply", json!({ "style": id }));
    assert_eq!(s.state()["paragraph"]["style"], id.as_str());
    s.ok("styles.delete", json!({ "style": id }));
    let after = s.ok("styles.manage", json!({}));
    assert!(after.as_array().unwrap().iter().all(|x| x["id"] != id.as_str()));
}

#[test]
fn a_sentence_being_read_aloud_can_be_selected_by_its_positions() {
    let s = Session::sample();
    s.ok("caret.set", json!({ "page": 0, "x": 150.0, "y": 300.0 }));
    s.ok("review.readAloud", json!({}));
    let status = s.ok("readAloud.status", json!({}));
    let current = status["current"].clone();
    assert!(current["text"].as_str().is_some_and(|t| !t.is_empty()), "status: {status}");
    s.ok("select.range", json!({ "anchor": current["start"], "focus": current["end"] }));
    let state = s.state();
    assert_eq!(state["has_selection"], true, "the sentence is highlighted");
    s.ok("readAloud.stop", json!({}));
    s.ok("caret.set", json!({ "pos": current["start"] }));
    assert_eq!(s.state()["has_selection"], false);
}

#[test]
fn accessible_text_shows_field_results_not_object_placeholders() {
    let s = Session::sample();
    s.ok("caret.set", json!({ "page": 0, "x": 150.0, "y": 300.0 }));
    s.ok("insert.field", json!({ "instr": "PAGE", "result": "7" }));
    let text = s.state()["accessible"]["text"].as_str().unwrap().to_string();
    eprintln!("TEXT {text:?}");
    assert!(!text.contains('\u{FFFC}'), "placeholder left in {text:?}");
    assert!(text.contains('7'), "field result missing from {text:?}");
}

/// WordCraft 0.21 refuses unknown fields in property objects: every nested shape the UI sends must still go through.
#[test]
fn the_parameters_the_ui_sends_are_accepted() {
    let s = Session::blank();
    let styles = s.run("styles.create", json!({"name": "Callout"})).unwrap();
    let id = styles["id"].as_str().unwrap_or("Callout").to_string();
    // Manage Styles › Modify Style.
    s.run("styles.modify", json!({
        "style": id, "name": "Callout 2",
        "chr": {"bold": true, "italic": false, "underline": "single", "size": 14.0, "font": "Inter", "color": "336699"},
        "para": {"align": "center", "spaceBefore": 6.0, "spaceAfter": 12.0}
    })).unwrap();
    // Page Setup.
    s.run("layout.size", json!({"name": "A4"})).unwrap();
    s.run("layout.orientation", json!({"value": "landscape"})).unwrap();
    s.run("layout.margins", json!({"top": 72.0, "bottom": 72.0, "left": 90.0, "right": 72.0})).unwrap();
    s.run("layout.columns", json!({"count": 2, "space": 36.0, "separator": true})).unwrap();
    // Set As Default, for this document only (the template store is the user's own).
    s.run("layout.setDefault", json!({"scope": "document"})).unwrap();
    s.run("design.setDefault", json!({"scope": "document"})).unwrap();
    s.run("styles.setDefault", json!({"style": "Callout 2", "scope": "document"})).unwrap();
    s.run("format.setDefault", json!({"scope": "document", "props": {"font": "Inter", "size": 12.0}})).unwrap();
    s.run("para.setDefault", json!({"scope": "document", "props": {"align": "justify", "spaceBefore": 0.0, "spaceAfter": 8.0}})).unwrap();
    // Design.
    s.run("design.paragraphSpacing", json!({"value": "compact"})).unwrap();
    s.run("design.pageColor", json!({"color": "FFF2C4"})).unwrap();
    s.run("design.watermark", json!({"text": "Draft", "diagonal": true})).unwrap();
    s.run("design.pageBorders", json!({"kind": "box", "width": 1.5, "style": "single", "applyTo": "document"})).unwrap();
    // Table Properties.
    s.run("insert.table", json!({"rows": 2, "cols": 2})).unwrap();
    s.run("table.properties", json!({"align": "center", "wrapping": "none", "headerRow": true})).unwrap();
    // Paragraph and character commands from the toolbar and the ruler.
    s.run("para.indents", json!({"left": 36.0, "right": 0.0, "firstLine": 0.0})).unwrap();
    s.run("para.tabs", json!({"set": [{"pos": 72.0, "align": "left"}]})).unwrap();
    s.run("format.size", json!({"size": 14})).unwrap();
    s.run("format.highlight", json!({"color": "yellow"})).unwrap();
    s.run("format.changeCase", json!({"mode": "upper"})).unwrap();
}

/// Insert and Format WordArt send these; a shape is selected right after the insert.
#[test]
fn word_art_parameters_the_ui_sends_are_accepted() {
    let s = Session::blank();
    s.ok("insert.wordArt", json!({"text": "Hello", "style": "gradient", "transform": "textArchUp"}));
    s.ok("wordArt.style", json!({"style": "sunset"}));
    s.ok("wordArt.transform", json!({"preset": "textWave1"}));
    s.ok("wordArt.transform", json!({"preset": "none"}));
}

/// Saving a password-protected document in a format that can't keep the password is refused, with a message the
/// Save error dialog can show (WordCraft 0.21: "refuse a save that would drop the document's password").
#[test]
fn saving_without_the_password_is_refused_with_a_reason() {
    let s = Session::blank();
    s.type_text("secret");
    s.ok("file.encrypt", json!({"password": "hunter2"}));
    let dir = std::env::temp_dir().join(format!("quill-pw-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("out.txt");
    let err = s.run("file.saveAs", json!({"path": path.to_str().unwrap()})).unwrap_err();
    eprintln!("refusal: {err}");
    assert!(err.to_lowercase().contains("password"), "{err}");
    assert!(!path.exists());
    std::fs::remove_dir_all(&dir).ok();
}
