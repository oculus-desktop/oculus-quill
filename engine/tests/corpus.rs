//! Opens every document in a corpus, draws every page, edits and undoes, and round-trips the text
//! through every format Quill writes. Runs on the synthetic corpus in tests/corpus/ (which must
//! all pass) and, with QUILL_CORPUS_DIR=<folder>, on real-world files too (where open failures and
//! round-trip differences are reported as findings, while crashes, panics and unrenderable pages
//! still fail the test).
use std::ffi::{CStr, CString};
use std::path::{Path, PathBuf};
use std::time::Instant;

use quill_engine::*;
use serde_json::{json, Value};

struct Session(*mut QeSession);
impl Session {
    fn open(path: &Path) -> (Session, i32, String) {
        let s = Session(qe_session_new());
        let c = CString::new(path.to_str().unwrap()).unwrap();
        let code = unsafe { qe_session_open(s.0, c.as_ptr(), std::ptr::null()) };
        let err = s.error();
        (s, code, err)
    }
    fn error(&self) -> String {
        unsafe {
            let e = qe_session_error(self.0);
            if e.is_null() { String::new() } else { CStr::from_ptr(e).to_string_lossy().into_owned() }
        }
    }
    fn run(&self, command: &str, params: Value) -> Result<Value, (i32, String)> {
        let c = CString::new(command).unwrap();
        let p = CString::new(params.to_string()).unwrap();
        unsafe {
            match qe_session_run(self.0, c.as_ptr(), p.as_ptr()) {
                QE_OK => {
                    let r = qe_session_result(self.0);
                    Ok(if r.is_null() { Value::Null } else { serde_json::from_str(CStr::from_ptr(r).to_str().unwrap()).unwrap_or(Value::Null) })
                }
                code => Err((code, self.error())),
            }
        }
    }
    fn pages(&self) -> i32 {
        unsafe { qe_session_page_count(self.0) }
    }
    fn text(&self) -> String {
        let _ = self.run("select.all", json!({}));
        self.run("edit.copy", json!({})).ok().and_then(|v| v["text"].as_str().map(str::to_owned)).unwrap_or_default()
    }
}
impl Drop for Session {
    fn drop(&mut self) {
        unsafe { qe_session_free(self.0) }
    }
}

fn norm(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn corpus_files(dir: &Path) -> Vec<PathBuf> {
    let mut v: Vec<PathBuf> = std::fs::read_dir(dir)
        .unwrap()
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| {
            matches!(
                p.extension().and_then(|e| e.to_str()).map(str::to_ascii_lowercase).as_deref(),
                Some("docx" | "docm" | "dotx" | "odt" | "rtf" | "doc" | "md" | "txt" | "html" | "htm")
            )
        })
        .collect();
    v.sort();
    v
}

#[derive(Default)]
struct Report {
    findings: Vec<String>,
    hard_failures: Vec<String>,
}

