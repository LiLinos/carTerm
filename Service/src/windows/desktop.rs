//! `wsl.rs` is about a Linux in Windows, which this is not; the window and the entry in the Start
//! menu are not there yet.
use std::io;

pub fn is() -> bool {
    false
}
pub fn is_on() -> bool {
    false
}
pub fn on() {}
pub fn off() {}
pub fn hold() -> io::Result<()> {
    Err(io::ErrorKind::Unsupported.into())
}
pub fn window() -> io::Result<()> {
    Err(io::ErrorKind::Unsupported.into())
}
pub fn show(_: u64, _: Option<&str>) {}
