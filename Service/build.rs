// carTerm's own C code opens the terminals and passes descriptors on. VT_LIB: where build.sh put
// libghostty-vt.a.
fn main() {
    let c = "../Packages/CarTermKit/Sources/CarTermPTY";
    let mut b = cc::Build::new();
    for f in ["carterm_pty.c", "carterm_line.c"] {
        b.file(format!("{c}/{f}"));
        println!("cargo:rerun-if-changed={c}/{f}");
    }
    b.file("src/mac.c").include(format!("{c}/include")).compile("carterm");
    println!("cargo:rerun-if-changed=src/mac.c");
    println!("cargo:rustc-link-lib=framework=IOKit");
    println!("cargo:rustc-link-lib=framework=CoreFoundation");
    println!("cargo:rustc-link-search=native={}", std::env::var("VT_LIB").expect("VT_LIB (see build.sh)"));
    println!("cargo:rustc-link-lib=static=ghostty-vt");
    println!("cargo:rerun-if-env-changed=VT_LIB");
    println!("cargo:rerun-if-env-changed=SERVICE_BUILD");
}
