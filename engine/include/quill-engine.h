#ifndef QUILL_ENGINE_H
#define QUILL_ENGINE_H

#include <stddef.h>
#include <stdint.h>

/* Hand-maintained to match engine/src/lib.rs (cbindgen comes later). */

#define QE_OK      0
#define QE_EINVAL  1  /* bad argument */
#define QE_EENGINE 2  /* engine error; see qe_session_error () */
#define QE_EPANIC  3  /* engine panicked; operation did not happen */
#define QE_EPASSWORD 4  /* the file is password-protected: none or a wrong one was given */

typedef struct QeSession QeSession;
typedef struct QeImage QeImage;

const char *qe_version (void);

QeSession  *qe_session_new (void);
void        qe_session_free (QeSession *session);
/* password: NULL, or what a protected document opens with; QE_EPASSWORD when it is needed or wrong. */
int         qe_session_open (QeSession *session, const char *path, const char *password);
/* Replaces the document with a new untitled one. template: NULL/"blank", "sample", "letter",
 * "resume" or "report". Returns QE_EINVAL for an unknown template. */
int         qe_session_new_document (QeSession *session, const char *template_name);
const char *qe_session_error (const QeSession *session);   /* owned by session */
char       *qe_session_path (const QeSession *session);    /* free with qe_string_free */
int         qe_session_page_count (QeSession *session);    /* -1 on error */
int         qe_session_page_size (QeSession *session, int page, float *w, float *h); /* points */
QeImage    *qe_session_render_page (QeSession *session, int page, float scale);
/* A w x h tile whose top-left is pixel (x, y) of the page at `scale` device pixels per point; at most 2048 a side. */
QeImage    *qe_session_render_tile (QeSession *session, int page, float scale, int x, int y, int w, int h);

/* Runs an editing command (e.g. "text.insert") with JSON-object parameters (NULL = {}).
 * QE_OK: the JSON result is in qe_session_result (). QE_EENGINE: message in qe_session_error (). */
int         qe_session_run (QeSession *session, const char *command, const char *params_json);
const char *qe_session_result (const QeSession *session);  /* owned by session; NULL if none */
/* JSON snapshot: rev, dirty, pages, can_undo/redo, caret, selection rectangles, format at the caret.
 * Positions are in points on their page. Free with qe_string_free. */
char       *qe_session_state (QeSession *session);
/* JSON array of the dialog/UI requests the engine queued since the last call ([] if none). Free with qe_string_free. */
char       *qe_session_take_requests (QeSession *session);

uint32_t       qe_image_width (const QeImage *image);
uint32_t       qe_image_height (const QeImage *image);
size_t         qe_image_stride (const QeImage *image);
const uint8_t *qe_image_pixels (const QeImage *image);     /* premultiplied RGBA8 */
size_t         qe_image_len (const QeImage *image);
uint64_t       qe_image_revision (const QeImage *image);  /* document revision drawn */
void           qe_image_free (QeImage *image);

void qe_string_free (char *s);

#endif
