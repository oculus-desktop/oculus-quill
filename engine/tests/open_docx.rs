//! End-to-end through the C ABI: open a real .docx, paginate, rasterise.
use std::ffi::CString;

use quill_engine::*;

fn fixture() -> CString {
    CString::new(format!("{}/tests/fixtures/sample.docx", env!("CARGO_MANIFEST_DIR"))).unwrap()
}

#[test]
fn docx_opens_paginates_and_renders_ink() {
    unsafe {
        let s = qe_session_new();
        assert_eq!(qe_session_open(s, fixture().as_ptr(), std::ptr::null()), QE_OK);
        let pages = qe_session_page_count(s);
        assert!(pages >= 3, "expected a multi-page document, got {pages}");

        let (mut w, mut h) = (0f32, 0f32);
        assert_eq!(qe_session_page_size(s, 0, &mut w, &mut h), QE_OK);
        // US Letter in points.
        assert!((w - 612.0).abs() < 1.0 && (h - 792.0).abs() < 1.0, "page is {w}x{h}");

        let img = qe_session_render_page(s, 0, 1.0);
        assert!(!img.is_null());
        assert_eq!((qe_image_width(img), qe_image_height(img)), (612, 792));
        let px = std::slice::from_raw_parts(qe_image_pixels(img), qe_image_len(img));
        let inked = px.chunks_exact(4).filter(|p| p[0] < 200 || p[1] < 200 || p[2] < 200).count();
        assert!(inked > 1_000, "page looks blank ({inked} dark pixels)");
        qe_image_free(img);
        qe_session_free(s);
    }
}

#[test]
fn garbage_file_is_an_error_not_a_crash() {
    let dir = std::env::temp_dir().join("quill-engine-test");
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("garbage.docx");
    std::fs::write(&path, b"this is not a zip archive").unwrap();
    let c = CString::new(path.to_str().unwrap()).unwrap();
    unsafe {
        let s = qe_session_new();
        assert_ne!(qe_session_open(s, c.as_ptr(), std::ptr::null()), QE_OK);
        assert!(!qe_session_error(s).is_null());
        // Still usable afterwards.
        assert!(qe_session_page_count(s) >= 1);
        qe_session_free(s);
    }
}
