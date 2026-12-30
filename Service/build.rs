// carTerm's own C code opens the terminals and passes descriptors on. VT_LIB: where build.sh put
// libghostty-vt.a.
fn main() {
    if std::env::var("CARGO_CFG_WINDOWS").is_err() { ours() } else { looks() }
    println!("cargo:rustc-link-search=native={}", std::env::var("VT_LIB").expect("VT_LIB (see build.sh)"));
    println!("cargo:rustc-link-lib=static=ghostty-vt");
    println!("cargo:rerun-if-env-changed=VT_LIB");
    println!("cargo:rerun-if-env-changed=SERVICE_BUILD");
}
// What Windows shows of a program: its icon, name and version (CARTERM_VERSION); and what it may expect of it.
fn looks() {
    let (out, version) = (std::env::var("OUT_DIR").unwrap(), std::env::var("CARTERM_VERSION").unwrap_or("0.0.0".into()));
    let numbers = version.split('.').chain(["0"; 4]).take(4).collect::<Vec<_>>().join(",");
    let here = std::env::var("CARGO_MANIFEST_DIR").unwrap().replace('\\', "/") + "/src/windows/carterm";
    let said = [("CompanyName", "carTerm"), ("FileDescription", "carTerm"), ("ProductName", "carTerm"), ("LegalCopyright", "GPL-3.0-or-later"), ("FileVersion", &version), ("ProductVersion", &version)];
    let said: String = said.iter().map(|(k, v)| format!("VALUE \"{k}\", \"{v}\"\n")).collect();
    let rc = format!(
        "1 ICON \"{here}.ico\"\n1 24 \"{here}.manifest\"\n1 VERSIONINFO FILEVERSION {numbers} PRODUCTVERSION {numbers}\nBEGIN\nBLOCK \"StringFileInfo\" BEGIN BLOCK \"040904B0\" BEGIN\n{said}END END\nBLOCK \"VarFileInfo\" BEGIN VALUE \"Translation\", 0x409, 0x4B0 END\nEND\n"
    );
    std::fs::write(format!("{out}/carterm.rc"), rc).unwrap();
    let done = std::process::Command::new("zig").args(["rc", "/:auto-includes", "none", "/:output-format", "coff"]).args([format!("{out}/carterm.rc"), format!("{out}/carterm.o")].map(|p| p.replace("//", "/"))).status();
    assert!(done.is_ok_and(|s| s.success()), "zig rc");
    println!("cargo:rustc-link-arg-bins={out}/carterm.o");
    println!("cargo:rerun-if-changed={here}.ico");
    println!("cargo:rerun-if-changed={here}.manifest");
    println!("cargo:rerun-if-env-changed=CARTERM_VERSION");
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
