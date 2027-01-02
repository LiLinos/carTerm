//! `carterm` in a terminal of Windows (technical-design.md §23.13). A terminal waits only for
//! programs that are made for it, and the service is none: it would open one of its own wherever
//! it runs. It does the work, and speaks in the terminal that this one has.
use std::ffi::c_void;
use std::process::{Command, exit};

unsafe extern "system" {
    fn GetStdHandle(which: u32) -> *mut c_void;
    fn SetHandleInformation(h: *mut c_void, mask: u32, flags: u32) -> i32;
}

fn main() {
    // It is given copies of them, and none more that it would pass on (`os::to_terminal`).
    for which in 10..=12u32 {
        // SAFETY: plain calls; a handle that is none is refused.
        unsafe { SetHandleInformation(GetStdHandle(which.wrapping_neg()), 1, 0) };
    }
    let its = std::env::current_exe().expect("it is somewhere").with_file_name("carterm-service.exe");
    exit(match Command::new(&its).arg("carterm").args(std::env::args_os().skip(1)).status() {
        Ok(s) => s.code().unwrap_or(1),
        Err(e) => {
            eprintln!("carterm: {}: {e}", its.display());
            1
        }
    })
}
