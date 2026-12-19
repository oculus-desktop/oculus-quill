[CCode (cheader_filename = "quill-engine.h")]
namespace QuillEngine {
    [CCode (cname = "qe_version")]
    public unowned string version ();

    [CCode (cname = "int", cprefix = "QE_", has_type_id = false)]
    public enum Status {
        OK,
        EINVAL,
        EENGINE,
        EPANIC,
        EPASSWORD
    }

    /* Premultiplied RGBA8 page raster. */
    [Compact, CCode (cname = "QeImage", free_function = "qe_image_free", cprefix = "qe_image_")]
    public class Image {
        public uint32 width ();
        public uint32 height ();
        public size_t stride ();
        public size_t len ();
        public uint64 revision ();
        [CCode (cname = "qe_image_pixels")]
        public unowned uint8* pixels ();
    }

    [Compact, CCode (cname = "QeSession", free_function = "qe_session_free", cprefix = "qe_session_")]
    public class Session {
        [CCode (cname = "qe_session_new")]
        public Session ();
        public int open (string path, string? password);
        public int new_document (string? template_name);
        public unowned string? error ();
        [CCode (cname = "qe_session_path")]
        public string? get_path ();
        public int page_count ();
        public int page_size (int page, out float w, out float h);
        public Image? render_page (int page, float scale);
        [CCode (cname = "qe_session_render_tile")]
        public Image? render_tile (int page, float scale, int x, int y, int w, int h);
        public int run (string command, string? params_json);
        public unowned string? result ();
        [CCode (cname = "qe_session_state")]
        public string? get_state ();
        public string? take_requests ();
    }
}
