//! Leak checks through the C ABI without valgrind: do the same work many times and see whether
//! resident memory keeps growing. Not as exact as ASAN or valgrind (see README), but it catches a
//! missing free in a per-call path, which is what a bridge like this can get wrong.
use std::ffi::{CStr, CString};
use std::sync::{Mutex, MutexGuard};

use quill_engine::*;
use serde_json::json;

/// Resident memory belongs to the whole process, so these tests must not overlap.
static SERIAL: Mutex<()> = Mutex::new(());

fn serial() -> MutexGuard<'static, ()> {
    SERIAL.lock().unwrap_or_else(|e| e.into_inner())
}

fn rss_kib() -> u64 {
    // /proc/self/statm: pages of resident memory in the second field.
    let s = std::fs::read_to_string("/proc/self/statm").unwrap();
    let pages: u64 = s.split_whitespace().nth(1).unwrap().parse().unwrap();
    pages * 4
}

fn sample() -> CString {
    CString::new(format!("{}/tests/fixtures/sample.docx", env!("CARGO_MANIFEST_DIR"))).unwrap()
}

/// Runs `work` until memory settles, then 'rounds' more times, and returns the growth in KiB.
fn growth(mut work: impl FnMut(), warmup: usize, rounds: usize) -> i64 {
    for _ in 0..warmup {
        work();
    }
    let before = rss_kib() as i64;
    for _ in 0..rounds {
        work();
    }
    rss_kib() as i64 - before
}

fn report(name: &str, kib: i64, limit: i64) {
    eprintln!("{name}: grew {kib} KiB (limit {limit})");
    assert!(kib < limit, "{name}: memory grew by {kib} KiB over the run (limit {limit}): likely a leak");
}

#[test]
fn rendering_pages_and_freeing_images_does_not_grow() {
    let _serial = serial();
    let s = qe_session_new();
    unsafe { assert_eq!(qe_session_open(s, sample().as_ptr(), std::ptr::null()), QE_OK) };
    let g = growth(
        || unsafe {
            for page in 0..5 {
                let img = qe_session_render_page(s, page, 1.0);
                assert!(!img.is_null());
                qe_image_free(img);
            }
        },
        20,
        200,
    );
    unsafe { qe_session_free(s) };
    // 1000 full-page renders of ~3.5 MB each: a missing qe_image_free would be gigabytes.
    report("render+free", g, 40 * 1024);
}

#[test]
fn state_strings_and_results_do_not_grow() {
    let _serial = serial();
    let s = qe_session_new();
    unsafe { assert_eq!(qe_session_open(s, sample().as_ptr(), std::ptr::null()), QE_OK) };
    let cmd = CString::new("caret.right").unwrap();
    let copy = CString::new("edit.copy").unwrap();
    let g = growth(
        || unsafe {
            for _ in 0..50 {
                let st = qe_session_state(s);
                assert!(!st.is_null());
                qe_string_free(st);
                assert_eq!(qe_session_run(s, cmd.as_ptr(), std::ptr::null()), QE_OK);
                let _ = qe_session_run(s, copy.as_ptr(), std::ptr::null());
                let p = qe_session_path(s);
                qe_string_free(p);
            }
        },
        20,
        200,
    );
    unsafe { qe_session_free(s) };
    report("state+run+path", g, 20 * 1024);
}

#[test]
fn opening_and_freeing_sessions_does_not_grow() {
    let _serial = serial();
    let g = growth(
        || unsafe {
            let s = qe_session_new();
            assert_eq!(qe_session_open(s, sample().as_ptr(), std::ptr::null()), QE_OK);
            let img = qe_session_render_page(s, 0, 0.5);
            qe_image_free(img);
            qe_session_free(s);
        },
        10,
        100,
    );
    // Fonts and caches are process-wide and settle during warm-up.
    report("open+free session", g, 40 * 1024);
}

#[test]
fn failed_opens_and_errors_do_not_grow() {
    let _serial = serial();
    let bad = std::env::temp_dir().join(format!("quill-leak-bad-{}.docx", std::process::id()));
    std::fs::write(&bad, b"not a zip at all").unwrap();
    let bad_c = CString::new(bad.to_str().unwrap()).unwrap();
    let s = qe_session_new();
    let nope = CString::new("no.such.command").unwrap();
    let g = growth(
        || unsafe {
            for _ in 0..100 {
                assert_ne!(qe_session_open(s, bad_c.as_ptr(), std::ptr::null()), QE_OK);
                let _ = CStr::from_ptr(qe_session_error(s));
                assert_ne!(qe_session_run(s, nope.as_ptr(), std::ptr::null()), QE_OK);
            }
        },
        20,
        200,
    );
    unsafe { qe_session_free(s) };
    let _ = std::fs::remove_file(bad);
    report("error paths", g, 10 * 1024);
}

#[test]
fn editing_and_undoing_for_a_long_time_stays_bounded() {
    let _serial = serial();
    let s = qe_session_new();
    let run = |c: &str, p: serde_json::Value| unsafe {
        let c = CString::new(c).unwrap();
        let p = CString::new(p.to_string()).unwrap();
        qe_session_run(s, c.as_ptr(), p.as_ptr())
    };
    let g = growth(
        || {
            for _ in 0..50 {
                run("text.insert", json!({ "text": "typing some words " }));
                run("edit.undo", json!({}));
            }
            run("select.all", json!({}));
            run("text.backspace", json!({}));
        },
        20,
        200,
    );
    unsafe { qe_session_free(s) };
    report("type+undo", g, 20 * 1024);
}

/// Proves the measurement can fail: leaking every image on purpose must trip the same threshold.
#[test]
fn the_detector_notices_a_deliberate_leak() {
    let _serial = serial();
    let s = qe_session_new();
    unsafe { assert_eq!(qe_session_open(s, sample().as_ptr(), std::ptr::null()), QE_OK) };
    let g = growth(
        || unsafe {
            let img = qe_session_render_page(s, 0, 0.5);
            assert!(!img.is_null());
            std::mem::forget(img); // never freed
        },
        0,
        150,
    );
    unsafe { qe_session_free(s) };
    eprintln!("deliberate leak: grew {g} KiB");
    assert!(g > 40 * 1024, "the leak check would not have noticed a missing qe_image_free ({g} KiB)");
}
