//! Saving to an online account (OneDrive, Google Drive…) through the document portal.
//!
//! The engine saves safely: a temporary file beside the document, renamed over it. For a file the
//! portal exports from a GVfs mount that fails with "Operation not supported" (the portal cannot
//! create the sibling, and leaves an empty `.xdp-…` file behind trying), while writing into the
//! file itself works. So for those files the document is first saved to a private staging file and
//! its bytes are then written into the destination, keeping the old bytes to put back on failure.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use oculus_craft_ffi::portal::{is_online_account, unsupported, write_into};
use serde_json::{json, Value};
use wordcraft_engine::{io, CmdError, Session};

/// Commands that write a file at `path` (or, for Save, at the document's own path).
const WRITERS: [&str; 3] = ["file.save", "file.saveAs", "file.exportPdf"];

/// `Session::run`, saving through a staging file where the destination needs it.
pub fn run(session: &mut Session, command: &str, params: &Value) -> Result<Value, CmdError> {
    let target = WRITERS
        .contains(&command)
        .then(|| params.get("path").and_then(Value::as_str).map(PathBuf::from).or_else(|| session.path.clone()))
        .flatten();
    let Some(target) = target else { return session.run(command, params) };
    if is_online_account(&target) {
        return run_staged(session, command, params, &target);
    }
    match session.run(command, params) {
        // A new file picked in the Save dialog has nothing to ask yet; the refusal says it.
        Err(e) if unsupported(&e.to_string()) => run_staged(session, command, params, &target),
        result => result,
    }
}

/// Runs `command` against a staging file of the same name, then writes it into `target`.
pub fn run_staged(session: &mut Session, command: &str, params: &Value, target: &Path) -> Result<Value, CmdError> {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let failed = |e: std::io::Error| CmdError::Failed(format!("{}: {e}", target.display()));
    let name = target.file_name().ok_or_else(|| CmdError::Failed("a save needs a file name".into()))?;
    let dir = std::env::temp_dir().join(format!("quill-save-{}-{}", std::process::id(), NEXT.fetch_add(1, Ordering::Relaxed)));
    std::fs::create_dir_all(&dir).map_err(failed)?;
    let staged = dir.join(name);

    let before = (session.path.clone(), session.disk_stamp, session.dirty);
    let mut params = if params.is_object() { params.clone() } else { json!({}) };
    params["path"] = json!(staged.to_string_lossy());
    // Save without a path means the document's own file, which the staging copy now stands in for.
    let command = if command == "file.save" { "file.saveAs" } else { command };
    let result = session.run(command, &params).and_then(|value| {
        let bytes = std::fs::read(&staged).map_err(failed)?;
        write_into(target, &bytes).map_err(failed)?;
        Ok(value)
    });
    let _ = std::fs::remove_dir_all(&dir);

    match &result {
        Ok(_) if session.path.as_deref() == Some(staged.as_path()) => {
            session.path = Some(target.to_path_buf());
            session.disk_stamp = io::file_stamp(target);
        }
        Ok(_) => {}
        Err(_) => (session.path, session.disk_stamp, session.dirty) = before,
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_staged_save_writes_the_document_and_keeps_its_own_path() {
        let dir = std::env::temp_dir().join(format!("quill-cloud-save-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let target = dir.join("doc.docx");
        std::fs::write(&target, b"old").unwrap();
        let mut session = crate::new_session(wordcraft_engine::sample::letter());
        session.path = Some(target.clone());
        session.dirty = true;

        run_staged(&mut session, "file.save", &json!({}), &target).unwrap();

        assert!(std::fs::read(&target).unwrap().starts_with(b"PK"));
        assert_eq!(session.path.as_deref(), Some(target.as_path()));
        assert!(!session.dirty);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_failed_staged_save_leaves_the_session_unsaved() {
        let target = Path::new("/nonexistent-quill-dir/doc.docx");
        let mut session = crate::new_session(wordcraft_engine::sample::letter());
        session.path = Some(target.to_path_buf());
        session.dirty = true;

        assert!(run_staged(&mut session, "file.save", &json!({}), target).is_err());

        assert_eq!(session.path.as_deref(), Some(target));
        assert!(session.dirty);
    }
}
