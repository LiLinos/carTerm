//! A page on a device (technical-design.md §23.8, step 3), from when it connects until it has
//! been away for a while: what is to be sent to it, in order, by a thread for each connection.
use crate::downlink::{Downlink, Step};
use crate::http::Message;
use crate::sys::{self, Packer};
use std::collections::{BTreeMap, VecDeque};
use std::io::Write;
use std::net::{Shutdown, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering::SeqCst};
use std::sync::{Arc, Condvar, Mutex, OnceLock};
use std::time::{Duration, Instant};

/// Messages that a device has not confirmed are kept, for when it comes back.
const KEPT: usize = 2 << 20;

pub fn seconds() -> f64 {
    static FROM: OnceLock<Instant> = OnceLock::new();
    // `Downlink` starts before zero.
    FROM.get_or_init(Instant::now).elapsed().as_secs_f64()
}

/// The device looks at this tab.
#[derive(Clone, Debug, PartialEq)]
pub struct Open {
    pub tab: String,
    pub lines: i64,
    pub grid: Option<(i64, i64)>,
    pub marks: bool,
}

/// One tab on its way to the device. `id`: a number for this very look at it.
pub struct Stream {
    pub id: u32,
    link: Downlink,
}

/// A picture is wanted, for a stream.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Wanted {
    pub stream: u8,
    pub id: u32,
    pub generation: u32,
    pub brief: bool,
}

struct Out {
    m: Arc<Message>,
    /// One of these that still waits is replaced by the next.
    latest: bool,
    /// Counted by both sides.
    counts: bool,
}

#[derive(Default)]
struct Now {
    socket: Option<TcpStream>,
    /// Which connection it is; those before it have nothing more to say.
    turn: u32,
    over: bool,
    parted: Option<Instant>,
    out: VecDeque<Out>,
    /// How many were sent, and the last of them.
    count: u64,
    kept: VecDeque<Arc<Message>>,
    bytes: usize,
    streams: BTreeMap<u8, Stream>,
    opens: BTreeMap<u8, Open>,
}

pub struct Peer {
    pub id: u32,
    pub device: String,
    pub name: String,
    /// Tells it from others when it comes back.
    pub token: String,
    /// Its browser is on this machine.
    near: AtomicBool,
    now: Mutex<Now>,
    more: Condvar,
}

impl Now {
    fn queue(&mut self, m: Message) {
        self.out.push_back(Out { m: Arc::new(m), latest: false, counts: true });
    }
    /// The first so many have arrived.
    fn arrived(&mut self, got: u64) {
        while self.count - (self.kept.len() as u64) < got {
            let Some(m) = self.kept.pop_front() else { return };
            self.bytes -= m.body.len();
        }
    }
    fn sent(&mut self, o: &Out) {
        if !o.counts {
            return;
        }
        self.count += 1;
        self.bytes += o.m.body.len();
        self.kept.push_back(o.m.clone());
        while self.bytes > KEPT {
            let Some(m) = self.kept.pop_front() else { return };
            self.bytes -= m.body.len();
        }
    }
    /// What the streams have to send now; how long until they may have, and the pictures they want.
    fn step(&mut self) -> (Option<f64>, Vec<Wanted>) {
        let (now, mut wait, mut wanted) = (seconds(), None::<f64>, vec![]);
        for (n, s) in &mut self.streams {
            loop {
                match s.link.next(now) {
                    Step::Send(b) => self.out.push_back(Out { m: Arc::new(Message::output(*n, &b)), latest: false, counts: true }),
                    Step::Picture { brief } => wanted.push(Wanted { stream: *n, id: s.id, generation: s.link.began(), brief }),
                    Step::Wait(w) => {
                        wait = match (wait, w) {
                            (Some(a), Some(b)) => Some(a.min(b)),
                            (a, b) => a.or(b),
                        };
                        break;
                    }
                }
            }
        }
        (wait, wanted)
    }
}

impl Peer {
    pub fn new(id: u32, device: String, name: String) -> Arc<Peer> {
        Arc::new(Peer { id, device, name, token: sys::hex(&sys::random::<16>()), near: AtomicBool::new(false), now: Mutex::default(), more: Condvar::new() })
    }

    fn change<R>(&self, f: impl FnOnce(&mut Now) -> R) -> R {
        let r = f(&mut self.now.lock().unwrap());
        self.more.notify_all();
        r
    }
    fn link(&self, stream: u8, id: u32, f: impl FnOnce(&mut Downlink, f64)) {
        self.change(|n| if let Some(s) = n.streams.get_mut(&stream).filter(|s| s.id == id) { f(&mut s.link, seconds()) });
    }

    // What it is to be told.

