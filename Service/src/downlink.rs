//! What goes to one device, and when (technical-design.md §21.3): a picture of the terminal and
//! then what it prints, as fast as the device says it keeps up. What it cannot keep up with is
//! left out, and a new picture sent in its place. Times are in seconds.
use std::collections::VecDeque;

/// Sent and not yet confirmed, and waiting to be sent: at most. Both shrink until what is sent
/// waits no longer than `DELAY` on its way, or typing would be seen late while output pours.
const WINDOW: usize = 128 << 10;
const QUEUE: usize = 128 << 10;
const LEAST: usize = 8 << 10;
const DELAY: f64 = 0.35;
/// Bytes a second, on average.
const RATE: f64 = 200_000.0;
const INTERVAL: f64 = 1.0 / 30.0;
/// No output, or no new size, for this long: it has come to rest.
const QUIET: f64 = 0.15;
/// While output keeps pouring, the screen this often.
const PICTURE_EVERY: f64 = 1.0;

#[derive(Debug, PartialEq)]
pub enum Step {
    /// Look again after so many seconds; None: when something happens.
    Wait(Option<f64>),
    Send(Vec<u8>),
    /// Take a picture and say `began`. `brief`: only the screen; the history follows when the
    /// output has come to rest.
    Picture { brief: bool },
}

/// Why the next thing to send is a picture.
#[derive(Clone, Copy, PartialEq)]
enum Need {
    First,
    Flood,
    Resized,
    History,
    Failed,
}

pub struct Downlink {
    queue: VecDeque<u8>,
    /// On their way, the oldest first: bytes, and since when.
    flying: VecDeque<(usize, f64)>,
    in_flight: usize,
    window: usize,
    narrowed_at: f64,
    /// There and back, when nothing waits.
    trip: f64,
    need: Option<Need>,
    generation: u32,
    asked: bool,
    is_brief: bool,
    changed: f64,
    sent: f64,
    pictured: f64,
    credit: f64,
    credit_at: f64,
}

impl Downlink {
    pub fn new() -> Downlink {
        Downlink {
            queue: VecDeque::new(), flying: VecDeque::new(), in_flight: 0, window: WINDOW / 2, narrowed_at: -1.0, trip: f64::INFINITY, need: Some(Need::First),
            generation: 0, asked: false, is_brief: false, changed: 0.0, sent: -1.0, pictured: -1000.0, credit: WINDOW as f64, credit_at: 0.0,
        }
    }

    /// A picture is being taken: what the terminal prints after it comes with this number.
    pub fn began(&mut self) -> u32 {
        self.generation += 1;
        self.asked = true;
        self.need = None;
        self.queue.clear();
        self.generation
    }
    /// The picture, `bytes` long on its way. false: it is too old to be sent.
    pub fn picture_ready(&mut self, g: u32, bytes: usize, brief: bool, now: f64) -> bool {
        if g != self.generation || !self.asked {
            return false;
        }
        self.asked = false;
        self.is_brief = brief;
        self.fly(bytes, now);
        self.pictured = now;
        self.refill(now);
        self.credit -= bytes as f64;
        true
    }
    pub fn picture_failed(&mut self, g: u32, now: f64) {
        if g == self.generation && self.asked {
            self.asked = false;
            self.need = Some(Need::Failed);
            self.changed = now;
        }
    }

    pub fn add(&mut self, d: &[u8], g: u32, now: f64) {
        if g != self.generation {
            return;
        }
        self.changed = now;
        if !matches!(self.need, None | Some(Need::History)) {
            return;
        }
        self.queue.extend(d);
        if self.queue.len() > QUEUE.min((2 * self.window).max(32 << 10)) {
            self.queue = VecDeque::new();
            self.need = Some(Need::Flood);
        }
    }

    /// The terminal has another grid, or is another one.
    pub fn resized(&mut self, now: f64) {
        self.changed = now;
        self.queue.clear();
        // Bytes of the picture that is being taken are of the old grid.
        self.generation += 1;
        self.asked = false;
        self.need = Some(Need::Resized);
    }
    /// The main screen has come back and was never sent.
    pub fn main_screen_missing(&mut self, now: f64) {
        if self.need.is_none() {
            self.need = Some(Need::History);
            self.changed = now;
        }
    }

    pub fn confirmed(&mut self, bytes: usize, now: f64) {
        let mut left = bytes;
        self.in_flight = self.in_flight.saturating_sub(left);
        while left > 0 && let Some(f) = self.flying.front_mut() {
            if f.0 > left {
                f.0 -= left;
                break;
            }
            let (bytes, at) = *f;
            left -= bytes;
            self.flying.pop_front();
            let took = now - at;
            self.trip = self.trip.min(took);
            if took > self.trip + DELAY {
                // What was sent before the last change says nothing about it.
                if at >= self.narrowed_at {
                    self.window = LEAST.max((self.window as f64 * (self.trip + DELAY) / took) as usize);
                    self.narrowed_at = now;
                }
            } else if took < self.trip + DELAY / 2.0 {
                self.window = WINDOW.min(self.window + bytes);
            }
        }
    }
    /// Another connection: of what is on its way, only so much is sent again.
    pub fn resumed(&mut self, bytes: usize, now: f64) {
        self.flying.clear();
        self.in_flight = 0;
        self.trip = f64::INFINITY;
        if bytes > 0 {
            self.fly(bytes, now);
        }
    }
    fn fly(&mut self, bytes: usize, now: f64) {
        self.in_flight += bytes;
        self.flying.push_back((bytes, now));
    }

