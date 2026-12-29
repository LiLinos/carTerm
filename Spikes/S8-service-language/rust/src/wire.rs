//! What goes over the socket (PROTOCOL.md).
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::io::{self, Read};

pub const LIMIT: usize = 1 << 20;

/// Columns or rows: 1 to 2000.
#[derive(Clone, Copy, PartialEq, Eq, Debug, Deserialize, Serialize)]
#[serde(try_from = "u16")]
pub struct Cells(pub u16);
impl TryFrom<u16> for Cells {
    type Error = &'static str;
    fn try_from(n: u16) -> Result<Self, Self::Error> {
        if (1..=2000).contains(&n) { Ok(Cells(n)) } else { Err("a size of 1 to 2000") }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug, Deserialize, Serialize)]
pub struct Size {
    pub cols: Cells,
    pub rows: Cells,
}

#[derive(Deserialize)]
#[serde(tag = "t", rename_all = "lowercase")]
pub enum Ask {
    Open {
        n: i64,
        cols: Cells,
        rows: Cells,
        argv: Vec<String>,
        cwd: Option<String>,
        #[serde(default)]
        env: BTreeMap<String, String>,
    },
    Attach { term: u32, cols: Cells, rows: Cells },
    Want { term: u32, cols: Cells, rows: Cells },
    Detach { term: u32 },
    Close { term: u32 },
    List,
}

#[derive(Serialize)]
#[serde(tag = "t", rename_all = "lowercase")]
pub enum Tell {
    Hello { version: u32 },
    Opened { n: i64, term: u32 },
    Failed { n: i64, why: String },
    Attached { term: u32, cols: Cells, rows: Cells, mine: bool, from: u64 },
    Size { term: u32, cols: Cells, rows: Cells, mine: bool },
    Skipped { term: u32, from: u64 },
    Exit { term: u32, status: i32 },
    List { terms: Vec<Listed> },
    Error { why: String },
}

#[derive(Serialize)]
pub struct Listed {
    pub term: u32,
    pub cols: Cells,
    pub rows: Cells,
    pub clients: usize,
}

pub enum Frame {
    Json(Vec<u8>),
    Bytes(u32, Vec<u8>),
}

/// The next frame; None: the client has gone, or does not keep to the protocol.
pub fn read(from: &mut impl Read) -> Option<Frame> {
    let mut head = [0; 4];
    from.read_exact(&mut head).ok()?;
    let n = u32::from_be_bytes(head) as usize;
    if n == 0 || n > LIMIT {
        return None;
    }
    let mut kind = [0];
    from.read_exact(&mut kind).ok()?;
    let mut body = vec![0; n - 1];
    match kind[0] {
        0 => {
            from.read_exact(&mut body).ok()?;
            Some(Frame::Json(body))
        }
        1 if n >= 5 => {
            let mut term = [0; 4];
            from.read_exact(&mut term).ok()?;
            body.truncate(n - 5);
            from.read_exact(&mut body).ok()?;
            Some(Frame::Bytes(u32::from_be_bytes(term), body))
        }
        _ => None,
    }
}

pub fn write(to: &mut Vec<u8>, kind: u8, term: Option<u32>, body: &[u8]) {
    let n = 1 + term.map_or(0, |_| 4) + body.len();
    to.extend((n as u32).to_be_bytes());
    to.push(kind);
    if let Some(t) = term {
        to.extend(t.to_be_bytes());
    }
    to.extend(body);
}

pub fn refused() -> io::Error {
    io::Error::other("another service listens there")
}