    pub fn send(&self, m: Message) {
        self.change(|n| n.queue(m));
    }
    /// How things stand: only the latest matters.
    pub fn stands(&self, m: Message) {
        self.change(|n| {
            n.out.retain(|o| !o.latest);
            n.out.push_back(Out { m: Arc::new(m), latest: true, counts: true });
        });
    }
    /// Beside the messages: an answer to the browser itself.
    pub fn control(&self, opcode: u8, body: Vec<u8>) {
        self.change(|n| n.out.push_back(Out { m: Arc::new(Message { opcode, body, packed: false }), latest: false, counts: false }));
    }

    pub fn begin(&self, stream: u8, id: u32) {
        self.change(|n| n.streams.insert(stream, Stream { id, link: Downlink::new() }));
    }
    pub fn end(&self, stream: u8, id: u32) {
        self.change(|n| if n.streams.get(&stream).is_some_and(|s| s.id == id) { n.streams.remove(&stream); });
    }
    pub fn output(&self, stream: u8, id: u32, generation: u32, b: &[u8]) {
        self.link(stream, id, |l, now| l.add(b, generation, now));
    }
    pub fn resized(&self, stream: u8, id: u32) {
        self.link(stream, id, |l, now| l.resized(now));
    }
    pub fn main_screen_missing(&self, stream: u8, id: u32) {
        self.link(stream, id, |l, now| l.main_screen_missing(now));
    }
    pub fn failed(&self, stream: u8, id: u32, generation: u32) {
        self.link(stream, id, |l, now| l.picture_failed(generation, now));
    }
    /// `head` goes right before the picture, and nothing that comes after it overtakes it.
    pub fn picture(&self, w: Wanted, head: Vec<u8>, b: &[u8]) {
        let m = Message::picture(w.stream, b);
        self.change(|n| {
            let Some(s) = n.streams.get_mut(&w.stream).filter(|s| s.id == w.id) else { return };
            if s.link.picture_ready(w.generation, m.body.len() - 2, w.brief, seconds()) {
                n.queue(Message::text(head));
                n.queue(m);
            }
        });
    }

    // What it says.

    /// So many bytes of the stream are on its screen.
    pub fn confirmed(&self, stream: u8, bytes: usize) {
        self.change(|n| if let Some(s) = n.streams.get_mut(&stream) { s.link.confirmed(bytes, seconds()) });
    }
    pub fn got(&self, messages: u64) {
        self.now.lock().unwrap().arrived(messages);
    }
    pub fn opens(&self) -> BTreeMap<u8, Open> {
        self.now.lock().unwrap().opens.clone()
    }
    pub fn looks<R>(&self, f: impl FnOnce(&mut BTreeMap<u8, Open>) -> R) -> R {
        f(&mut self.now.lock().unwrap().opens)
    }

    // Connections.

    pub fn is_here(&self) -> bool {
        self.now.lock().unwrap().socket.is_some()
    }
    pub fn is_near(&self) -> bool {
        self.near.load(SeqCst)
    }
    pub fn comes(&self, near: bool) {
        self.near.store(near, SeqCst);
    }
    /// Since when it has been away.
    pub fn parted(&self) -> Option<Instant> {
        self.now.lock().unwrap().parted
    }
    /// It has got so many messages, and wants the others.
    pub fn can_resume(&self, got: u64) -> bool {
        let n = self.now.lock().unwrap();
        !n.over && got <= n.count && got >= n.count - n.kept.len() as u64
    }
    /// Another connection is this one's from now on. `resumed`: after so many messages. Returns
    /// which it is.
    pub fn connect(&self, socket: &TcpStream, resumed: Option<u64>) -> u32 {
        self.change(|n| {
            if let Some(old) = n.socket.take() {
                let _ = old.shutdown(Shutdown::Both);
            }
            n.turn += 1;
            n.socket = socket.try_clone().ok();
            n.parted = None;
            n.out.retain(|o| o.counts);
            if let Some(got) = resumed {
                n.arrived(got);
                n.count = got;
                n.bytes = 0;
                for m in std::mem::take(&mut n.kept).into_iter().rev() {
                    n.out.push_front(Out { m, latest: false, counts: true });
                }
                let now = seconds();
                for (k, s) in &mut n.streams {
                    let left = n.out.iter().filter(|o| o.m.opcode == 2 && o.m.body.get(1) == Some(k)).map(|o| o.m.body.len() - 2).sum();
                    s.link.resumed(left, now);
                }
            }
            let hello = serde_json::json!({ "t": "hello", "peer": self.token, "resumed": resumed.is_some(), "opens": n.opens.keys().collect::<Vec<_>>() });
            n.out.push_front(Out { m: Arc::new(Message::text(hello.to_string())), latest: false, counts: false });
            n.turn
        })
    }
    /// That connection is over. false: another had taken its place already.
    pub fn part(&self, turn: u32) -> bool {
        self.change(|n| {
            if n.turn != turn || n.socket.is_none() {
                return false;
            }
            if let Some(s) = n.socket.take() {
                let _ = s.shutdown(Shutdown::Both);
            }
            n.parted = Some(Instant::now());
            true
        })
    }
    /// It does not come back.
    pub fn leave(&self) {
        self.change(|n| {
            n.over = true;
            n.streams.clear();
            if let Some(s) = n.socket.take() {
                let _ = s.shutdown(Shutdown::Both);
            }
        });
    }

