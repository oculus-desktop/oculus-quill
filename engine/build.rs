// Give the cdylib a SONAME. Meson links the UI against it by path, so without a SONAME the binary
// records "engine/libquill_engine.so" as its dependency, which only resolves from the build tree.
// With one it records "libquill_engine.so" and the installed library is found in the libdir.
fn main() {
    println!("cargo:rustc-cdylib-link-arg=-Wl,-soname,libquill_engine.so");
}