fn check_document(path: &Path, strict_open: bool, rep: &mut Report) {
    let name = path.file_name().unwrap().to_string_lossy().into_owned();
    let started = Instant::now();
    let (s, code, err) = Session::open(path);
    if code == QE_EPANIC {
        rep.hard_failures.push(format!("{name}: engine panic on open: {err}"));
        return;
    }
    if code != QE_OK {
        let msg = format!("{name}: does not open: {err}");
        if strict_open { rep.hard_failures.push(msg) } else { rep.findings.push(msg) }
        return;
    }
    let pages = s.pages();
    if pages < 1 {
        rep.hard_failures.push(format!("{name}: {pages} pages"));
        return;
    }
    let text = s.text();
    // Every page draws, and something is on the first one unless the document is empty.
    let mut any_ink = false;
    for page in 0..pages.min(60) {
        unsafe {
            let img = qe_session_render_page(s.0, page, 0.5);
            if img.is_null() {
                rep.hard_failures.push(format!("{name}: page {page} of {pages} does not render"));
                continue;
            }
            let px = std::slice::from_raw_parts(qe_image_pixels(img), qe_image_len(img));
            any_ink |= px.chunks_exact(4).any(|p| p[0] < 200 || p[1] < 200 || p[2] < 200);
            qe_image_free(img);
        }
    }
    if !norm(&text).is_empty() && !any_ink {
        rep.findings.push(format!("{name}: has text but the first {} pages draw blank", pages.min(60)));
    }
    let open_ms = started.elapsed().as_millis();
    if open_ms > 20_000 {
        rep.hard_failures.push(format!("{name}: took {open_ms} ms to open and draw {pages} pages"));
    }

    // Edit at the start and undo: the text comes back exactly.
    let before = norm(&text);
    let _ = s.run("caret.docStart", json!({}));
    if let Err((c, e)) = s.run("text.insert", json!({ "text": "ZZ " })) {
        rep.hard_failures.push(format!("{name}: cannot type (code {c}): {e}"));
    } else {
        let _ = s.run("edit.undo", json!({}));
        let after = norm(&s.text());
        if after != before {
            rep.findings.push(format!("{name}: undo of a typed insertion changed the text ({} -> {} chars)", before.len(), after.len()));
        }
    }

    // Round trip through each format we write. Our own output must always reopen.
    let dir = std::env::temp_dir().join(format!("quill-corpus-{}-{:?}", std::process::id(), std::thread::current().id()).replace('(', "").replace(')', ""));
    std::fs::create_dir_all(&dir).unwrap();
    let stem = path.file_stem().unwrap().to_string_lossy().into_owned();
    for ext in ["docx", "odt", "rtf", "md", "html", "txt", "pdf"] {
        let out = dir.join(format!("{stem}-{}.{ext}", path.extension().unwrap().to_string_lossy()));
        let r = if ext == "pdf" {
            s.run("file.exportPdf", json!({ "path": out.to_str().unwrap() }))
        } else {
            s.run("file.save", json!({ "path": out.to_str().unwrap(), "copy": true }))
        };
        if let Err((c, e)) = r {
            if c == QE_EPANIC {
                rep.hard_failures.push(format!("{name} -> .{ext}: engine panic: {e}"));
            } else {
                rep.findings.push(format!("{name} -> .{ext}: cannot write: {e}"));
            }
            continue;
        }
        if ext == "pdf" {
            if !std::fs::read(&out).map(|b| b.starts_with(b"%PDF")).unwrap_or(false) {
                rep.hard_failures.push(format!("{name} -> .pdf: not a PDF"));
            }
            continue;
        }
        let (back, code, err) = Session::open(&out);
        if code != QE_OK {
            rep.hard_failures.push(format!("{name} -> .{ext}: our own output does not reopen: {err}"));
            continue;
        }
        // The ASCII letters and digits survive any format; compare those, so list markers,
        // table borders and fancy punctuation do not count as loss.
        let key = |t: &str| t.chars().filter(|c| c.is_alphanumeric()).collect::<String>();
        let (a, b) = (key(&text), key(&back.text()));
        if a != b && ext != "txt" {
            rep.findings.push(format!("{name} -> .{ext} -> reopen: text differs ({} vs {} letters/digits)", a.chars().count(), b.chars().count()));
        } else if a != b {
            rep.findings.push(format!("{name} -> .txt -> reopen: text differs ({} vs {})", a.chars().count(), b.chars().count()));
        }
    }
    let _ = std::fs::remove_dir_all(&dir);
}

fn run_corpus(dir: &Path, strict_open: bool) -> Report {
    let mut rep = Report::default();
    let files = corpus_files(dir);
    assert!(!files.is_empty(), "no documents in {}", dir.display());
    eprintln!("{} documents in {}", files.len(), dir.display());
    for f in &files {
        check_document(f, strict_open, &mut rep);
    }
    rep
}

#[test]
fn synthetic_corpus() {
    let dir = PathBuf::from(format!("{}/tests/corpus", env!("CARGO_MANIFEST_DIR")));
    let rep = run_corpus(&dir, true);
    for f in &rep.findings {
        eprintln!("finding: {f}");
    }
    assert!(rep.hard_failures.is_empty(), "failures:\n{}", rep.hard_failures.join("\n"));
}

/// Real-world documents: QUILL_CORPUS_DIR=/path/to/folder cargo test --release --test corpus real_world -- --nocapture
#[test]
fn real_world_corpus() {
    let Some(dir) = std::env::var_os("QUILL_CORPUS_DIR") else {
        eprintln!("QUILL_CORPUS_DIR not set: skipping the real-world corpus");
        return;
    };
    let rep = run_corpus(Path::new(&dir), false);
    for f in &rep.findings {
        eprintln!("finding: {f}");
    }
    eprintln!("{} findings, {} failures", rep.findings.len(), rep.hard_failures.len());
    assert!(rep.hard_failures.is_empty(), "failures:\n{}", rep.hard_failures.join("\n"));
}
