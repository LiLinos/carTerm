//! Started when its user logs in to Windows (technical-design.md §23.13): not there yet.

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum By {
    Login,
}

pub fn how() -> Option<By> {
    None
}
pub fn on() -> Option<By> {
    None
}
pub fn by_systemd() -> bool {
    false
}
pub fn start() -> bool {
    false
}
pub fn off() {}
pub fn cron(_: bool) -> bool {
    false
}
