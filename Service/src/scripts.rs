//! The user's scripts (technical-design.md §24.6).
use crate::api::{By, Said, no};
use crate::term::Line;
use serde_json::{Value, json};
use std::sync::Arc;

pub fn desk() -> Value {
    json!({ "t": "scripts", "list": [] })
}
pub fn does(_: &str, _: &By, _: &Value, _: &Arc<Line>) -> Said {
    Err(no("script"))
}
pub fn page() -> Value {
    json!({ "t": "scripts", "list": [] })
}
/// `carterm script …`.
pub fn cli(_: &By, _: &[&str], _: bool) -> Result<i32, crate::api::No> {
    Err(no("script"))
}
/// For the others of the network.
pub fn mark() -> Value {
    Value::Null
}
pub fn theirs(_: &str, _: &Value) {}
pub fn comes(_: &str, _: &Value) {}
