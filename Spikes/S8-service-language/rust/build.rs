// carTerm's own C code opens the terminals.
fn main() {
    let c = "../../../Packages/CarTermKit/Sources/CarTermPTY";
    cc::Build::new().file(format!("{c}/carterm_pty.c")).include(format!("{c}/include")).compile("carterm_pty");
    println!("cargo:rerun-if-changed={c}/carterm_pty.c");
}
