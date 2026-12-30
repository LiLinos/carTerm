//! Another version takes over (`resume.rs` for the other systems): not there yet. The trial of it
//! is in docs/spikes/S12-report.md.
use crate::Service;
use std::io;
use std::sync::Arc;

pub fn restore(_: i32, _: usize, _: &Arc<Service>) {}
pub fn become_version(_: &str, _: &Service) -> io::Error {
    io::ErrorKind::Unsupported.into()
}
