//! Hostile input through the C ABI: nothing may crash the process, and a failed call must leave
//! the session usable. Engine panics are caught at the boundary (QE_EPANIC); each one found here
//! is a bug to report, so the tests count them rather than hide them.
//!
//! Deterministic (fixed seeds) so a failure reproduces. Raise QUILL_FUZZ_ITERS for a longer run.
use std::ffi::{CStr, CString};
use std::path::PathBuf;

use quill_engine::*;
use serde_json::{json, Value};

struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }
    fn below(&mut self, n: usize) -> usize {
        (self.next() % n.max(1) as u64) as usize
    }
    fn pick<'a, T>(&mut self, items: &'a [T]) -> &'a T {
        &items[self.below(items.len())]
    }
}

fn iters(default: usize) -> usize {
    std::env::var("QUILL_FUZZ_ITERS").ok().and_then(|v| v.parse().ok()).unwrap_or(default)
}

fn fixture(name: &str) -> Vec<u8> {
    std::fs::read(format!("{}/tests/fixtures/{name}", env!("CARGO_MANIFEST_DIR"))).unwrap()
}

fn scratch(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("quill-fuzz-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    dir.join(name)
}

#[derive(Default, Debug)]
struct Tally {
    ok: usize,
    refused: usize,
    panics: Vec<String>,
}

struct Session(*mut QeSession);
impl Session {
    fn new() -> Session {
        Session(qe_session_new())
    }
    fn open(&self, path: &PathBuf) -> i32 {
        let c = CString::new(path.to_str().unwrap()).unwrap();
        unsafe { qe_session_open(self.0, c.as_ptr(), std::ptr::null()) }
    }
    fn run(&self, command: &str, params: &Value) -> (i32, String) {
        let c = CString::new(command).unwrap();
        let p = CString::new(params.to_string()).unwrap();
        unsafe {
            let code = qe_session_run(self.0, c.as_ptr(), p.as_ptr());
            let e = qe_session_error(self.0);
            (code, if e.is_null() { String::new() } else { CStr::from_ptr(e).to_string_lossy().into_owned() })
        }
    }
    fn error(&self) -> String {
        unsafe {
            let e = qe_session_error(self.0);
            if e.is_null() { String::new() } else { CStr::from_ptr(e).to_string_lossy().into_owned() }
        }
    }
    /// The session answers and can draw its first page.
    fn assert_alive(&self, context: &str) {
        unsafe {
            let n = qe_session_page_count(self.0);
            assert!(n >= 1, "{context}: page count {n}");
            let img = qe_session_render_page(self.0, 0, 0.5);
            assert!(!img.is_null(), "{context}: cannot render after the call");
            qe_image_free(img);
            let s = qe_session_state(self.0);
            assert!(!s.is_null(), "{context}: no state");
            qe_string_free(s);
        }
    }
}
impl Drop for Session {
    fn drop(&mut self) {
        unsafe { qe_session_free(self.0) }
    }
}

fn tally_open(t: &mut Tally, code: i32, what: &str, error: String) {
    match code {
        QE_OK => t.ok += 1,
        QE_EPANIC => t.panics.push(format!("{what}: {error}")),
        _ => t.refused += 1,
    }
}

fn mutate(rng: &mut Rng, original: &[u8]) -> Vec<u8> {
    let mut d = original.to_vec();
    match rng.below(6) {
        0 => {
            for _ in 0..1 + rng.below(8) {
                let i = rng.below(d.len());
                d[i] ^= 1 << rng.below(8);
            }
        }
        1 => {
            for _ in 0..1 + rng.below(4) {
                let i = rng.below(d.len());
                d[i] = rng.next() as u8;
            }
        }
        2 => d.truncate(rng.below(d.len())),
        3 => {
            let a = rng.below(d.len());
            let b = (a + rng.below(300)).min(d.len());
            let chunk: Vec<u8> = d[a..b].to_vec();
            let at = rng.below(d.len());
            for (k, byte) in chunk.into_iter().enumerate() {
                d.insert(at + k, byte);
            }
        }
        4 => {
            let a = rng.below(d.len());
            let b = (a + rng.below(200)).min(d.len());
            d.drain(a..b);
        }
        _ => {
            // overwrite a run with a hostile number or marker
            let i = rng.below(d.len().saturating_sub(4).max(1));
            let v: [u8; 4] = *rng.pick(&[[0xff; 4], [0, 0, 0, 0], [0xff, 0xff, 0xff, 0x7f], [0, 0, 0, 0x80]]);
            for (k, b) in v.iter().enumerate() {
                if i + k < d.len() {
                    d[i + k] = *b;
                }
            }
        }
    }
    d
}

fn fuzz_open(name: &str, ext: &str, seed: u64, n: usize) -> Tally {
    let original = fixture(name);
    let mut rng = Rng(seed);
    let mut t = Tally::default();
    let s = Session::new();
    for i in 0..n {
        let path = scratch(&format!("case-{seed}.{ext}"));
        std::fs::write(&path, mutate(&mut rng, &original)).unwrap();
        let code = s.open(&path);
        let err = s.error();
        tally_open(&mut t, code, &format!("{name} mutation #{i}"), err);
        // Whatever happened, the session still works (a failed open keeps the old document).
        s.assert_alive(&format!("{name} #{i}"));
    }
    t
}

#[test]
fn mutated_docx_never_crashes_and_leaves_a_usable_session() {
    let n = iters(250);
    // The stored variant lets bit flips land in the XML itself instead of in a deflate stream.
    let stored = fuzz_open("sample-stored.docx", "docx", 0xD0C5, n);
    let packed = fuzz_open("sample.docx", "docx", 0xC0FFEE, n);
    eprintln!("stored: {stored:?}\npacked: {packed:?}");
    let panics: Vec<_> = stored.panics.iter().chain(packed.panics.iter()).collect();
    assert!(panics.is_empty(), "{} engine panics while opening mutated docx:\n{}", panics.len(),
        panics.iter().take(10).map(|s| s.to_string()).collect::<Vec<_>>().join("\n"));
}

#[test]
fn random_bytes_under_every_extension_are_refused_cleanly() {
    let mut rng = Rng(0xBAD5EED);
    let mut t = Tally::default();
    let s = Session::new();
    for ext in ["docx", "docm", "odt", "rtf", "doc", "md", "txt", "html", "htm", "xyz", ""] {
        for case in 0..iters(40) / 4 {
            let len = [0usize, 1, 7, 64, 1024, 20000][rng.below(6)];
            let bytes: Vec<u8> = (0..len).map(|_| rng.next() as u8).collect();
            let path = scratch(&format!("rand-{case}.{ext}"));
            std::fs::write(&path, bytes).unwrap();
            let code = s.open(&path);
            let err = s.error();
            tally_open(&mut t, code, &format!(".{ext} case {case}"), err);
            s.assert_alive(&format!(".{ext} random #{case}"));
        }
    }
    eprintln!("random bytes: {t:?}");
    assert!(t.panics.is_empty(), "{} panics:\n{}", t.panics.len(), t.panics.iter().take(10).cloned().collect::<Vec<_>>().join("\n"));
}

#[test]
fn text_formats_survive_hostile_text() {
    let mut rng = Rng(0x7E57);
    let mut t = Tally::default();
    let s = Session::new();
    let pieces: &[&str] = &[
        "# ", "## ", "* ", "1. ", "> ", "```", "\n", "\r\n", "\t", "<b>", "</b>", "<p>", "<table><tr><td>", "<script>", "&amp;", "&#x1F600;",
        "{\\rtf1\\ansi", "\\b ", "\\par ", "{", "}", "\\'e9", "\\u-1 ", "\u{202e}", "\u{200d}", "\u{0}", "\u{feff}", "😀", "ａｂｃ", "a\u{301}\u{301}\u{301}",
        "[x](http://", "![", "|---|", "\\\\", "%", "$$", "<!--", "-->", "<![CDATA[",
    ];
    for ext in ["md", "txt", "html", "rtf"] {
        for case in 0..iters(60) / 4 {
            let mut text = String::new();
            for _ in 0..rng.below(300) {
                text.push_str(rng.pick(pieces));
                if rng.below(3) == 0 {
                    text.push_str(&"x".repeat(rng.below(40)));
                }
            }
            let path = scratch(&format!("text-{case}.{ext}"));
            std::fs::write(&path, text).unwrap();
            let code = s.open(&path);
            let err = s.error();
            tally_open(&mut t, code, &format!(".{ext} text case {case}"), err);
            s.assert_alive(&format!(".{ext} text #{case}"));
        }
    }
    eprintln!("hostile text: {t:?}");
    assert!(t.panics.is_empty(), "{} panics:\n{}", t.panics.len(), t.panics.iter().take(10).cloned().collect::<Vec<_>>().join("\n"));
}

const COMMANDS: &[&str] = &[
    "text.insert", "text.newParagraph", "text.backspace", "text.delete", "text.tab", "text.lineBreak", "text.deleteWordBack",
    "text.deleteWordForward", "text.pageBreak", "caret.left", "caret.right", "caret.up", "caret.down", "caret.home", "caret.end",
    "caret.docStart", "caret.docEnd", "caret.pageUp", "caret.pageDown", "caret.wordLeft", "caret.wordRight", "caret.paraUp",
    "caret.paraDown", "caret.set", "select.all", "select.word", "select.paragraph", "select.line", "select.collapse", "edit.undo", "edit.redo",
    "edit.copy", "edit.cut", "edit.paste", "edit.find", "edit.findNext", "edit.findPrevious", "edit.replaceAll", "format.bold",
    "format.italic", "format.underline", "format.size", "format.font", "format.color", "format.clear", "format.state",
];

fn random_params(rng: &mut Rng) -> Value {
    let long = "x".repeat(5000);
    let strings = ["", "a", "Hello world", "two\nlines", "\u{0}\u{1}", "😀é\u{301}", "\u{202e}rtl", "^p^t^#", "\\d+", "[", "(?", long.as_str()];
    let s = rng.pick(&strings).to_string();
    let nums = [json!(0), json!(1), json!(-1), json!(11), json!(72), json!(999), json!(1e9), json!(-1e9), json!(0.5), json!(4294967296u64), json!(null)];
    let num = rng.pick(&nums).clone();
    match rng.below(8) {
        0 => json!({}),
        1 => json!({ "text": s }),
        2 => json!({ "text": s, "with": rng.pick(&strings), "matchCase": rng.below(2) == 0, "regex": rng.below(2) == 0, "wildcards": rng.below(2) == 0 }),
        3 => json!({ "page": num, "x": rng.pick(&nums), "y": rng.pick(&nums), "extend": rng.below(2) == 0 }),
        4 => json!({ "size": num }),
        5 => json!({ "value": rng.below(2) == 0, "color": rng.pick(&strings) }),
        6 => json!({ "font": s }),
        _ => json!({ "text": num, "page": s, "extend": s, "size": [1, 2] }),
    }
}

fn fuzz_commands(open_sample: bool, seed: u64, steps: usize) -> Tally {
    let mut rng = Rng(seed);
    let mut t = Tally::default();
    let s = Session::new();
    if open_sample {
        let p = scratch("cmd-sample.docx");
        std::fs::write(&p, fixture("sample.docx")).unwrap();
        assert_eq!(s.open(&p), QE_OK);
    }
    for step in 0..steps {
        let cmd = *rng.pick(COMMANDS);
        let params = random_params(&mut rng);
        let (code, err) = s.run(cmd, &params);
        match code {
            QE_OK => t.ok += 1,
            QE_EPANIC => t.panics.push(format!("step {step}: {cmd} {params}: {err}")),
            _ => t.refused += 1,
        }
        if step % 25 == 0 {
            s.assert_alive(&format!("after step {step} ({cmd})"));
        }
    }
    s.assert_alive("end of command fuzz");
    t
}

#[test]
fn random_command_sequences_on_a_blank_document() {
    let t = fuzz_commands(false, 0xFEED, iters(2500));
    eprintln!("blank: ok {} refused {} panics {}", t.ok, t.refused, t.panics.len());
    assert!(t.panics.is_empty(), "{} panics:\n{}", t.panics.len(), t.panics.iter().take(10).cloned().collect::<Vec<_>>().join("\n"));
}

#[test]
fn random_command_sequences_on_the_sample_document() {
    let t = fuzz_commands(true, 0xBEEF, iters(2500));
    eprintln!("sample: ok {} refused {} panics {}", t.ok, t.refused, t.panics.len());
    assert!(t.panics.is_empty(), "{} panics:\n{}", t.panics.len(), t.panics.iter().take(10).cloned().collect::<Vec<_>>().join("\n"));
}

#[test]
fn boundary_calls_with_null_and_out_of_range_arguments() {
    unsafe {
        assert_eq!(qe_session_open(std::ptr::null_mut(), std::ptr::null(), std::ptr::null()), QE_EINVAL);
        assert!(qe_session_render_page(std::ptr::null_mut(), 0, 1.0).is_null());
        assert!(qe_session_state(std::ptr::null_mut()).is_null());
        assert!(qe_session_result(std::ptr::null()).is_null());
        assert!(qe_session_error(std::ptr::null()).is_null());
        assert_eq!(qe_session_page_count(std::ptr::null_mut()), -1);
        qe_session_free(std::ptr::null_mut());
        qe_image_free(std::ptr::null_mut());
        qe_string_free(std::ptr::null_mut());
        assert_eq!(qe_image_width(std::ptr::null()), 0);
        assert!(qe_image_pixels(std::ptr::null()).is_null());
        assert_eq!(qe_image_revision(std::ptr::null()), 0);
    }
    let s = Session::new();
    unsafe {
        for page in [-1, -2147483648, 1, 100, 2147483647] {
            assert!(qe_session_render_page(s.0, page, 1.0).is_null(), "page {page}");
        }
        // Absurd scales must be refused or clamped, never allocate gigabytes or crash.
        for scale in [0.0f32, -1.0, f32::NAN, f32::INFINITY, 1e-30, 1e9] {
            let img = qe_session_render_page(s.0, 0, scale);
            if !img.is_null() {
                let bytes = qe_image_len(img);
                assert!(bytes < 600 * 1024 * 1024, "scale {scale} produced a {bytes}-byte image");
                qe_image_free(img);
            }
        }
        let (mut w, mut h) = (0f32, 0f32);
        assert_ne!(qe_session_page_size(s.0, 5, &mut w, &mut h), QE_OK);
        assert_ne!(qe_session_page_size(s.0, -1, &mut w, &mut h), QE_OK);
    }
    s.assert_alive("after boundary abuse");
}
