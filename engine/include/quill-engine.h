#ifndef QUILL_ENGINE_H
#define QUILL_ENGINE_H

#include <stddef.h>
#include <stdint.h>

/* Hand-maintained to match engine/src/lib.rs (cbindgen comes later). */

#define QE_OK      0
#define QE_EINVAL  1  /* bad argument */
#define QE_EENGINE 2  /* engine error; see qe_session_error () */
#define QE_EPANIC  3  /* engine panicked; operation did not happen */

typedef struct QeSession QeSession;
typedef struct QeImage QeImage;

const char *qe_version (void);

QeSession  *qe_session_new (void);
void        qe_session_free (QeSession *session);
int         qe_session_open (QeSession *session, const char *path);
const char *qe_session_error (const QeSession *session);   /* owned by session */
char       *qe_session_path (const QeSession *session);    /* free with qe_string_free */
int         qe_session_page_count (QeSession *session);    /* -1 on error */
int         qe_session_page_size (QeSession *session, int page, float *w, float *h); /* points */
QeImage    *qe_session_render_page (QeSession *session, int page, float scale);

uint32_t       qe_image_width (const QeImage *image);
uint32_t       qe_image_height (const QeImage *image);
size_t         qe_image_stride (const QeImage *image);
const uint8_t *qe_image_pixels (const QeImage *image);     /* premultiplied RGBA8 */
size_t         qe_image_len (const QeImage *image);
void           qe_image_free (QeImage *image);

void qe_string_free (char *s);

#endif
