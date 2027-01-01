//! The little of HTTP/1.1 and of WebSocket (RFC 6455) that a page of a few files needs
//! (technical-design.md §21.6). Whatever does not keep to the rules ends the connection.
use crate::sys::{self, Packer};
use std::collections::BTreeMap;

#[derive(Debug, PartialEq)]
pub enum Bad {
    Malformed,
    TooLarge,
}

#[derive(Debug, Default, PartialEq)]
pub struct Request {
    pub method: String,
    /// Without the query, percent-decoded.
    pub path: String,
    pub query: String,
    /// Names in lower case.
    pub headers: BTreeMap<String, String>,
    pub body: Vec<u8>,
}

impl Request {
    pub fn header(&self, name: &str) -> &str {
        self.headers.get(name).map_or("", String::as_str)
    }
    /// Of `Cookie: a=1; b=2`, or of a query.
    pub fn cookie(&self, name: &str) -> Option<&str> {
        value(self.header("cookie"), ';', name)
    }
    pub fn asked(&self, name: &str) -> Option<&str> {
        value(&self.query, '&', name)
    }
    pub fn closes(&self) -> bool {
        self.header("connection").to_lowercase().contains("close")
    }
}
fn value<'a>(s: &'a str, between: char, name: &str) -> Option<&'a str> {
    s.split(between).filter_map(|p| p.split_once('=')).find(|p| p.0.trim() == name).map(|p| p.1)
}

pub fn plain(s: &str) -> Option<String> {
    let (mut out, mut b) = (vec![], s.bytes());
    while let Some(c) = b.next() {
        out.push(if c == b'%' {
            let d = |c: Option<u8>| (c? as char).to_digit(16);
            (d(b.next())? * 16 + d(b.next())?) as u8
        } else {
            c
        });
    }
    String::from_utf8(out).ok()
}

/// Cookies of programs on other ports of this name are in it, too (`doors.rs`).
const HEAD: usize = 64 << 10;
const BODY: usize = 4 << 10;
/// All that a network says of its members comes in one piece, to a service that joins it
/// (`web.rs`, §23.14).
const LIST: usize = 1 << 20;

/// What has come in, until it makes a request.
#[derive(Default)]
pub struct Requests(pub Vec<u8>);
impl Requests {
    /// The next whole one; None: there is more to come.
    pub fn next(&mut self) -> Result<Option<Request>, Bad> {
        let Some(end) = self.0.windows(4).position(|w| w == b"\r\n\r\n") else {
            return if self.0.len() > HEAD { Err(Bad::TooLarge) } else { Ok(None) };
        };
        if end > HEAD {
            return Err(Bad::TooLarge);
        }
        let mut r = Self::head(&String::from_utf8_lossy(&self.0[..end])).ok_or(Bad::Malformed)?;
        let length = match r.headers.get("content-length") {
            None => 0,
            Some(l) if !l.is_empty() && l.bytes().all(|b| b.is_ascii_digit()) => l.parse().map_err(|_| Bad::TooLarge)?,
            Some(_) => return Err(Bad::Malformed),
        };
        if length > if r.path == crate::web::JOIN { LIST } else { BODY } {
            return Err(Bad::TooLarge);
        }
        let to = end + 4 + length;
        if self.0.len() < to {
            return Ok(None);
        }
        r.body = self.0[end + 4..to].to_vec();
        self.0.drain(..to);
        Ok(Some(r))
    }
    fn head(s: &str) -> Option<Request> {
        let mut lines = s.split("\r\n");
        let first: Vec<&str> = lines.next()?.split(' ').collect();
        let [method, target, "HTTP/1.1"] = first[..] else { return None };
        let (path, query) = target.split_once('?').unwrap_or((target, ""));
        let mut r = Request { method: method.into(), path: plain(path)?, query: query.into(), ..Request::default() };
        if !path.starts_with('/') {
            return None;
        }
        for l in lines {
            let (name, value) = l.split_once(':')?;
            if name.is_empty() || name.starts_with([' ', '\t']) {
                return None;
            }
            let (name, value) = (name.to_lowercase(), value.trim());
            match r.headers.get_mut(&name) {
                // Two of these would leave open which one counts.
                Some(_) if ["host", "origin", "content-length", "sec-websocket-key"].contains(&name.as_str()) => return None,
                Some(v) => *v += &format!("{}{value}", if name == "cookie" { "; " } else { ", " }),
                None => _ = r.headers.insert(name, value.into()),
            }
        }
        (!r.headers.contains_key("transfer-encoding")).then_some(r)
    }
}

