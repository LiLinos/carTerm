// VT_LIB: where `zig build -Demit-lib-vt` put libghostty-vt.a (tag vt-1.1.0).
fn main() {
    println!("cargo:rustc-link-search=native={}", std::env::var("VT_LIB").expect("VT_LIB"));
    println!("cargo:rustc-link-lib=static=ghostty-vt");
    println!("cargo:rerun-if-env-changed=VT_LIB");
}
