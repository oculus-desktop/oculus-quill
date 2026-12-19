//! Saving and exporting through the C ABI.
use std::ffi::{CStr, CString};
use std::path::PathBuf;

use quill_engine::*;
use serde_json::{json, Value};

struct Session(*mut QeSession);

impl Session {
    fn blank() -> Session {
        Session(qe_session_new())
    }
    fn open(path: &str) -> Session {
        let s = Session::blank();
        let c = CString::new(path).unwrap();
        assert_eq!(unsafe { qe_session_open(s.0, c.as_ptr(), std::ptr::null()) }, QE_OK);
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
                _ => Err(CStr::from_ptr(qe_session_error(self.0)).to_string_lossy().into_owned()),
            }
        }
    }
    fn ok(&self, command: &str, params: Value) -> Value {
        self.run(command, params).unwrap_or_else(|e| panic!("{command}: {e}"))
    }
    fn state(&self) -> Value {
        unsafe {
            let p = qe_session_state(self.0);
            let v = serde_json::from_str(CStr::from_ptr(p).to_str().unwrap()).unwrap();
            qe_string_free(p);
            v
        }
    }
    fn all_text(&self) -> String {
        self.ok("select.all", json!({}));
        self.ok("edit.copy", json!({}))["text"].as_str().unwrap().to_owned()
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        unsafe { qe_session_free(self.0) }
    }
}

fn scratch(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("quill-save-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    dir.join(name)
}

fn sample_copy(name: &str) -> PathBuf {
    let dst = scratch(name);
    std::fs::copy(format!("{}/tests/fixtures/sample.docx", env!("CARGO_MANIFEST_DIR")), &dst).unwrap();
    dst
}

#[test]
fn save_writes_the_edit_and_clears_dirty() {
    let path = sample_copy("save.docx");
    let s = Session::open(path.to_str().unwrap());
    s.ok("text.insert", json!({ "text": "QUILLSAVED " }));
    assert!(s.state()["dirty"].as_bool().unwrap());

    let r = s.ok("file.save", json!({}));
    assert_ne!(r["saved"], json!(false), "{r}");
    assert!(!s.state()["dirty"].as_bool().unwrap(), "saving clears dirty");

    let again = Session::open(path.to_str().unwrap());
    assert!(again.all_text().contains("QUILLSAVED"), "the edit is in the file");
    // Editing afterwards makes it dirty again.
    s.ok("text.insert", json!({ "text": "more" }));
    assert!(s.state()["dirty"].as_bool().unwrap());
}

#[test]
fn save_as_changes_the_path_and_format_follows_the_extension() {
    let src = sample_copy("orig.docx");
    let s = Session::open(src.to_str().unwrap());
    s.ok("text.insert", json!({ "text": "ODTTEXT " }));

    let dst = scratch("other.odt");
    s.ok("file.saveAs", json!({ "path": dst.to_str().unwrap() }));
    assert_eq!(s.state()["path"].as_str().unwrap(), dst.to_str().unwrap());
    assert!(!s.state()["dirty"].as_bool().unwrap());
    // It is really an OpenDocument package, not a renamed docx.
    let bytes = std::fs::read(&dst).unwrap();
    assert!(bytes.starts_with(b"PK"));
    assert!(String::from_utf8_lossy(&bytes).contains("application/vnd.oasis.opendocument.text"));

    let back = Session::open(dst.to_str().unwrap());
    assert!(back.all_text().contains("ODTTEXT"));
    // The original file was not touched by Save As.
    let orig = Session::open(src.to_str().unwrap());
    assert!(!orig.all_text().contains("ODTTEXT"));
}

#[test]
fn export_copy_leaves_the_document_and_its_path_alone() {
    let src = sample_copy("exp.docx");
    let s = Session::open(src.to_str().unwrap());
    s.ok("text.insert", json!({ "text": "EDITED " }));

    let pdf = scratch("exp.pdf");
    s.ok("file.exportPdf", json!({ "path": pdf.to_str().unwrap() }));
    assert!(std::fs::read(&pdf).unwrap().starts_with(b"%PDF"));

    let md = scratch("exp.md");
    s.ok("file.save", json!({ "path": md.to_str().unwrap(), "copy": true }));
    assert!(std::fs::read_to_string(&md).unwrap().contains("EDITED"));

    let st = s.state();
    assert_eq!(st["path"].as_str().unwrap(), src.to_str().unwrap(), "still the original file");
    assert!(st["dirty"].as_bool().unwrap(), "exporting is not saving");
}

#[test]
fn save_without_a_file_asks_for_a_name_instead_of_failing() {
    let s = Session::blank();
    s.ok("text.insert", json!({ "text": "new" }));
    assert!(s.state()["path"].is_null());
    let r = s.ok("file.save", json!({}));
    assert_eq!(r["saved"], json!(false));
    assert!(s.state()["dirty"].as_bool().unwrap(), "nothing was written");
}

#[test]
fn save_to_an_unwritable_place_is_an_error_and_keeps_dirty() {
    let src = sample_copy("ro.docx");
    let s = Session::open(src.to_str().unwrap());
    s.ok("text.insert", json!({ "text": "x" }));
    let r = s.run("file.saveAs", json!({ "path": "/nonexistent-dir/definitely/not/here.docx" }));
    assert!(r.is_err(), "{r:?}");
    assert!(s.state()["dirty"].as_bool().unwrap());
    // and the session still works
    s.ok("text.insert", json!({ "text": "y" }));
}

#[test]
fn autosave_refuses_to_overwrite_a_file_changed_elsewhere() {
    let path = sample_copy("conflict.docx");
    let s = Session::open(path.to_str().unwrap());
    s.ok("text.insert", json!({ "text": "mine " }));
    // Another program replaces the file.
    std::thread::sleep(std::time::Duration::from_millis(1100));
    std::fs::write(&path, b"someone else's file").unwrap();
    let r = s.run("file.save", json!({ "ifUnchanged": true }));
    assert!(r.is_err(), "must not clobber: {r:?}");
    assert_eq!(std::fs::read(&path).unwrap(), b"someone else's file");
}

#[test]
fn unwritable_formats_are_refused_and_text_formats_are_written() {
    let src = sample_copy("fmt.docx");
    let s = Session::open(src.to_str().unwrap());
    s.ok("text.insert", json!({ "text": "x" }));
    for ext in ["doc", "xyz"] {
        let p = scratch(&format!("fmt.{ext}"));
        assert!(s.run("file.saveAs", json!({ "path": p.to_str().unwrap() })).is_err(), ".{ext} must be refused");
        assert!(!p.exists(), "nothing written for .{ext}");
        assert!(s.state()["dirty"].as_bool().unwrap());
    }
    for (ext, magic) in [("html", "<!DOCTYPE"), ("rtf", "{\\rtf1"), ("md", "# ")] {
        let p = scratch(&format!("fmt.{ext}"));
        s.ok("file.save", json!({ "path": p.to_str().unwrap(), "copy": true }));
        assert!(std::fs::read_to_string(&p).unwrap().starts_with(magic), ".{ext}");
    }
}