    /// Sends, until the connection is over.
    pub fn write(&self, turn: u32, mut socket: TcpStream, packs: bool, want: impl Fn(&Peer, Wanted)) {
        let mut packer = packs.then(Packer::new);
        let mut now = self.now.lock().unwrap();
        while now.turn == turn && now.socket.is_some() && !now.over {
            if let Some(o) = now.out.pop_front() {
                now.sent(&o);
                drop(now);
                if socket.write_all(&o.m.frame(packer.as_mut())).is_err() {
                    // Whoever reads from it sees the end.
                    let _ = socket.shutdown(Shutdown::Both);
                    return;
                }
                now = self.now.lock().unwrap();
                continue;
            }
            let (wait, wanted) = now.step();
            if !wanted.is_empty() {
                drop(now);
                wanted.into_iter().for_each(|w| want(self, w));
                now = self.now.lock().unwrap();
            } else if now.out.is_empty() {
                now = match wait {
                    Some(s) => self.more.wait_timeout(now, Duration::from_secs_f64(s.max(0.001))).unwrap().0,
                    None => self.more.wait(now).unwrap(),
                };
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Read;
    use std::net::TcpListener;
    use std::thread;

    /// A connection: the device's end, and which it is.
    fn connect(p: &Arc<Peer>, resumed: Option<u64>) -> TcpStream {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let device = TcpStream::connect(l.local_addr().unwrap()).unwrap();
        let s = l.accept().unwrap().0;
        let (turn, p, q, mut end) = (p.connect(&s, resumed), p.clone(), p.clone(), s.try_clone().unwrap());
        thread::spawn(move || {
            let _ = end.read(&mut [0]);
            q.part(turn);
        });
        thread::spawn(move || {
            p.write(turn, s, false, |p, w| {
                // What is printed while the picture is taken comes after it.
                p.output(w.stream, w.id, w.generation, b"after");
                p.picture(w, b"{}".to_vec(), b"picture");
            });
        });
        device
    }
    /// The next message; bytes after their kind and stream.
    fn next(s: &mut TcpStream) -> String {
        let mut h = [0; 2];
        s.read_exact(&mut h).unwrap();
        let mut b = vec![0; h[1] as usize];
        s.read_exact(&mut b).unwrap();
        String::from_utf8(if h[0] == 0x82 { b.split_off(2) } else { b }).unwrap()
    }

    #[test]
    fn it_comes_back_to_where_it_was() {
        let p = Peer::new(1, "d".into(), "iPhone".into());
        let mut s = connect(&p, None);
        let hello = |r: bool| format!(r#"{{"opens":[],"peer":"{}","resumed":{r},"t":"hello"}}"#, p.token);
        assert_eq!(next(&mut s), hello(false));
        p.begin(3, 7);
        assert_eq!([next(&mut s), next(&mut s), next(&mut s)], ["{}", "picture", "after"]);
        p.send(Message::text("four"));
        p.stands(Message::text("five"));
        assert_eq!([next(&mut s), next(&mut s)], ["four", "five"]);
        drop(s);
        assert!((0..200).any(|_| { thread::sleep(Duration::from_millis(5)); !p.is_here() }));
        // It has seen three of them; two more, and one that is out of date by then.
        p.stands(Message::text("old"));
        p.stands(Message::text("new"));
        assert!(p.can_resume(3) && p.can_resume(0) && !p.can_resume(6));
        let mut s = connect(&p, Some(3));
        assert_eq!([next(&mut s), next(&mut s), next(&mut s), next(&mut s)], [hello(true), "four".into(), "five".into(), "new".into()]);
        p.got(5);
        assert!(!p.can_resume(4) && p.can_resume(6));
        // The old connection ends late: the new one stays.
        let old = connect(&p, Some(6));
        let mut s = connect(&p, Some(6));
        drop(old);
        assert_eq!(next(&mut s), hello(true));
        p.output(3, 7, 1, b"on");
        assert_eq!(next(&mut s), "on");
        assert!(p.is_here());
    }

    /// Of what nobody confirms, only so much is kept.
    #[test]
    fn it_was_away_too_long() {
        let p = Peer::new(1, "d".into(), "iPhone".into());
        let mut s = connect(&p, None);
        next(&mut s);
        let t = thread::spawn(move || _ = std::io::copy(&mut s, &mut std::io::sink()));
        (0..40).for_each(|_| p.send(Message::text(vec![0x61; 100_000])));
        assert!((0..400).any(|_| { thread::sleep(Duration::from_millis(5)); p.can_resume(40) }));
        assert!(!p.can_resume(19) && p.can_resume(20));
        p.leave();
        assert!(!p.can_resume(40));
        t.join().unwrap();
    }
}
