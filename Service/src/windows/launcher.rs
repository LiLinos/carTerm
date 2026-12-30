//! `carterm` in a terminal of Windows (technical-design.md §23.13). A terminal waits only for
//! programs that are made for it, and the service is none: it would open one of its own wherever
//! it runs. It does the work, and speaks in the terminal that this one has.
use std::process::{Command, exit};

fn main() {
    let its = std::env::current_exe().expect("it is somewhere").with_file_name("carterm-service.exe");
    exit(match Command::new(&its).arg("carterm").args(std::env::args_os().skip(1)).status() {
        Ok(s) => s.code().unwrap_or(1),
        Err(e) => {
            eprintln!("carterm: {}: {e}", its.display());
            1
        }
    })
}
