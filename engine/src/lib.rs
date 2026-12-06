//! C ABI for Quill. Opaque handles only; no engine types cross the boundary.
//!
//! Threading: a `QeSession` is not thread-safe. The UI owns it on one thread (the GTK main
//! thread for now). A `QeImage` is plain data and may be read from any thread.
//!
//! Every entry point is wrapped in `catch_unwind`: a panic inside the engine becomes an error
//! code plus a message from `qe_session_error`, never an abort of the host application.

use std::ffi::{c_char, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::Path;

use wordcraft_engine::render::{render_page, RenderOptions};
use wordcraft_engine::{io, Region, Session};

pub const QE_OK: i32 = 0;
/// Bad argument (null pointer, page out of range, path not UTF-8).
pub const QE_EINVAL: i32 = 1;
/// The engine reported an error; see `qe_session_error`.
pub const QE_EENGINE: i32 = 2;
/// The engine panicked; the session is still usable but the operation did not happen.
pub const QE_EPANIC: i32 = 3;

pub struct QeSession {
    session: Session,
    path: Option<String>,
    error: Option<CString>,
}

/// A rendered page: premultiplied RGBA8, row-major, `width * 4` bytes per row.
pub struct QeImage {
    width: u32,
    height: u32,
    pixels: Vec<u8>,
}

fn system_region() -> Region {
    Region::from_locale_vars(|name| std::env::var(name).ok(), || None)
}

fn new_session(doc: wordcraft_engine::doc::Document) -> Session {
    let mut s = Session::new(doc);
    s.system_region = system_region();
    s
}

impl QeSession {
    fn set_error(&mut self, msg: impl Into<Vec<u8>>) {
        let bytes: Vec<u8> = msg.into().into_iter().filter(|b| *b != 0).collect();
        self.error = CString::new(bytes).ok();
    }
}

fn panic_message(p: &Box<dyn std::any::Any + Send>) -> String {
    p.downcast_ref::<&str>()
        .map(|s| (*s).to_owned())
        .or_else(|| p.downcast_ref::<String>().cloned())
        .unwrap_or_else(|| "internal engine error".to_owned())
}

#[no_mangle]
pub extern "C" fn qe_version() -> *const c_char {
    c"0.1.0".as_ptr()
}

/// A new session holding a blank document, or NULL on failure.
#[no_mangle]
pub extern "C" fn qe_session_new() -> *mut QeSession {
    catch_unwind(|| {
        let doc = wordcraft_engine::blank_document(&system_region());
        Box::into_raw(Box::new(QeSession { session: new_session(doc), path: None, error: None }))
    })
    .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// `session` must come from `qe_session_new` and not be used afterwards.
#[no_mangle]
pub unsafe extern "C" fn qe_session_free(session: *mut QeSession) {
    if !session.is_null() {
        // A panic while dropping must not unwind into C.
        let _ = catch_unwind(AssertUnwindSafe(|| drop(Box::from_raw(session))));
    }
}

/// Open `path`, replacing the session's document. Returns a `QE_*` code. On failure the previous
/// document is kept and `qe_session_error` explains.
///
/// # Safety
/// `session` must be valid and `path` a NUL-terminated string.
#[no_mangle]
pub unsafe extern "C" fn qe_session_open(session: *mut QeSession, path: *const c_char) -> i32 {
    let Some(q) = session.as_mut() else { return QE_EINVAL };
    if path.is_null() {
        q.set_error("no path given");
        return QE_EINVAL;
    }
    let Ok(path_str) = CStr::from_ptr(path).to_str() else {
        q.set_error("path is not valid UTF-8");
        return QE_EINVAL;
    };
    q.error = None;
    let result = catch_unwind(AssertUnwindSafe(|| io::open_path_in(Path::new(path_str), None, &system_region())));
    match result {
        Ok(Ok((doc, _encrypted))) => {
            q.session = new_session(doc);
            q.session.path = Some(path_str.into());
            q.path = Some(path_str.to_owned());
            QE_OK
        }
        Ok(Err(e)) => {
            q.set_error(e);
            QE_EENGINE
        }
        Err(p) => {
            q.set_error(panic_message(&p));
            QE_EPANIC
        }
    }
}

/// The last error message, or NULL. Owned by the session; valid until the next call on it.
///
/// # Safety
/// `session` must be valid.
#[no_mangle]
pub unsafe extern "C" fn qe_session_error(session: *const QeSession) -> *const c_char {
    session.as_ref().and_then(|q| q.error.as_deref()).map_or(std::ptr::null(), CStr::as_ptr)
}

/// The path of the open document as given to `qe_session_open`, or NULL. Free with `qe_string_free`.
///
/// # Safety
/// `session` must be valid.
#[no_mangle]
pub unsafe extern "C" fn qe_session_path(session: *const QeSession) -> *mut c_char {
    match session.as_ref().and_then(|q| q.path.as_deref()) {
        Some(p) => CString::new(p).map(CString::into_raw).unwrap_or(std::ptr::null_mut()),
        None => std::ptr::null_mut(),
    }
}

/// Number of pages after layout, or -1 on error.
///
/// # Safety
/// `session` must be valid.
#[no_mangle]
pub unsafe extern "C" fn qe_session_page_count(session: *mut QeSession) -> i32 {
    let Some(q) = session.as_mut() else { return -1 };
    match catch_unwind(AssertUnwindSafe(|| q.session.layout().pages.len())) {
        Ok(n) => i32::try_from(n).unwrap_or(i32::MAX),
        Err(p) => {
            q.set_error(panic_message(&p));
            -1
        }
    }
}

/// Page size in points (1/72 in). Returns a `QE_*` code.
///
/// # Safety
/// `session` must be valid; `w` and `h` writable.
#[no_mangle]
pub unsafe extern "C" fn qe_session_page_size(session: *mut QeSession, page: i32, w: *mut f32, h: *mut f32) -> i32 {
    let (Some(q), false, false, Ok(idx)) = (session.as_mut(), w.is_null(), h.is_null(), usize::try_from(page)) else {
        return QE_EINVAL;
    };
    match catch_unwind(AssertUnwindSafe(|| q.session.layout().pages.get(idx).map(|p| (p.w, p.h)))) {
        Ok(Some((pw, ph))) => {
            *w = pw;
            *h = ph;
            QE_OK
        }
        Ok(None) => QE_EINVAL,
        Err(p) => {
            q.set_error(panic_message(&p));
            QE_EPANIC
        }
    }
}

/// Render page `page` (0-based) at `scale` device pixels per point. NULL on error. Free with
/// `qe_image_free`.
///
/// # Safety
/// `session` must be valid.
#[no_mangle]
pub unsafe extern "C" fn qe_session_render_page(session: *mut QeSession, page: i32, scale: f32) -> *mut QeImage {
    let (Some(q), Ok(idx)) = (session.as_mut(), usize::try_from(page)) else { return std::ptr::null_mut() };
    let r = catch_unwind(AssertUnwindSafe(|| {
        let layout = q.session.layout();
        let pg = layout.pages.get(idx)?;
        let img = render_page(&q.session.doc, pg, scale.clamp(0.1, 8.0), &RenderOptions::default());
        Some(QeImage { width: img.width, height: img.height, pixels: img.pixels })
    }));
    match r {
        Ok(Some(img)) => Box::into_raw(Box::new(img)),
        Ok(None) => {
            q.set_error("no such page");
            std::ptr::null_mut()
        }
        Err(p) => {
            q.set_error(panic_message(&p));
            std::ptr::null_mut()
        }
    }
}

/// # Safety
/// `image` must be valid or NULL.
#[no_mangle]
pub unsafe extern "C" fn qe_image_width(image: *const QeImage) -> u32 {
    image.as_ref().map_or(0, |i| i.width)
}

/// # Safety
/// `image` must be valid or NULL.
#[no_mangle]
pub unsafe extern "C" fn qe_image_height(image: *const QeImage) -> u32 {
    image.as_ref().map_or(0, |i| i.height)
}

/// Bytes per row.
///
/// # Safety
/// `image` must be valid or NULL.
#[no_mangle]
pub unsafe extern "C" fn qe_image_stride(image: *const QeImage) -> usize {
    image.as_ref().map_or(0, |i| i.width as usize * 4)
}

/// Premultiplied RGBA8 pixels, `stride * height` bytes, valid until `qe_image_free`.
///
/// # Safety
/// `image` must be valid or NULL.
#[no_mangle]
pub unsafe extern "C" fn qe_image_pixels(image: *const QeImage) -> *const u8 {
    image.as_ref().map_or(std::ptr::null(), |i| i.pixels.as_ptr())
}

/// Total byte length of `qe_image_pixels`.
///
/// # Safety
/// `image` must be valid or NULL.
#[no_mangle]
pub unsafe extern "C" fn qe_image_len(image: *const QeImage) -> usize {
    image.as_ref().map_or(0, |i| i.pixels.len())
}

/// # Safety
/// `image` must come from `qe_session_render_page` and not be used afterwards.
#[no_mangle]
pub unsafe extern "C" fn qe_image_free(image: *mut QeImage) {
    if !image.is_null() {
        drop(Box::from_raw(image));
    }
}

/// # Safety
/// `s` must come from this library.
#[no_mangle]
pub unsafe extern "C" fn qe_string_free(s: *mut c_char) {
    if !s.is_null() {
        drop(CString::from_raw(s));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn blank_session_has_a_renderable_page() {
        unsafe {
            let s = qe_session_new();
            assert!(!s.is_null());
            assert!(qe_session_page_count(s) >= 1);
            let (mut w, mut h) = (0f32, 0f32);
            assert_eq!(qe_session_page_size(s, 0, &mut w, &mut h), QE_OK);
            assert!(w > 100.0 && h > 100.0);
            let img = qe_session_render_page(s, 0, 1.0);
            assert!(!img.is_null());
            assert_eq!(qe_image_len(img), qe_image_stride(img) * qe_image_height(img) as usize);
            qe_image_free(img);
            qe_session_free(s);
        }
    }

    #[test]
    fn missing_file_reports_an_error_and_keeps_the_session() {
        unsafe {
            let s = qe_session_new();
            assert_eq!(qe_session_open(s, c"/nonexistent/nope.docx".as_ptr()), QE_EENGINE);
            assert!(!qe_session_error(s).is_null());
            assert!(qe_session_page_count(s) >= 1);
            qe_session_free(s);
        }
    }

    #[test]
    fn bad_page_is_rejected() {
        unsafe {
            let s = qe_session_new();
            assert!(qe_session_render_page(s, 9999, 1.0).is_null());
            assert!(qe_session_render_page(s, -1, 1.0).is_null());
            qe_session_free(s);
        }
    }
}
