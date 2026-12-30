// carTerm's own C code opens the terminals and passes descriptors on. VT_LIB: where build.sh put
// libghostty-vt.a.
fn main() {
    if std::env::var("CARGO_CFG_WINDOWS").is_err() {
        ours();
    }
    println!("cargo:rustc-link-search=native={}", std::env::var("VT_LIB").expect("VT_LIB (see build.sh)"));
    println!("cargo:rustc-link-lib=static=ghostty-vt");
    println!("cargo:rerun-if-env-changed=VT_LIB");
    println!("cargo:rerun-if-env-changed=SERVICE_BUILD");
}
fn ours() {
    let c = "../Packages/CarTermKit/Sources/CarTermPTY";
    let mut b = cc::Build::new();
    for f in ["carterm_pty.c", "carterm_line.c"] {
        b.file(format!("{c}/{f}"));
        println!("cargo:rerun-if-changed={c}/{f}");
    }
    if std::env::var("CARGO_CFG_TARGET_OS").unwrap() == "macos" {
        for f in ["src/mac.c", "src/mac_tls.c"] {
            b.file(f);
            println!("cargo:rerun-if-changed={f}");
        }
        println!("cargo:rustc-link-lib=framework=Network");
        println!("cargo:rustc-link-lib=framework=Security");
        println!("cargo:rustc-link-lib=framework=IOKit");
        println!("cargo:rustc-link-lib=framework=CoreFoundation");
    } else {
        b.define("_GNU_SOURCE", None).std("gnu11");
    }
    b.include(format!("{c}/include")).compile("carterm");
}
