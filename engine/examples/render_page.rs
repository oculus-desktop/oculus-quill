//! Developer tool: render one page of a document to a PNG through the same C ABI the UI uses.
//!   cargo run --release --example render_page -- doc.docx out.png [page] [scale]
use std::ffi::CString;

use quill_engine::*;

fn main() {
    let a: Vec<String> = std::env::args().collect();
    if a.len() < 3 {
        eprintln!("usage: render_page <doc> <out.png> [page=0] [scale=1.5]");
        std::process::exit(2);
    }
    let page: i32 = a.get(3).and_then(|s| s.parse().ok()).unwrap_or(0);
    let scale: f32 = a.get(4).and_then(|s| s.parse().ok()).unwrap_or(1.5);
    unsafe {
        let s = qe_session_new();
        let path = CString::new(a[1].as_str()).unwrap();
        if qe_session_open(s, path.as_ptr(), std::ptr::null()) != QE_OK {
            let e = qe_session_error(s);
            eprintln!("open failed: {}", if e.is_null() { "?".into() } else { std::ffi::CStr::from_ptr(e).to_string_lossy().into_owned() });
            std::process::exit(1);
        }
        println!("pages: {}", qe_session_page_count(s));
        let img = qe_session_render_page(s, page, scale);
        if img.is_null() {
            eprintln!("render failed");
            std::process::exit(1);
        }
        let (w, h) = (qe_image_width(img), qe_image_height(img));
        let px = std::slice::from_raw_parts(qe_image_pixels(img), qe_image_len(img));
        // Premultiplied RGBA8 -> PNG via a minimal uncompressed writer to avoid extra deps.
        std::fs::write(&a[2], png(w, h, px)).unwrap();
        println!("wrote {} ({}x{})", a[2], w, h);
        qe_image_free(img);
        qe_session_free(s);
    }
}

fn png(w: u32, h: u32, rgba: &[u8]) -> Vec<u8> {
    fn crc(data: &[u8]) -> u32 {
        let mut c = !0u32;
        for &b in data {
            c ^= b as u32;
            for _ in 0..8 {
                c = if c & 1 != 0 { 0xEDB8_8320 ^ (c >> 1) } else { c >> 1 };
            }
        }
        !c
    }
    fn chunk(out: &mut Vec<u8>, ty: &[u8; 4], data: &[u8]) {
        out.extend((data.len() as u32).to_be_bytes());
        let mut body = ty.to_vec();
        body.extend(data);
        out.extend(&body);
        out.extend(crc(&body).to_be_bytes());
    }
    let mut raw = Vec::with_capacity((w as usize * 4 + 1) * h as usize);
    for row in rgba.chunks(w as usize * 4) {
        raw.push(0);
        raw.extend(row);
    }
    // zlib stored blocks
    let mut z = vec![0x78, 0x01];
    let mut chunks = raw.chunks(65535).peekable();
    while let Some(c) = chunks.next() {
        z.push(u8::from(chunks.peek().is_none()));
        z.extend((c.len() as u16).to_le_bytes());
        z.extend((!(c.len() as u16)).to_le_bytes());
        z.extend(c);
    }
    let (mut a, mut b) = (1u32, 0u32);
    for &x in &raw {
        a = (a + x as u32) % 65521;
        b = (b + a) % 65521;
    }
    z.extend(((b << 16) | a).to_be_bytes());
    let mut out = vec![0x89, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A];
    let mut ihdr = Vec::new();
    ihdr.extend(w.to_be_bytes());
    ihdr.extend(h.to_be_bytes());
    ihdr.extend([8, 6, 0, 0, 0]);
    chunk(&mut out, b"IHDR", &ihdr);
    chunk(&mut out, b"IDAT", &z);
    chunk(&mut out, b"IEND", &[]);
    out
}