#[derive(Debug, Default)]
pub struct Response {
    pub status: u16,
    pub headers: Vec<(&'static str, String)>,
    pub body: Vec<u8>,
}

/// Nothing but the page's own files, in no other page, and terminal text is never markup. The
/// services that it goes to directly (§23.14) are in the user's own tailnet, at one of the ports
/// that Tailscale gives a page.
fn policy() -> &'static str {
    static IT: std::sync::OnceLock<String> = std::sync::OnceLock::new();
    IT.get_or_init(|| {
        let nets: String = ["", ":8443", ":10443"].iter().map(|p| format!(" https://*.ts.net{p} wss://*.ts.net{p}")).collect();
        // For tests, which have no Tailscale: the other services are on this machine.
        let near = if std::env::var_os("CARTERM_NEAR").is_some() { " http://127.0.0.1:* ws://127.0.0.1:*" } else { "" };
        format!("default-src 'none'; script-src 'self'; style-src 'self'; font-src 'self'; img-src 'self' blob:; frame-src blob:; connect-src 'self'{nets}{near}; manifest-src 'self'; worker-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
    })
}

impl Response {
    pub fn status(status: u16) -> Response {
        Response { status, ..Response::default() }
    }
    pub fn json(status: u16, v: serde_json::Value) -> Response {
        Response { status, headers: vec![("Content-Type", "application/json".into()), ("Cache-Control", "no-store".into())], body: v.to_string().into() }
    }
    pub fn with(mut self, name: &'static str, value: impl Into<String>) -> Response {
        self.headers.push((name, value.into()));
        self
    }
    pub fn data(&self, head_only: bool) -> Vec<u8> {
        let reason = match self.status {
            101 => "Switching Protocols",
            200 => "OK",
            204 => "No Content",
            302 => "Found",
            304 => "Not Modified",
            400 => "Bad Request",
            401 => "Unauthorized",
            403 => "Forbidden",
            404 => "Not Found",
            405 => "Method Not Allowed",
            413 => "Content Too Large",
            _ => "Error",
        };
        let mut s = format!("HTTP/1.1 {} {reason}\r\n", self.status);
        for (k, v) in &self.headers {
            s += &format!("{k}: {v}\r\n");
        }
        if self.status != 101 {
            s += &format!("Content-Length: {}\r\nContent-Security-Policy: {}\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\n", self.body.len(), policy());
            s += "Cross-Origin-Resource-Policy: same-origin\r\n";
        }
        let mut b = (s + "\r\n").into_bytes();
        if !head_only && self.status != 304 {
            b.extend(&self.body);
        }
        b
    }
}

/// A message to a browser. `packed`: compressed already.
#[derive(Clone, Debug, PartialEq)]
pub struct Message {
    pub opcode: u8,
    pub body: Vec<u8>,
    pub packed: bool,
}
impl Message {
    pub fn text(b: impl Into<Vec<u8>>) -> Message {
        Message { opcode: 1, body: b.into(), packed: false }
    }
    /// Kind (0: output, 1: a picture, 2: one that is compressed), stream, bytes.
    pub fn output(stream: u8, b: &[u8]) -> Message {
        Message { opcode: 2, body: [&[0, stream], b].concat(), packed: false }
    }
    /// Pictures are mostly repetition: compressed when it pays.
    pub fn picture(stream: u8, b: &[u8]) -> Message {
        let z = if b.len() > 1024 { sys::packed(b) } else { vec![] };
        let packed = !z.is_empty() && z.len() < b.len();
        Message { opcode: 2, body: [&[1 + packed as u8, stream][..], if packed { &z } else { b }].concat(), packed }
    }
    /// As it goes over the wire; `packer`: when the browser agreed to that.
    pub fn frame(&self, packer: Option<&mut Packer>) -> Vec<u8> {
        match packer {
            // Below that there is nothing to gain.
            Some(p) if self.opcode < 8 && !self.packed && self.body.len() >= 32 => frame(0x40 | self.opcode, &p.pack(&self.body)),
            _ => frame(self.opcode, &self.body),
        }
    }
}
fn frame(opcode: u8, body: &[u8]) -> Vec<u8> {
    let mut d = Vec::with_capacity(body.len() + 10);
    d.push(0x80 | opcode);
    match body.len() {
        n @ ..126 => d.push(n as u8),
        n @ ..65536 => {
            d.push(126);
            d.extend((n as u16).to_be_bytes());
        }
        n => {
            d.push(127);
            d.extend((n as u64).to_be_bytes());
        }
    }
    d.extend(body);
    d
}

/// The answer to a browser's key. The protocol asks for SHA-1; nothing is protected by it.
pub fn accept(key: &str) -> String {
    sys::base64(&sys::sha1(format!("{key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11").as_bytes()))
}

pub const PACKED: &str = "permessage-deflate; client_no_context_takeover";
/// Whether one of the browser's offers to compress is taken. Its own messages then come packed
/// as well, each by itself: nothing is kept between them.
pub fn packs(offers: &str) -> bool {
    offers.split(',').any(|o| {
        let mut p = o.split(';').map(|p| p.trim().to_lowercase());
        p.next().as_deref() == Some("permessage-deflate") && p.all(|p| p == "client_no_context_takeover" || p.starts_with("client_max_window_bits"))
    })
}

#[derive(Debug, PartialEq)]
pub enum Said {
    Text(String),
    Ping(Vec<u8>),
    Close,
    /// Nothing for us.
    Other,
}

/// What a browser sends.
pub struct Messages {
    pub buf: Vec<u8>,
    parts: Option<(u8, bool, Vec<u8>)>,
    /// Agreed on: its messages may come packed.
    unpacks: bool,
}
/// A phone sends short messages, and now and then a long text to paste, or a file it has changed
/// (technical-design.md §22.11).
pub const LONGEST: usize = 4 << 20;

impl Messages {
    pub fn new(buf: Vec<u8>, unpacks: bool) -> Messages {
        Messages { buf, unpacks, parts: None }
    }
    pub fn next(&mut self) -> Result<Option<Said>, Bad> {
        loop {
            let b = &self.buf;
            if b.len() < 2 {
                return Ok(None);
            }
            let (last, opcode, packed) = (b[0] & 0x80 != 0, b[0] & 0x0f, b[0] & 0x40 != 0);
            // A message says at its beginning that it is packed; a browser masks what it sends.
            if b[0] & 0x30 != 0 || packed && !(self.unpacks && (opcode == 1 || opcode == 2)) || b[1] & 0x80 == 0 {
                return Err(Bad::Malformed);
            }
            let (mut length, mut i) = ((b[1] & 0x7f) as usize, 2);
            if opcode >= 8 && (!last || length > 125) {
                return Err(Bad::Malformed);
            }
            if length >= 126 {
                let n = if length == 126 { 2 } else { 8 };
                if b.len() < 2 + n {
                    return Ok(None);
                }
                length = b[2..2 + n].iter().try_fold(0usize, |l, b| l.checked_mul(256).map(|l| l + *b as usize)).ok_or(Bad::TooLarge)?;
                i += n;
            }
            if length > LONGEST {
                return Err(Bad::TooLarge);
            }
            if b.len() < i + 4 + length {
                return Ok(None);
            }
            let mask: [u8; 4] = [b[i], b[i + 1], b[i + 2], b[i + 3]];
            let body: Vec<u8> = b[i + 4..i + 4 + length].iter().enumerate().map(|(k, c)| c ^ mask[k & 3]).collect();
            self.buf.drain(..i + 4 + length);
            let whole = match opcode {
                0 => {
                    let (o, p, mut d) = self.parts.take().ok_or(Bad::Malformed)?;
                    if d.len() + body.len() > LONGEST {
                        return Err(Bad::TooLarge);
                    }
                    d.extend(body);
                    (o, p, d)
                }
                1 | 2 if self.parts.is_none() => (opcode, packed, body),
                8 => return Ok(Some(Said::Close)),
                9 => return Ok(Some(Said::Ping(body))),
                10 => return Ok(Some(Said::Other)),
                _ => return Err(Bad::Malformed),
            };
            if !last {
                self.parts = Some(whole);
                continue;
            }
            let (opcode, packed, mut d) = whole;
            if packed {
                d = sys::unpacked_message(&d, LONGEST).ok_or(Bad::Malformed)?;
            }
            return if opcode == 1 { String::from_utf8(d).map(|s| Some(Said::Text(s))).map_err(|_| Bad::Malformed) } else { Ok(Some(Said::Other)) };
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn one(s: &str) -> Result<Option<Request>, Bad> {
        Requests(s.into()).next()
    }

    #[test]
    fn requests() {
        let mut p = Requests(b"GET /a%20b?x=1&y=2 HTTP/1.1\r\nHost: mac.example.ts.net\r\nCook".to_vec());
        assert_eq!(p.next(), Ok(None));
        p.0.extend(b"ie: a=1; carterm=abc\r\n\r\nPOST /api/pair HTTP/1.1\r\nContent-Length: 4\r\n\r\n{\"");
        let r = p.next().unwrap().unwrap();
        assert_eq!((r.method.as_str(), r.path.as_str(), r.header("host")), ("GET", "/a b", "mac.example.ts.net"));
        assert_eq!((r.cookie("carterm"), r.cookie("b"), r.asked("y"), r.asked("z")), (Some("abc"), None, Some("2"), None));
        assert_eq!(p.next(), Ok(None));
        p.0.extend(b"}1rest");
        assert_eq!(p.next().unwrap().unwrap().body, b"{\"}1");
        assert_eq!(p.0, b"rest");
        // With cookies of others: a great many, and bytes that are no text.
        let mut p = Requests([&b"GET / HTTP/1.1\r\nCookie: x=\xe9; y="[..], &[b'y'; 40_000], b"; carterm=abc\r\n\r\n"].concat());
        assert_eq!(p.next().unwrap().unwrap().cookie("carterm"), Some("abc"));
    }

    #[test]
    fn requests_that_are_none() {
        let long = format!("GET /{}", "x".repeat(HEAD));
        for s in [
            "GET / HTTP/1.0\r\n\r\n", "GET  HTTP/1.1\r\n\r\n", "GET http://x/ HTTP/1.1\r\n\r\n", "GET / HTTP/1.1\r\nno colon\r\n\r\n", "GET / HTTP/1.1\r\nA: 1\r\n folded\r\n\r\n",
            "GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n", "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n", "POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n",
            "POST / HTTP/1.1\r\nContent-Length: 5000\r\n\r\n", "POST / HTTP/1.1\r\nContent-Length: 99999999999999999999999\r\n\r\n", "GET /%f HTTP/1.1\r\n\r\n", "GET /%ff HTTP/1.1\r\n\r\n", &long,
        ] {
            assert!(one(s).is_err(), "{s:.80}");
        }
        // All that a network says of its members is longer than anything else that is sent here.
        assert!(matches!(one("POST /api/join HTTP/1.1\r\nContent-Length: 5000\r\n\r\n"), Ok(None)));
        assert!(one(&format!("POST /api/join HTTP/1.1\r\nContent-Length: {}\r\n\r\n", LIST + 1)).is_err());
    }

    fn all(m: &mut Messages) -> Vec<Result<Option<Said>, Bad>> {
        let mut v = vec![];
        loop {
            let r = m.next();
            let over = !matches!(r, Ok(Some(_)));
            v.push(r);
            if over {
                return v;
            }
        }
    }
    fn text(s: &str) -> Result<Option<Said>, Bad> {
        Ok(Some(Said::Text(s.into())))
    }

    /// The example of RFC 6455 §1.3 and those of §5.7.
    #[test]
    fn messages() {
        assert_eq!(accept("dGhlIHNhbXBsZSBub25jZQ=="), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=");
        assert_eq!(Message::text("Hello").frame(None), b"\x81\x05Hello");
        assert_eq!(Message::output(1, &[0; 254]).frame(None)[..4], [0x82, 126, 1, 0]);
        assert_eq!(Message::output(1, &[0; 65534]).frame(None)[..10], [0x82, 127, 0, 0, 0, 0, 0, 1, 0, 0]);
        let hello = [0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58];
        let mut m = Messages::new(vec![], false);
        for b in &hello[..10] {
            m.buf.push(*b);
            assert_eq!(m.next(), Ok(None));
        }
        m.buf.extend([hello[10], 0x89, 0x80, 1, 2, 3, 4]);
        // In two parts, a ping between them.
        m.buf.extend([0x01, 0x82, 0, 0, 0, 0, 0x61, 0x62, 0x89, 0x80, 0, 0, 0, 0, 0x80, 0x81, 0, 0, 0, 0, 0x63]);
        assert_eq!(all(&mut m), [text("Hello"), Ok(Some(Said::Ping(vec![]))), Ok(Some(Said::Ping(vec![]))), text("abc"), Ok(None)]);
    }

    #[test]
    fn messages_that_are_none() {
        let bad: [&[u8]; 13] = [
            &[0x81, 5, 0x48], &[0xc1, 0x80, 0, 0, 0, 0], &[0x80, 0x80, 0, 0, 0, 0], &[0x83, 0x80, 0, 0, 0, 0], &[0x09, 0x80, 0, 0, 0, 0], &[0x89, 0xfe, 1, 0, 0, 0, 0, 0],
            &[0x82, 0xff, 0, 0, 0, 0, 0, 0x60, 0, 0], &[0x82, 0xff, 0xff, 0, 0, 0, 0, 0, 0, 0], &[0x81, 0x81, 0, 0, 0, 0, 0xff],
            // Not when it was agreed on either.
            &[0xc9, 0x80, 0, 0, 0, 0], &[0xc0, 0x80, 0, 0, 0, 0], &[0xa1, 0x80, 0, 0, 0, 0], &[0xc1, 0x81, 0, 0, 0, 0, 0xff],
        ];
        for (i, b) in bad.iter().enumerate() {
            assert!(Messages::new(b.to_vec(), i > 8).next().is_err(), "{i}");
        }
    }

    #[test]
    fn packed_messages() {
        for (offer, taken) in [
            ("permessage-deflate", true), ("permessage-deflate; client_max_window_bits", true), ("x-webkit-deflate-frame, permessage-deflate; client_max_window_bits=12", true),
            ("", false), ("permessage-deflate; server_max_window_bits=10", false), ("permessage-deflate; server_no_context_takeover", false),
            ("permessage-deflate; server_max_window_bits=10, permessage-deflate", true),
        ] {
            assert_eq!(packs(offer), taken, "{offer}");
        }
        // Short ones and packed ones go as they are.
        let (mut p, long) = (Packer::new(), Message::text(vec![0x61; 200]));
        let b = long.frame(Some(&mut p));
        assert!(b[0] == 0xc1 && b.len() < 20);
        assert_eq!(Message::text("abc").frame(Some(&mut p)), b"\x81\x03abc");
        assert_eq!(Message { packed: true, ..long }.frame(Some(&mut p)).len(), 204);
        // From the browser, in one part and in two.
        let hello = [0xf2, 0x48, 0xcd, 0xc9, 0xc9, 0x07, 0x00];
        let b = [&[0xc1, 0x87, 0, 0, 0, 0][..], &hello, &[0x41, 0x83, 0, 0, 0, 0], &hello[..3], &[0x80, 0x84, 0, 0, 0, 0], &hello[3..]].concat();
        assert_eq!(all(&mut Messages::new(b, true)), [text("Hello"), text("Hello"), Ok(None)]);
    }

    /// Whatever comes in, there is an end to it.
    #[test]
    fn noise() {
        for i in 0..20_000u32 {
            let b: [u8; 40] = sys::random();
            let mut m = Messages::new(b[..(i % 40) as usize].to_vec(), i % 2 == 0);
            // More of them get past the beginning.
            if m.buf.len() > 1 {
                m.buf[0] &= 0xcf;
                m.buf[1] = m.buf[1] & 0x07 | 0x80;
            }
            all(&mut m);
            let signs = b"GET /%2 HTTP/1.1\r\n\r\n: ,Host0";
            let _ = one(&format!("GET /{}\r\n\r\n", b.iter().map(|b| signs[*b as usize % signs.len()] as char).collect::<String>()));
        }
    }
}