    pub fn next(&mut self, now: f64) -> Step {
        if self.asked {
            return Step::Wait(None);
        }
        let calm = self.changed + QUIET - now;
        if self.need.is_none() && self.is_brief && self.queue.is_empty() {
            self.need = Some(Need::History);
        }
        match self.need {
            Some(Need::First) => return Step::Picture { brief: false },
            Some(Need::Flood) => {
                // Behind what is still on its way it would only be late.
                if self.in_flight > self.window / 2 {
                    return Step::Wait(None);
                }
                if calm <= 0.0 {
                    return Step::Picture { brief: false };
                }
                let due = self.pictured + PICTURE_EVERY - now;
                return if due <= 0.0 { Step::Picture { brief: true } } else { Step::Wait(Some(calm.min(due))) };
            }
            Some(Need::Resized | Need::Failed) => return if calm <= 0.0 { Step::Picture { brief: false } } else { Step::Wait(Some(calm)) },
            // A spinner never rests.
            Some(Need::History) if calm <= 0.0 || now >= self.pictured + 5.0 * PICTURE_EVERY => return Step::Picture { brief: false },
            _ => {}
        }
        if self.queue.is_empty() {
            return Step::Wait((self.need == Some(Need::History)).then_some(calm));
        }
        if self.in_flight >= self.window {
            return Step::Wait(None);
        }
        self.refill(now);
        let pause = (self.sent + INTERVAL - now).max(if self.credit > 0.0 { 0.0 } else { -self.credit / RATE + 0.001 });
        if pause > 0.0005 {
            return Step::Wait(Some(pause));
        }
        let d: Vec<u8> = self.queue.drain(..self.queue.len().min(self.window - self.in_flight)).collect();
        self.sent = now;
        self.fly(d.len(), now);
        self.credit -= d.len() as f64;
        Step::Send(d)
    }

