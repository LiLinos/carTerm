// carTerm's own C code opens the terminals.
fn main() {
    let c = "../../../Packages/CarTermKit/Sources/CarTermPTY";
    let mut b = cc::Build::new();
    if std::env::var("CARGO_CFG_TARGET_OS").unwrap() == "linux" {
        b.include("linux").define("_GNU_SOURCE", None);
    }
    b.file(format!("{c}/carterm_pty.c")).include(format!("{c}/include")).compile("carterm_pty");
    println!("cargo:rerun-if-changed={c}/carterm_pty.c");
}
