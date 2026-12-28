//! C ABI for Quill. Opaque handles only; no engine types cross the boundary.
//!
//! Threading: a `QeSession` is not thread-safe. The UI owns it on one thread (the GTK main
//! thread for now). A `QeImage` is plain data and may be read from any thread.
//!
//! Every entry point is wrapped in `catch_unwind`: a panic inside the engine becomes an error
//! code plus a message from `qe_session_error`, never an abort of the host application.

mod cloud_save;

use std::ffi::{c_char, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::Path;

use oculus_craft_ffi::ffi::{panic_message, Slot};
use serde_json::{json, Value};
use kurbo::Affine;
use wordcraft_engine::render::{render_page, render_region, RenderOptions};

/// The longest side of a tile the engine will draw in one call.
const MAX_TILE_SIDE: i32 = 2048;
use wordcraft_engine::{io, Region, Session};

pub const QE_OK: i32 = 0;
/// Bad argument (null pointer, page out of range, path not UTF-8).
pub const QE_EINVAL: i32 = 1;
/// The engine reported an error; see `qe_session_error`.
pub const QE_EENGINE: i32 = 2;
/// The engine panicked; the session is still usable but the operation did not happen.
pub const QE_EPANIC: i32 = 3;
/// The file is password-protected and the password was missing or wrong.
pub const QE_EPASSWORD: i32 = 4;

pub struct QeSession {
    session: Session,
    path: Option<String>,
    /// Where the caret last was in the body, to go back to from a footnote or a text box.
    body_return: Option<wordcraft_engine::Selection>,
    /// The last error, and the JSON result of the last successful `qe_session_run`.
    slot: Slot,
}

oculus_craft_ffi::handle_exports!(QeSession, free: qe_session_free, error: qe_session_error, result: qe_session_result, string_free: qe_string_free);

/// A rendered page: premultiplied RGBA8, see `oculus_craft_ffi::image`.
pub type QeImage = oculus_craft_ffi::image::Image;

oculus_craft_ffi::image_exports!(QeImage, width: qe_image_width, height: qe_image_height, stride: qe_image_stride,
    pixels: qe_image_pixels, len: qe_image_len, revision: qe_image_revision, free: qe_image_free);

fn system_region() -> Region {
    Region::from_locale_vars(|name| std::env::var(name).ok(), || None)
}

/// Where the person's custom dictionary lives; set by the host through `quill.setUserDictionary`
/// and applied to every session, so words added with Add to Dictionary persist.
static USER_DICTIONARY: std::sync::Mutex<Option<std::path::PathBuf>> = std::sync::Mutex::new(None);

fn new_session(doc: wordcraft_engine::doc::Document) -> Session {
    let mut s = Session::new(doc);
    s.system_region = system_region();
    s.user_dict_path = USER_DICTIONARY.lock().ok().and_then(|g| g.clone());
    // WordCraft 0.21: Set As Default keeps its formatting in Normal.dotx; the session needs a place for it.
    // Under Flatpak XDG_CONFIG_HOME is private to Quill, so this is per-app.
    if let Some(dir) = normal_template_dir() {
        s.normal_store = Some(wordcraft_engine::normal_template::FileStore::in_dir(&dir));
    }
    s
}

fn normal_template_dir() -> Option<std::path::PathBuf> {
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(std::path::PathBuf::from)
        .filter(|p| p.is_absolute())
        .or_else(|| std::env::var_os("HOME").map(|h| std::path::Path::new(&h).join(".config")))?;
    Some(base.join("quill"))
}

/// A session on a new blank document: the Normal template on the region's paper.
fn new_blank_session() -> Session {
    // `normal_document` needs a session (region, saved language, template store), so borrow one.
    let mut probe = new_session(wordcraft_engine::doc::Document::new());
    let doc = probe.normal_document();
    new_session(doc)
}

impl QeSession {
    fn set_error(&mut self, msg: impl Into<Vec<u8>>) {
        self.slot.fail(msg);
    }
}

#[no_mangle]
pub extern "C" fn qe_version() -> *const c_char {
    c"0.1.0".as_ptr()
}

/// A new session holding a blank document, or NULL on failure.
#[no_mangle]
pub extern "C" fn qe_session_new() -> *mut QeSession {
    catch_unwind(|| {
        // The Normal template and region paper come from the session itself (0.21: `blank_document` is private).
        let session = new_blank_session();
        Box::into_raw(Box::new(QeSession { session, path: None, body_return: None, slot: Slot::default() }))
    })
    .unwrap_or(std::ptr::null_mut())
}

/// Open `path`, replacing the session's document. `password` is NULL, or what a password-protected
/// document opens with; the document is then saved with it again. Returns a `QE_*` code. On failure
/// the previous document is kept and `qe_session_error` explains; `QE_EPASSWORD` means the file is
/// protected and no password, or a wrong one, was given.
///
/// # Safety
/// `session` must be valid, `path` a NUL-terminated string and `password` NULL or one.
#[no_mangle]
pub unsafe extern "C" fn qe_session_open(session: *mut QeSession, path: *const c_char, password: *const c_char) -> i32 {
    let Some(q) = session.as_mut() else { return QE_EINVAL };
    if path.is_null() {
        q.set_error("no path given");
        return QE_EINVAL;
    }
    let Ok(path_str) = CStr::from_ptr(path).to_str() else {
        q.set_error("path is not valid UTF-8");
        return QE_EINVAL;
    };
    let password = if password.is_null() {
        None
    } else {
        let Ok(p) = CStr::from_ptr(password).to_str() else {
            q.set_error("password is not valid UTF-8");
            return QE_EINVAL;
        };
        Some(p)
    };
    q.slot.clear_error();
    let result = catch_unwind(AssertUnwindSafe(|| io::open_path_in(Path::new(path_str), password, &system_region())));
    match result {
        Ok(Ok((doc, encrypted))) => {
            q.session = new_session(doc);
            // Like Word, a document opened with a password is saved with it again.
            q.session.password = password.filter(|_| encrypted).map(io::Password::new);
            q.session.path = Some(path_str.into());
            q.path = Some(path_str.to_owned());
            q.body_return = None;
            QE_OK
        }
        Ok(Err(e)) => {
            let code = if io::needs_password(&e) || io::wrong_password(&e) { QE_EPASSWORD } else { QE_EENGINE };
            q.set_error(e);
            code
        }
        Err(p) => {
            q.set_error(panic_message(&p));
            QE_EPANIC
        }
    }
}

/// Replaces the session's document with a new untitled one. `template` is NULL or "blank" for an
/// empty document, or one of "sample", "letter", "resume", "report". The path is cleared, so the
/// document must be saved with a name before `file.save` works.
///
/// # Safety
/// `session` must be valid and `template` NULL or a NUL-terminated string.
#[no_mangle]
pub unsafe extern "C" fn qe_session_new_document(session: *mut QeSession, template: *const c_char) -> i32 {
    let Some(q) = session.as_mut() else { return QE_EINVAL };
    let name = if template.is_null() {
        "blank"
    } else {
        match CStr::from_ptr(template).to_str() {
            Ok(n) => n,
            Err(_) => {
                q.set_error("template is not valid UTF-8");
                return QE_EINVAL;
            }
        }
    };
    q.slot.clear_error();
    let result = catch_unwind(AssertUnwindSafe(|| match name {
        "blank" | "" => Some({ let mut p = new_session(wordcraft_engine::doc::Document::new()); p.normal_document() }),
        "sample" => Some(wordcraft_engine::sample::sample_document()),
        "letter" => Some(wordcraft_engine::sample::letter()),
        "resume" => Some(wordcraft_engine::sample::resume()),
        "report" => Some(wordcraft_engine::sample::report()),
        _ => None,
    }));
    match result {
        Ok(Some(doc)) => {
            q.session = new_session(doc);
            q.path = None;
            q.body_return = None;
            QE_OK
        }
        Ok(None) => {
            q.set_error(format!("unknown template: {name}"));
            QE_EINVAL
        }
        Err(p) => {
            q.set_error(panic_message(&p));
            QE_EPANIC
        }
    }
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

/// What the page is drawn with: paragraph marks when shown, and the body greyed while a header or
/// footer is being edited, as in Word.
fn render_options(s: &Session) -> RenderOptions {
    let mut options = RenderOptions::default();
    options.display.marks = s.view.marks;
    options.display.dim_body = s.in_header_footer();
    options
}

/// The kind of story the caret is in, when it is not the body.
fn story_kind(s: &Session) -> Option<&'static str> {
    use wordcraft_engine::doc::{PartKind, StoryRef};
    let StoryRef::Part(id) = s.sel.focus.story else { return None };
    Some(match s.doc.parts.get(&id)?.kind {
        PartKind::Header => "header",
        PartKind::Footer => "footer",
        PartKind::Footnote => "footnote",
        PartKind::Endnote => "endnote",
        PartKind::Comment => "comment",
        PartKind::TextBox => "textbox",
    })
}

/// A press on a page puts the caret in whatever story is there: the body, a footnote or a text box.
/// A double press in the top or bottom margin edits that page's header or footer, and a press
/// between the margins leaves it again.
fn click(q: &mut QeSession, page: usize, x: f32, y: f32, extend: bool, double: bool) -> Result<Value, wordcraft_engine::CmdError> {
    use wordcraft_engine::doc::StoryRef;
    let s = &mut q.session;
    let layout = s.layout();
    let section = s.run("layout.section", &json!({})).unwrap_or(Value::Null);
    let margin = |key: &str| section[key].as_f64().unwrap_or(72.0) as f32;
    let height = layout.pages.get(page).map_or(0.0, |p| p.h);
    let (in_top, in_bottom) = (y < margin("marginTop"), y > height - margin("marginBottom"));
    let under = layout.story_at(page, x, y).unwrap_or(StoryRef::Body);
    let at = json!({"page": page, "x": x, "y": y, "extend": extend});

    if !extend && s.in_header_footer() && !in_top && !in_bottom {
        s.run("insert.closeHeader", &json!({}))?;
    } else if !extend && double && !s.in_header_footer() && (in_top || in_bottom) && under == StoryRef::Body {
        let command = if in_top { "insert.editHeader" } else { "insert.editFooter" };
        s.run(command, &json!({"page": page}))?;
    }
    let mut at = at;
    // Shift-click extends where the caret is; a plain press goes to the story under it.
    if !extend && !s.in_header_footer() {
        at["story"] = serde_json::to_value(under).unwrap_or(Value::Null);
    }
    s.run("caret.set", &at)
}

fn table_info(s: &Session) -> Option<Value> {
    let focus = &s.sel.focus;
    let (path, _, _) = focus.path.cell()?;
    let table = s.doc.table(focus.story, &path)?;
    let look = &table.props.look;
    Some(json!({
        "style": table.props.style,
        "repeatHeader": table.rows.first().is_some_and(|row| row.props.header),
        "look": {
            "headerRow": look.header_row,
            "totalRow": look.total_row,
            "bandedRows": look.banded_rows,
            "firstColumn": look.first_column,
            "lastColumn": look.last_column,
            "bandedColumns": look.banded_columns,
        },
    }))
}

/// The selected picture's crop (left, top, right, bottom) and display size in points.
fn selected_picture(s: &Session) -> Option<([f32; 4], f32, f32)> {
    match wordcraft_engine::cmd::objects::selected(s) {
        Some((_, wordcraft_engine::doc::para::InlineObject::Image { crop, w, h, .. })) => Some((crop, w, h)),
        _ => None,
    }
}

/// Cropping cuts the picture down, as in Word. The engine alone would stretch what is left over the
/// old size, so give it the size that keeps the scale.
fn cropped_size(s: &Session, mut params: Value) -> Value {
    let Some((old, w, h)) = selected_picture(s) else { return params };
    let Some(map) = params.as_object_mut() else { return params };
    let side = |key: &str| map.get(key).and_then(Value::as_f64).unwrap_or(0.0) as f32;
    let (width, height) = (1.0 - side("left") - side("right"), 1.0 - side("top") - side("bottom"));
    let (width, height) = (w * width.max(0.05) / (1.0 - old[0] - old[2]).max(0.05), h * height.max(0.05) / (1.0 - old[1] - old[3]).max(0.05));
    map.entry("width").or_insert(json!(width));
    map.entry("height").or_insert(json!(height));
    params
}

fn select_inserted(s: &mut Session, result: &Value) {
    // One taken into a drawing canvas is not a character of the text
    if result.get("media").is_none() || result.get("canvasMember").is_some() || !s.sel.is_collapsed() {
        return;
    }
    let end = s.sel.focus.clone();
    let Some(off) = end.off.checked_sub(wordcraft_engine::doc::para::OBJ.len_utf8()) else { return };
    let start = wordcraft_engine::doc::Pos { off, ..end.clone() };
    if s.doc.para_at(&start).and_then(|p| p.object_at(off)).is_some_and(|o| o.is_drawing()) {
        s.set_selection(wordcraft_engine::Selection { anchor: start, focus: end });
    }
}

fn word_counts(s: &mut Session) -> Result<Value, wordcraft_engine::CmdError> {
    let selected = if s.sel.is_collapsed() { None } else { Some(s.run("review.wordCount", &json!({}))?["words"].clone()) };
    let sel = s.sel.clone();
    s.sel = wordcraft_engine::Selection::caret(sel.focus.clone());
    let total = s.run("review.wordCount", &json!({}));
    s.sel = sel;
    Ok(json!({ "words": total?["words"].clone(), "selected": selected }))
}

/// Escape: back to the body from a header, footer, footnote or text box.
fn leave_story(q: &mut QeSession) -> Result<Value, wordcraft_engine::CmdError> {
    use wordcraft_engine::doc::StoryRef;
    let s = &mut q.session;
    if s.in_header_footer() {
        return s.run("insert.closeHeader", &json!({}));
    }
    if s.sel.focus.story != StoryRef::Body {
        let back = q.body_return.clone().filter(|sel| s.doc.para_at(&sel.focus).is_some());
        s.sel = back.unwrap_or_else(|| wordcraft_engine::Selection::caret(s.doc.start_of(StoryRef::Body)));
    }
    Ok(json!({}))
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
        let img = render_page(&q.session.doc, pg, scale.clamp(0.1, 8.0), &render_options(&q.session));
        Some(QeImage { width: img.width, height: img.height, pixels: img.pixels, revision: q.session.rev() })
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

/// Render a `w` x `h` pixel tile of page `page` whose top-left corner is pixel (`x`, `y`) of the page
/// rendered at `scale` device pixels per point, so a zoomed-in page is drawn only where it is seen.
/// The tile is clamped to 2048 pixels a side. NULL on error. Free with `qe_image_free`.
///
/// # Safety
/// `session` must be valid.
#[no_mangle]
pub unsafe extern "C" fn qe_session_render_tile(
    session: *mut QeSession,
    page: i32,
    scale: f32,
    x: i32,
    y: i32,
    w: i32,
    h: i32,
) -> *mut QeImage {
    let (Some(q), Ok(idx)) = (session.as_mut(), usize::try_from(page)) else { return std::ptr::null_mut() };
    if w <= 0 || h <= 0 {
        q.set_error("empty tile");
        return std::ptr::null_mut();
    }
    let r = catch_unwind(AssertUnwindSafe(|| {
        let layout = q.session.layout();
        let pg = layout.pages.get(idx)?;
        let scale = scale.clamp(0.1, 16.0) as f64;
        let view = Affine::translate((-(x as f64), -(y as f64))) * Affine::scale(scale);
        let img = render_region(
            &q.session.doc,
            pg,
            w.clamp(1, MAX_TILE_SIDE) as u32,
            h.clamp(1, MAX_TILE_SIDE) as u32,
            view,
            &render_options(&q.session),
        );
        Some(QeImage { width: img.width, height: img.height, pixels: img.pixels, revision: q.session.rev() })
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

/// Run an engine command (`text.insert`, `caret.set`, `format.bold`, `edit.undo`, ...) with JSON
/// parameters (NULL means `{}`). Returns a `QE_*` code. On success the command's JSON result is
/// available from `qe_session_result`; on failure the message is in `qe_session_error`.
///
/// # Safety
/// `session` must be valid; `command` and `params` NUL-terminated strings (`params` may be NULL).
#[no_mangle]
pub unsafe extern "C" fn qe_session_run(session: *mut QeSession, command: *const c_char, params: *const c_char) -> i32 {
    let Some(q) = session.as_mut() else { return QE_EINVAL };
    q.slot.clear();
    if command.is_null() {
        q.set_error("no command given");
        return QE_EINVAL;
    }
    let Ok(command) = CStr::from_ptr(command).to_str() else {
        q.set_error("command is not valid UTF-8");
        return QE_EINVAL;
    };
    let params: Value = if params.is_null() {
        json!({})
    } else {
        match CStr::from_ptr(params).to_str().ok().and_then(|p| serde_json::from_str(p).ok()) {
            Some(v) => v,
            None => {
                q.set_error("parameters are not valid JSON");
                return QE_EINVAL;
            }
        }
    };

    // Quill's own command: move the caret to a top-level body block (a heading from `link.targets`).
    // `edit.goto` counts every paragraph, table cells included, so the block index is translated.
    let goto_block = (command == "quill.gotoBlock").then(|| params.get("block").and_then(Value::as_u64)).flatten();
    if command == "quill.setUserDictionary" {
        let Some(path) = params.get("path").and_then(Value::as_str).map(std::path::PathBuf::from) else {
            q.set_error("setUserDictionary needs a path");
            return QE_EINVAL;
        };
        if let Some(dir) = path.parent() {
            let _ = std::fs::create_dir_all(dir);
        }
        if path.exists() {
            let _ = wordcraft_engine::custom_dict::load_custom_dictionary(&path);
        }
        if let Ok(mut g) = USER_DICTIONARY.lock() {
            *g = Some(path.clone());
        }
        q.session.user_dict_path = Some(path);
        q.slot.succeed(&json!({}));
        return QE_OK;
    }
    // The table at the caret: its style, which parts the style sets apart, and whether its first row repeats.
    if command == "quill.tableInfo" {
        let result = catch_unwind(AssertUnwindSafe(|| table_info(&q.session)));
        return match result {
            Ok(Some(value)) => {
                q.slot.succeed(&value);
                QE_OK
            }
            Ok(None) => {
                q.set_error("the caret is not in a table");
                QE_EINVAL
            }
            Err(p) => {
                q.set_error(panic_message(&p));
                QE_EPANIC
            }
        };
    }
    // How much is already cut off each side of the selected picture.
    if command == "quill.pictureCrop" {
        return match selected_picture(&q.session) {
            Some((crop, _, _)) => {
                q.slot.succeed(&json!({ "left": crop[0], "top": crop[1], "right": crop[2], "bottom": crop[3] }));
                QE_OK
            }
            None => {
                q.set_error("no picture is selected");
                QE_EINVAL
            }
        };
    }
    if command == "quill.selectObjectAt" {
        let page = params.get("page").and_then(Value::as_u64).unwrap_or(0) as usize;
        let x = params.get("x").and_then(Value::as_f64).unwrap_or(0.0);
        let y = params.get("y").and_then(Value::as_f64).unwrap_or(0.0);
        let result = catch_unwind(AssertUnwindSafe(|| select_object_at(&mut q.session, page, x, y)));
        return match result {
            Ok(hit) => {
                q.slot.succeed(&json!({ "object": hit }));
                QE_OK
            }
            Err(p) => {
                q.set_error(panic_message(&p));
                QE_EPANIC
            }
        };
    }
    // The words in the document and in the selection, for the status bar. `review.wordCount` counts
    // only the selection when there is one, so the document is counted with the selection put aside.
    if command == "quill.wordCount" {
        let result = catch_unwind(AssertUnwindSafe(|| word_counts(&mut q.session)));
        return match result {
            Ok(Ok(value)) => {
                q.slot.succeed(&value);
                QE_OK
            }
            Ok(Err(e)) => {
                q.set_error(e.to_string());
                QE_EENGINE
            }
            Err(p) => {
                q.set_error(panic_message(&p));
                QE_EPANIC
            }
        };
    }
    // Web, Draft and Outline lay the text out to the window: its width in points.
    if command == "view.quillWidth" {
        let width = params.get("width").and_then(Value::as_f64).unwrap_or(0.0) as f32;
        if width.is_finite() && width >= 144.0 {
            q.session.view.web_width = width;
            q.session.view.fit_width = Some(width);
        }
        q.slot.succeed(&json!({}));
        return QE_OK;
    }
    // Quill's own commands for moving between the body and the other stories.
    if command == "quill.click" || command == "quill.leaveStory" {
        let number = |key: &str| params.get(key).and_then(Value::as_f64).unwrap_or(0.0);
        let flag = |key: &str| params.get(key).and_then(Value::as_bool).unwrap_or(false);
        let result = catch_unwind(AssertUnwindSafe(|| match command {
            "quill.click" => click(q, number("page") as usize, number("x") as f32, number("y") as f32, flag("extend"), flag("double")),
            _ => leave_story(q),
        }));
        return match result {
            Ok(Ok(value)) => {
                q.slot.succeed(&value);
                QE_OK
            }
            Ok(Err(e)) => {
                q.set_error(e.to_string());
                QE_EENGINE
            }
            Err(p) => {
                q.set_error(panic_message(&p));
                QE_EPANIC
            }
        };
    }
    // Quill's own command: the keyboard's way to select an object, there being no pointer to press on it.
    if command == "quill.selectNextObject" {
        let backward = params.get("backward").and_then(Value::as_bool).unwrap_or(false);
        let result = catch_unwind(AssertUnwindSafe(|| select_next_object(&mut q.session, backward)));
        return match result {
            Ok(hit) => {
                q.slot.succeed(&json!({ "object": hit }));
                QE_OK
            }
            Err(p) => {
                q.set_error(panic_message(&p));
                QE_EPANIC
            }
        };
    }
    let (command, params) = match goto_block {
        Some(block) => {
            let n = q
                .session
                .doc
                .para_paths(wordcraft_engine::doc::StoryRef::Body)
                .iter()
                .position(|p| p.0.len() == 1 && p.0[0] as u64 == block)
                .map_or(1, |i| i + 1);
            ("edit.goto", json!({ "paragraph": n }))
        }
        None => (command, params),
    };
    let params = if command == "picture.crop" { cropped_size(&q.session, params) } else { params };

    if q.session.sel.focus.story == wordcraft_engine::doc::StoryRef::Body {
        q.body_return = Some(q.session.sel.clone());
    }
    match catch_unwind(AssertUnwindSafe(|| cloud_save::run(&mut q.session, command, &params))) {
        Ok(Ok(value)) => {
            // A new note takes the caret with it; the way back is just after its reference mark.
            if matches!(command, "references.footnote" | "references.endnote") {
                if let Some(back) = q.body_return.take() {
                    let mut at = back.ordered().0.clone();
                    at.off += wordcraft_engine::doc::para::OBJ.len_utf8();
                    q.body_return = Some(wordcraft_engine::Selection::caret(at));
                }
            }
            // The engine leaves the caret after what it inserted, for scripts. A person's picture or
            // icon arrives selected, ready to be sized.
            if matches!(command, "insert.picture" | "insert.icon") {
                select_inserted(&mut q.session, &value);
            }
            q.slot.succeed(&value);
            QE_OK
        }
        Ok(Err(e)) => {
            q.set_error(e.to_string());
            QE_EENGINE
        }
        Err(p) => {
            q.set_error(panic_message(&p));
            QE_EPANIC
        }
    }
}

/// Snapshot of what the UI needs after a command: revision, dirty flag, undo/redo availability,
/// caret and selection geometry (page, then points from the page's top-left) and the formatting at
/// the caret. A newly allocated JSON string for `qe_string_free`, or NULL on failure.
///
/// # Safety
/// `session` must be valid.
#[no_mangle]
pub unsafe extern "C" fn qe_session_state(session: *mut QeSession) -> *mut c_char {
    let Some(q) = session.as_mut() else { return std::ptr::null_mut() };
    match catch_unwind(AssertUnwindSafe(|| state_json(&mut q.session))) {
        Ok(v) => CString::new(v.to_string()).map(CString::into_raw).unwrap_or(std::ptr::null_mut()),
        Err(p) => {
            q.set_error(panic_message(&p));
            std::ptr::null_mut()
        }
    }
}

/// Selects the object (picture, shape, text box, chart…) a press at a point on a page grabs,
/// inline or floating. Returns whether there was one; a miss leaves the selection alone.
fn select_object_at(s: &mut Session, page: usize, x: f64, y: f64) -> bool {
    let layout = s.layout();
    let Some(hit) = layout.object_at(page, x as f32, y as f32, 4.0) else { return false };
    let pos = hit.pos();
    let end = wordcraft_engine::doc::Pos { off: pos.off + wordcraft_engine::doc::para::OBJ.len_utf8(), ..pos.clone() };
    s.page_hint = hit.page;
    s.sel = wordcraft_engine::Selection { anchor: pos, focus: end };
    true
}

/// Selects the object after (or before) the selection, in document order, wrapping at the ends.
/// Returns false when the body has none.
fn select_next_object(s: &mut Session, backward: bool) -> bool {
    use wordcraft_engine::doc::para::OBJ;
    use wordcraft_engine::doc::{Pos, StoryRef};
    let layout = s.layout();
    let mut found = Vec::new();
    for path in s.doc.para_paths(StoryRef::Body) {
        let pos = Pos::new(StoryRef::Body, path, 0);
        let Some(para) = s.doc.para_at(&pos) else { continue };
        for (off, _) in para.text.match_indices(OBJ) {
            let at = Pos { off, ..pos.clone() };
            // Only what is drawn: bookmarks, comment marks and fields are not objects to select.
            if let Some(hit) = layout.object(&at, s.page_hint) {
                found.push((at, hit.page));
            }
        }
    }
    let selected = !s.sel.is_collapsed();
    let (start, _) = s.sel.ordered();
    let key = |p: &Pos| (p.path.clone(), p.off);
    let here = key(&start);
    let next = if backward {
        found.iter().rev().find(|(p, _)| key(p) < here).or_else(|| found.last())
    } else {
        found.iter().find(|(p, _)| key(p) > here || (!selected && key(p) == here)).or_else(|| found.first())
    };
    let Some((pos, page)) = next else { return false };
    let end = Pos { off: pos.off + OBJ.len_utf8(), ..pos.clone() };
    s.page_hint = *page;
    s.sel = wordcraft_engine::Selection { anchor: pos.clone(), focus: end };
    true
}

fn state_json(s: &mut Session) -> Value {
    let layout = s.layout();
    let hint = s.page_hint;
    let caret = layout.caret_on(&s.sel.focus, hint).map(|c| json!({"page": c.page, "x": c.x, "y": c.top, "h": c.height, "w": c.width}));

    let collapsed = s.sel.is_collapsed();
    let selection: Vec<Value> = if collapsed {
        Vec::new()
    } else {
        let (a, b) = s.sel.ordered();
        layout.selection_rects(&s.doc, &a, &b, hint).into_iter().map(|(page, r)| json!({"page": page, "x": r.x, "y": r.y, "w": r.w, "h": r.h})).collect()
    };

    // The formatting of the selection (or at the caret), as the engine's own toolbar reads it:
    // `bold` etc. are true only when every selected character has them, `size`/`font` null when mixed.
    let id = s.document_id();
    let fmt = s.run("format.state", &json!({})).unwrap_or(Value::Null);
    let format = json!({
        "color": fmt["color"],
        "highlight": fmt["highlight"],
        "subscript": fmt["subscript"].as_bool().unwrap_or(false),
        "superscript": fmt["superscript"].as_bool().unwrap_or(false),
        "style": fmt["style"],
        "style_name": fmt["styleName"],
        "lang": fmt["lang"],
        "bold": fmt["bold"].as_bool().unwrap_or(false),
        "italic": fmt["italic"].as_bool().unwrap_or(false),
        "underline": fmt["underline"].as_bool().unwrap_or(false),
        "strike": fmt["strike"].as_bool().unwrap_or(false),
        "size": fmt["size"],
        "font": fmt["font"],
    });
    let paragraph = paragraph_state(s);
    // The section at the caret, for the ruler: page width, margins and the default tab interval.
    let section = s.run("layout.section", &json!({})).map_or(Value::Null, |v| {
        json!({
            "page_w": v["pageW"], "margin_left": v["marginLeft"], "margin_right": v["marginRight"],
            "default_tab": s.doc.settings.default_tab,
        })
    });
    let in_table = s.sel.focus.path.0.len() > 1;
    // The paragraph at the caret, for assistive technology: its text and where the caret and the
    // selection's other end sit in it, in characters (the engine counts bytes).
    let text = paragraph["text"].as_str().unwrap_or("").to_string();
    let chars = |off: usize| text.get(..off.min(text.len())).map_or_else(|| text.chars().count(), |p| p.chars().count());
    let total = text.chars().count();
    let caret_chars = chars(s.sel.focus.off);
    let anchor_chars = if s.sel.anchor.path == s.sel.focus.path {
        chars(s.sel.anchor.off)
    } else if s.sel.anchor < s.sel.focus {
        0
    } else {
        total
    };
    // What assistive technology reads in place of each object: a field's result, a drawing's
    // description. Offsets after an object move with the text.
    let (text, caret_chars, anchor_chars) = spoken_text(s, &text, caret_chars, anchor_chars);
    let accessible = json!({ "text": text, "caret": caret_chars, "anchor": anchor_chars });
    // A selection that is exactly one object: its bounds on its page, for handles and dragging.
    let object = if collapsed {
        Value::Null
    } else {
        let (a, b) = s.sel.ordered();
        let one = a.path == b.path && a.story == b.story && b.off == a.off + wordcraft_engine::doc::para::OBJ.len_utf8();
        match one.then(|| layout.object(&a, hint)).flatten() {
            Some(h) => {
                let r = h.bounds();
                let picture = matches!(
                    s.doc.para_at(&a).and_then(|p| p.object_at(a.off)),
                    Some(wordcraft_engine::doc::para::InlineObject::Image { .. })
                );
                json!({"page": h.page, "x": r.x, "y": r.y, "w": r.w, "h": r.h, "picture": picture})
            }
            None => Value::Null,
        }
    };
    json!({
        "object": object,
        "story": story_kind(s),
        "tracking": s.doc.settings.track_changes,
        "accessible": accessible,
        "rev": s.rev(),
        "dirty": s.document_dirty(id),
        "pages": layout.pages.len(),
        "can_undo": s.can_undo(),
        "can_redo": s.can_redo(),
        "undo_label": s.undo_label(),
        "redo_label": s.redo_label(),
        "caret": caret,
        "selection": selection,
        "has_selection": !collapsed,
        "format": format,
        "paragraph": paragraph,
        "section": section,
        "in_table": in_table,
        "path": s.path,
    })
}

/// The paragraph at the caret as the toolbar needs it: resolved alignment, indents, spacing,
/// whether it is a list item (and at which level) and its outline level. Style and direct
/// formatting are merged, so a Heading 1 reports what it looks like, not just what was set on it.
fn paragraph_state(s: &mut Session) -> Value {
    let path = serde_json::to_value(&s.sel.focus.path).unwrap_or_else(|_| json!([0]));
    let Ok(v) = s.run("document.paragraph", &json!({"path": path})) else { return Value::Null };
    let r = &v["resolved"];
    // "bullet" or "number" for a list item, so the toolbar can tell the two list buttons apart.
    let list_kind = r["numbering"]["num"].as_u64().filter(|n| *n != 0).map(|num| {
        let level = r["numbering"]["level"].as_u64().unwrap_or(0) as u8;
        let format = s.doc.numbering.level(num as u32, level).and_then(|l| serde_json::to_value(l).ok()).map(|l| l["format"].clone());
        if format.as_ref().and_then(|f| f.as_str()) == Some("bullet") { "bullet" } else { "number" }
    });
    json!({
        "list_kind": list_kind,
        "align": r["align"].as_str().unwrap_or("left"),
        "indent_left": r["indentLeft"],
        "indent_right": r["indentRight"],
        "indent_first": r["indentFirst"],
        "tabs": r["tabs"],
        "space_before": r["spaceBefore"],
        "space_after": r["spaceAfter"],
        "line_spacing": r["lineSpacing"],
        "outline_level": r["outlineLevel"],
        "list": r["numbering"].is_object() && r["numbering"]["num"].as_u64().unwrap_or(0) != 0,
        "list_level": r["numbering"]["level"],
        "text": v["paragraph"]["text"],
        "style": if r["style"].is_string() { r["style"].clone() } else { v["paragraph"]["props"]["style"].clone() },
    })
}

/// Takes the requests the engine queued for the host's UI since the last call, as a JSON array
/// (e.g. `[{"open":"find"}]` when a command wanted a dialog the host should show). Free with
/// `qe_string_free`; NULL on error. Quill builds its own dialogs, so this is how it notices a
/// command that fell back to one instead of doing its work.
///
/// # Safety
/// `session` must be valid.
#[no_mangle]
pub unsafe extern "C" fn qe_session_take_requests(session: *mut QeSession) -> *mut c_char {
    let Some(q) = session.as_mut() else { return std::ptr::null_mut() };
    let taken = catch_unwind(AssertUnwindSafe(|| std::mem::take(&mut q.session.ui_requests)));
    match taken {
        Ok(requests) => CString::new(Value::Array(requests).to_string()).map(CString::into_raw).unwrap_or(std::ptr::null_mut()),
        Err(_) => std::ptr::null_mut(),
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

    /// A tile is the matching crop of the whole page at the same scale, so tiles join up seamlessly.
    #[test]
    fn a_tile_matches_the_same_region_of_the_whole_page() {
        unsafe {
            let s = qe_session_new();
            assert_eq!(qe_session_new_document(s, c"sample".as_ptr()), QE_OK);
            let whole = qe_session_render_page(s, 0, 1.5);
            assert!(!whole.is_null());
            let (ww, stride) = (qe_image_width(whole) as usize, qe_image_stride(whole));
            let pixels = std::slice::from_raw_parts(qe_image_pixels(whole), qe_image_len(whole));
            let (x, y, w, h) = (64usize, 96usize, 128usize, 96usize);
            let tile = qe_session_render_tile(s, 0, 1.5, x as i32, y as i32, w as i32, h as i32);
            assert!(!tile.is_null());
            assert_eq!((qe_image_width(tile) as usize, qe_image_height(tile) as usize), (w, h));
            let tpix = std::slice::from_raw_parts(qe_image_pixels(tile), qe_image_len(tile));
            let mut differing = 0usize;
            for row in 0..h {
                for col in 0..w {
                    let a = &pixels[(y + row) * stride + (x + col) * 4..][..4];
                    let b = &tpix[row * w * 4 + col * 4..][..4];
                    if a.iter().zip(b).any(|(p, q)| p.abs_diff(*q) > 2) {
                        differing += 1;
                    }
                }
            }
            assert!(ww > x + w);
            // Antialiasing at a tile's edge may differ by a pixel or two; the rest must be identical.
            assert!(differing * 100 < w * h, "{differing} of {} pixels differ", w * h);
            // Bad arguments report an error instead of drawing.
            assert!(qe_session_render_tile(s, 0, 1.0, 0, 0, 0, 10).is_null());
            assert!(qe_session_render_tile(s, 9999, 1.0, 0, 0, 10, 10).is_null());
            assert!(qe_session_render_tile(std::ptr::null_mut(), 0, 1.0, 0, 0, 10, 10).is_null());
            qe_image_free(tile);
            qe_image_free(whole);
            qe_session_free(s);
        }
    }

    #[test]
    fn missing_file_reports_an_error_and_keeps_the_session() {
        unsafe {
            let s = qe_session_new();
            assert_eq!(qe_session_open(s, c"/nonexistent/nope.docx".as_ptr(), std::ptr::null()), QE_EENGINE);
            assert!(!qe_session_error(s).is_null());
            assert!(qe_session_page_count(s) >= 1);
            qe_session_free(s);
        }
    }

    #[test]
    fn new_document_is_untitled_and_unknown_templates_are_refused() {
        unsafe {
            let s = qe_session_new();
            assert_eq!(qe_session_open(s, c"/nonexistent/nope.docx".as_ptr(), std::ptr::null()), QE_EENGINE);
            for t in [std::ptr::null(), c"blank".as_ptr(), c"letter".as_ptr(), c"report".as_ptr()] {
                assert_eq!(qe_session_new_document(s, t), QE_OK);
                assert!(qe_session_path(s).is_null());
                assert!(qe_session_page_count(s) >= 1);
            }
            assert_eq!(qe_session_new_document(s, c"nope".as_ptr()), QE_EINVAL);
            assert!(!qe_session_error(s).is_null());
            qe_session_free(s);
        }
    }

    /// An encrypted document asks for its password, and stays encrypted when saved again.
    #[test]
    fn an_encrypted_document_opens_with_its_password_and_stays_encrypted() {
        let dir = std::env::temp_dir().join(format!("quill-encrypt-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        for name in ["locked.docx", "locked.odt"] {
            let path = CString::new(dir.join(name).to_str().unwrap()).unwrap();
            let copy = CString::new(dir.join(format!("copy-{name}")).to_str().unwrap()).unwrap();
            unsafe {
                let s = qe_session_new();
                let run = |s, command: &CStr, params: Value| {
                    let params = CString::new(params.to_string()).unwrap();
                    assert_eq!(qe_session_run(s, command.as_ptr(), params.as_ptr()), QE_OK, "{command:?}");
                };
                run(s, c"text.insert", json!({"text": "Secret words"}));
                run(s, c"file.encrypt", json!({"password": "pw123"}));
                run(s, c"file.saveAs", json!({"path": path.to_str().unwrap()}));

                let t = qe_session_new();
                assert_eq!(qe_session_open(t, path.as_ptr(), std::ptr::null()), QE_EPASSWORD);
                assert_eq!(qe_session_open(t, path.as_ptr(), c"nope".as_ptr()), QE_EPASSWORD);
                assert_eq!(qe_session_open(t, path.as_ptr(), c"pw123".as_ptr()), QE_OK);
                run(t, c"text.insert", json!({"text": "More. "}));
                // A recovery copy and a plain save both keep the password.
                run(t, c"file.saveAs", json!({"path": copy.to_str().unwrap(), "copy": true}));
                run(t, c"file.save", json!({}));
                for p in [&path, &copy] {
                    assert_eq!(qe_session_open(s, p.as_ptr(), std::ptr::null()), QE_EPASSWORD, "{p:?} was written in the clear");
                    assert_eq!(qe_session_open(s, p.as_ptr(), c"pw123".as_ptr()), QE_OK);
                }
                qe_session_free(t);
                qe_session_free(s);
            }
        }
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// A header, footer, footnote or text box can be left again: by a press in the body or Escape.
    #[test]
    fn other_stories_can_be_left() {
        unsafe {
            let s = qe_session_new();
            let run = |command: &str, params: Value| {
                let command = CString::new(command).unwrap();
                let params = CString::new(params.to_string()).unwrap();
                assert_eq!(qe_session_run(s, command.as_ptr(), params.as_ptr()), QE_OK, "{command:?}");
            };
            let story = || {
                let state = qe_session_state(s);
                let v: Value = serde_json::from_str(CStr::from_ptr(state).to_str().unwrap()).unwrap();
                qe_string_free(state);
                v["story"].as_str().unwrap_or("body").to_string()
            };
            let body = || {
                use wordcraft_engine::doc::{Pos, StoryRef};
                let doc = &(&*s).session.doc;
                let paths = doc.para_paths(StoryRef::Body).into_iter();
                paths.filter_map(|p| doc.para_at(&Pos::new(StoryRef::Body, p, 0)).map(|p| p.text.clone())).collect::<String>()
            };
            run("text.insert", json!({"text": "Body"}));
            // Double press in the bottom margin, then a single press in the body.
            run("quill.click", json!({"page": 0, "x": 300, "y": 760, "double": true}));
            assert_eq!(story(), "footer");
            run("text.insert", json!({"text": "Foot"}));
            run("quill.click", json!({"page": 0, "x": 300, "y": 80}));
            assert_eq!(story(), "body");
            run("text.insert", json!({"text": " one"}));
            for insert in ["references.footnote", "insert.textBox", "insert.editHeader"] {
                run(insert, json!({}));
                assert_ne!(story(), "body", "{insert}");
                run("quill.leaveStory", json!({}));
                assert_eq!(story(), "body", "{insert}");
            }
            assert!(body().contains("Body one") && !body().contains("Foot"), "{}", body());
            qe_session_free(s);
        }
    }

    #[test]
    fn dialog_requests_can_be_taken_once() {
        unsafe {
            let s = qe_session_new();
            assert_eq!(qe_session_run(s, c"file.print".as_ptr(), std::ptr::null()), QE_OK);
            let first = qe_session_take_requests(s);
            assert!(!first.is_null());
            let text = CStr::from_ptr(first).to_str().unwrap().to_owned();
            qe_string_free(first);
            assert!(text.contains("print"), "expected a print request, got {text}");
            let second = qe_session_take_requests(s);
            assert_eq!(CStr::from_ptr(second).to_str().unwrap(), "[]");
            qe_string_free(second);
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

/// The paragraph at the caret as it should be read aloud or announced: every object placeholder
/// replaced by the words it stands for, and the caret and anchor (in characters) moved to match.
fn spoken_text(s: &Session, text: &str, caret: usize, anchor: usize) -> (String, usize, usize) {
    use wordcraft_engine::doc::para::{InlineObject, OBJ};
    let Some(para) = s.doc.para_at(&s.sel.focus).filter(|p| p.text == text) else { return (text.to_string(), caret, anchor) };
    if !text.contains(OBJ) {
        return (text.to_string(), caret, anchor);
    }
    let mut out = String::new();
    let mut objects = para.objects.iter();
    // For each original character index, where it starts in the new text (in characters).
    let mut starts = Vec::new();
    for c in text.chars() {
        starts.push(out.chars().count());
        if c != OBJ {
            out.push(c);
            continue;
        }
        match objects.next() {
            Some(InlineObject::Field { result, .. }) => out.push_str(result),
            Some(o) if !o.is_marker() => {
                let alt = o.alt_text();
                if !alt.is_empty() {
                    out.push_str(alt);
                }
            }
            _ => {}
        }
    }
    let end = out.chars().count();
    let map = |i: usize| starts.get(i).copied().unwrap_or(end);
    (out, map(caret), map(anchor))
}