    fn refill(&mut self, now: f64) {
        self.credit = (WINDOW as f64).min(self.credit + (now - self.credit_at).max(0.0) * RATE);
        self.credit_at = now;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const PICTURE: Step = Step::Picture { brief: false };

    /// Output that never ends over a line of `rate` bytes a second and `trip` seconds there and
    /// back: how late the phone sees things once that has settled, how much of the line is used,
    /// and the window.
    fn pour(rate: f64, trip: f64) -> (f64, f64, usize) {
        let (mut l, mut line, mut free, mut late, mut sent, mut g, mut t) = (Downlink::new(), vec![], 0f64, 0f64, 0, 0, 0.0);
        while t < 30.0 {
            line.retain(|(bytes, at, from): &(usize, f64, f64)| {
                if *at <= t {
                    l.confirmed(*bytes, t);
                    late = if t > 10.0 { late.max(t - from) } else { late };
                }
                *at > t
            });
            let mut put = |n: usize| {
                free = free.max(t) + n as f64 / rate;
                line.push((n, free + trip, t));
                sent += if t > 10.0 { n } else { 0 };
            };
            if g > 0 {
                l.add(&[0x61; 3000], g, t);
            }
            loop {
                match l.next(t) {
                    Step::Send(d) => put(d.len()),
                    Step::Picture { brief } => {
                        g = l.began();
                        if l.picture_ready(g, 3000, brief, t) {
                            put(3000);
                        }
                    }
                    Step::Wait(_) => break,
                }
            }
            t += 0.004;
        }
        (late, sent as f64 / 20.0 / rate, l.window)
    }

    /// A slow line is not filled with what would be late, a fast one is not held back.
    #[test]
    fn latency() {
        for (rate, trip) in [(20_000.0, 0.15), (60_000.0, 0.12), (60_000.0, 0.03), (150_000.0, 0.3)] {
            let r = pour(rate, trip);
            assert!(r.0 < trip + 0.8 && r.1 > 0.4, "{rate} {trip}: {r:?}");
        }
        let fast = pour(5_000_000.0, 0.03);
        assert!(fast.0 < 0.1 && fast.2 == 128 << 10, "{fast:?}");
    }

    /// A link whose first picture (1000 bytes) is on the phone.
    fn open() -> (Downlink, u32) {
        let (mut l, t) = (Downlink::new(), 10.0);
        assert_eq!(l.next(t), PICTURE);
        let g = l.began();
        assert_eq!(l.next(t), Step::Wait(None));
        assert!(l.picture_ready(g, 1000, false, t));
        l.confirmed(1000, t);
        (l, g)
    }
    fn waits(l: &mut Downlink, now: f64, want: f64) {
        let Step::Wait(Some(s)) = l.next(now) else { panic!("no wait") };
        assert!((s - want).abs() < 0.001, "{s}");
    }

    #[test]
    fn output_goes_at_once_and_then_in_batches() {
        let (mut l, g) = open();
        assert_eq!(l.next(11.0), Step::Wait(None));
        l.add(b"a", g, 11.0);
        assert_eq!(l.next(11.0), Step::Send(b"a".to_vec()));
        l.add(b"b", g, 11.01);
        waits(&mut l, 11.01, 1.0 / 30.0 - 0.01);
        l.add(b"c", g, 11.02);
        assert_eq!(l.next(11.04), Step::Send(b"bc".to_vec()));
    }

    /// What was printed while the picture was taken follows it; what belongs to another does not.
    #[test]
    fn nothing_is_lost_beside_the_picture() {
        let mut l = Downlink::new();
        let (old, g) = (l.began(), l.began());
        l.add(b"old", old, 1.0);
        l.add(b"new", g, 1.0);
        assert_eq!(l.next(1.0), Step::Wait(None));
        assert!(!l.picture_ready(old, 10, false, 1.0));
        assert!(l.picture_ready(g, 10, false, 1.0));
        assert_eq!(l.next(1.1), Step::Send(b"new".to_vec()));
    }

    #[test]
    fn a_phone_that_does_not_keep_up() {
        let (mut l, g) = open();
        let b = [0x61; 60_000];
        l.add(&b, g, 11.0);
        assert_eq!(l.next(11.0), Step::Send(b.to_vec()));
        l.add(&b, g, 11.5);
        assert_eq!(l.next(11.5), Step::Send(b[..6536].to_vec()));
        // 64 kB unconfirmed: the rest waits, and then is left out.
        l.add(&b, g, 12.0);
        assert_eq!(l.next(12.0), Step::Wait(None));
        l.add(&b, g, 12.1);
        assert_eq!(l.next(13.0), Step::Wait(None));
        l.confirmed(66536, 10.0);
        assert_eq!(l.next(13.0), PICTURE);
    }

    /// The connection was lost, and is there again: what has arrived holds nothing back.
    #[test]
    fn another_connection() {
        let (mut l, g) = open();
        let b = [0x61; 66536];
        l.add(&b, g, 11.0);
        assert_eq!(l.next(11.0), Step::Send(b.to_vec()));
        l.add(&b[..1000], g, 12.0);
        assert!(l.next(12.0) == Step::Wait(None));
        l.resumed(64000, 20.0);
        assert_eq!(l.next(20.0), Step::Send(b[..1000].to_vec()));
        l.resumed(0, 21.0);
        l.add(&b, g, 21.0);
        assert!(l.next(21.0) == Step::Send(b.to_vec()));
    }

    /// While output keeps pouring: the screen once a second, and everything once it rests.
    #[test]
    fn a_flood() {
        let (mut l, g) = open();
        l.add(&[0; 200_000], g, 10.1);
        waits(&mut l, 10.1, 0.15);
        l.add(&[0; 1000], g, 10.95);
        assert!(matches!(l.next(10.95), Step::Wait(_)));
        l.add(&[0; 1000], g, 11.01);
        assert_eq!(l.next(11.01), Step::Picture { brief: true });
        let g = l.began();
        assert!(l.picture_ready(g, 5000, true, 11.02));
        l.confirmed(5000, 10.0);
        assert!(matches!(l.next(11.02), Step::Wait(Some(s)) if s > 0.1));
        assert_eq!(l.next(11.2), PICTURE);
        let g = l.began();
        assert!(l.picture_ready(g, 5000, false, 11.2));
        assert_eq!(l.next(12.0), Step::Wait(None));
    }

    /// Never more than so much on average, however fast the phone is.
    #[test]
    fn the_rate() {
        let ((mut l, mut g), mut sent, mut t) = (open(), 0, 11.0);
        while t < 21.0 {
            l.add(&[0; 3000], g, t);
            let n = match l.next(t) {
                Step::Send(d) => d.len(),
                Step::Picture { brief } => {
                    g = l.began();
                    assert!(l.picture_ready(g, 5000, brief, t));
                    5000
                }
                Step::Wait(_) => 0,
            };
            sent += n;
            l.confirmed(n, 10.0);
            t += 0.005;
        }
        assert!(sent > 1_500_000 && sent < 2_300_000, "{sent}");
    }

    #[test]
    fn another_grid() {
        let (mut l, g) = open();
        l.resized(11.0);
        l.add(b"cut for the old one", g, 11.0);
        l.resized(11.1);
        waits(&mut l, 11.1, 0.15);
        assert_eq!(l.next(11.3), PICTURE);
        let g = l.began();
        // Again, while that one is being taken.
        l.resized(11.31);
        assert!(!l.picture_ready(g, 10, false, 11.32));
        assert_eq!(l.next(11.5), PICTURE);
        let g = l.began();
        l.picture_failed(g, 11.5);
        assert_eq!(l.next(11.7), PICTURE);
    }
}
