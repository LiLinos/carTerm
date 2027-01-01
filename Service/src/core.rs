//! A terminal without a picture: libghostty-vt, tag vt-1.1.0, through its C interface
//! (technical-design.md §23.5). It knows what a terminal shows for a front end that comes
//! later, and answers programs while nobody looks. The numbers are those of terminal.h.
use crate::status::{Board, Report};
use crate::wire::{Look, Size};
use std::collections::VecDeque;
use std::ffi::{c_int, c_void};
use std::ptr::{null, null_mut};
use std::time::Instant;

pub type Handle = *mut c_void;
unsafe extern "C" {
    fn ghostty_terminal_new(a: *const c_void, t: *mut Handle, cols: u16, rows: u16) -> c_int;
    fn ghostty_terminal_free(t: Handle);
    fn ghostty_terminal_set(t: Handle, option: c_int, value: *const c_void) -> c_int;
    fn ghostty_terminal_get(t: Handle, data: c_int, out: *mut c_void) -> c_int;
    fn ghostty_terminal_vt_write(t: Handle, p: *const u8, n: usize);
    fn ghostty_terminal_resize(t: Handle, cols: u16, rows: u16, w: u32, h: u32) -> c_int;
    fn ghostty_terminal_compress(t: Handle, mode: c_int, out: *mut c_int) -> c_int;
    fn ghostty_terminal_continuation_alloc(t: Handle, a: *const c_void, p: *mut *mut u8, n: *mut usize) -> c_int;
    fn ghostty_formatter_terminal_new(a: *const c_void, f: *mut Handle, t: Handle) -> c_int;
    fn ghostty_formatter_set(f: Handle, option: c_int, value: *const c_void) -> c_int;
    fn ghostty_formatter_format_alloc(f: Handle, a: *const c_void, p: *mut *mut u8, n: *mut usize) -> c_int;
    fn ghostty_formatter_free(f: Handle);
    fn ghostty_snapshot_encode_alloc(t: Handle, a: *const c_void, p: *mut *mut u8, n: *mut usize) -> c_int;
    fn ghostty_snapshot_decoder_new_buf(a: *const c_void, d: *mut Handle, p: *const u8, n: usize) -> c_int;
    fn ghostty_snapshot_decoder_decode(d: Handle, t: *mut Handle) -> c_int;
    fn ghostty_snapshot_decoder_free(d: Handle);
    fn ghostty_terminal_grid_ref(t: Handle, p: Point, r: *mut Place) -> c_int;
    fn ghostty_grid_ref_row(r: *const Place, row: *mut u64) -> c_int;
    fn ghostty_row_get(row: u64, data: c_int, out: *mut c_void) -> c_int;
    fn ghostty_free(a: *const c_void, p: *mut u8, n: usize);
}

/// What the library's calls back to us need; it keeps the address.
#[derive(Default)]
struct Own {
    answers: Vec<u8>,
    look: Look,
    size: Size,
    news: News,
}

/// What a program has said of itself (technical-design.md §5.9).
#[derive(Default)]
pub struct News {
    pub board: Board,
    /// 0 to 100; -1: under way (OSC 9;4).
    pub progress: Option<i8>,
    /// Since somebody looked.
    pub bell: bool,
    /// How many there were.
    pub bells: u32,
    /// What the shell runs, and since when, by its own marks (OSC 133); and what it ran before.
    pub runs: Option<(String, Instant)>,
    pub ran: VecDeque<Ran>,
    runs_ever: u64,
}
/// A command that has ended.
#[derive(Clone)]
pub struct Ran {
    /// Each has a larger one than the one before.
    pub n: u64,
    /// "": the shell does not say.
    pub command: String,
    pub code: Option<i32>,
    pub seconds: f64,
}

#[repr(C)]
struct Text(*const u8, usize);
#[repr(C)]
struct Point {
    tag: c_int,
    /// Before a union that is aligned to 8.
    _gap: u32,
    x: u16,
    y: u32,
    _room: u64,
}
#[repr(C)]
struct Place(*mut c_void, u16, u16);
/// From one place to another; a rectangle.
#[repr(C)]
struct Part(Place, Place, bool);
#[repr(C)]
struct Cells {
    rows: u16,
    cols: u16,
    width: u32,
    height: u32,
}

// SAFETY, for these: `own` is the box of the Core that is being written to.
unsafe extern "C" fn answer(_: Handle, own: *mut c_void, p: *const u8, n: usize) {
    unsafe { (*own.cast::<Own>()).answers.extend(std::slice::from_raw_parts(p, n)) }
}
unsafe extern "C" fn scheme(_: Handle, own: *mut c_void, out: *mut c_int) -> bool {
    unsafe { *out = (*own.cast::<Own>()).look.dark as c_int };
    true
}
unsafe extern "C" fn size(_: Handle, own: *mut c_void, out: *mut Cells) -> bool {
    let z = unsafe { (*own.cast::<Own>()).size };
    unsafe { *out = Cells { rows: z.rows, cols: z.cols, width: z.width / z.cols.max(1) as u32, height: z.height / z.rows.max(1) as u32 } };
    true
}
unsafe extern "C" fn name(_: Handle, own: *mut c_void) -> Text {
    let n = unsafe { &(*own.cast::<Own>()).look.name };
    Text(n.as_ptr(), n.len())
}
/// That it is there makes the terminal say that it knows the protocol (§5.9).
unsafe extern "C" fn status(_: Handle, own: *mut c_void, r: *const Status) {
    let text = |t: &Text| if t.0.is_null() { String::new() } else { String::from_utf8_lossy(unsafe { std::slice::from_raw_parts(t.0, t.1) }).into_owned() };
    let r = unsafe { &*r };
    let says = [&r.message, &r.title].map(text).into_iter().find(|t| !t.is_empty());
    unsafe { (*own.cast::<Own>()).news.board.apply(text(&r.id), Report { state: r.state, kind: r.kind, progress: (r.progress >= 0).then_some(r.progress), says }) }
}
#[repr(C)]
struct Status {
    state: c_int,
    kind: c_int,
    progress: i8,
    id: Text,
    app: Text,
    title: Text,
    message: Text,
}
unsafe extern "C" fn bell(_: Handle, own: *mut c_void) {
    let n = unsafe { &mut (*own.cast::<Own>()).news };
    (n.bell, n.bells) = (true, n.bells.wrapping_add(1));
}
unsafe extern "C" fn step(_: Handle, own: *mut c_void, s: *const Step) {
    let (n, s) = unsafe { (&mut (*own.cast::<Own>()).news, &*s) };
    match s.kind {
        // Its output begins; it has ended.
        3 => {
            let said = if s.command.0.is_null() { String::new() } else { String::from_utf8_lossy(unsafe { std::slice::from_raw_parts(s.command.0, s.command.1) }).into_owned() };
            n.runs = Some((said, Instant::now()));
        }
        4 => {
            let Some((command, since)) = n.runs.take() else { return };
            n.runs_ever += 1;
            n.ran.push_back(Ran { n: n.runs_ever, command, code: s.has_code.then_some(s.code), seconds: since.elapsed().as_secs_f64() });
            if n.ran.len() > 32 {
                n.ran.pop_front();
            }
        }
        _ => {}
    }
}
/// `GhosttyTerminalSemanticPrompt`.
#[repr(C)]
struct Step {
    kind: c_int,
    prompt: c_int,
    has_code: bool,
    code: i32,
    command: Text,
    error: Text,
}
unsafe extern "C" fn progress(_: Handle, own: *mut c_void, r: *const Progress) {
    let r = unsafe { &*r };
    // Removed, set, an error, under way, at rest.
    unsafe { (*own.cast::<Own>()).news.progress = match r.0 { 0 => None, 3 => Some(-1), _ => Some(r.1.max(0)) } }
}
#[repr(C)]
struct Progress(c_int, i8);

unsafe fn taken(p: *mut u8, n: usize) -> Vec<u8> {
    // SAFETY: from a call that has just succeeded.
    unsafe {
        let v = if p.is_null() { vec![] } else { std::slice::from_raw_parts(p, n).to_vec() };
        ghostty_free(null(), p, n);
        v
    }
}

pub struct Core {
    pub(crate) t: Handle,
    own: Box<Own>,
}
// SAFETY: used by one thread at a time (behind a lock).
unsafe impl Send for Core {}

/// Lines of history.
static LINES: usize = 50_000;

impl Core {
    pub fn new(z: Size) -> Core {
        // SAFETY: values are of the types that terminal.h gives for each option.
        unsafe {
            let mut t = null_mut();
            assert_eq!(ghostty_terminal_new(null(), &mut t, z.cols.max(1), z.rows.max(1)), 0);
            let mut c = Core { t, own: Box::default() };
            c.own.size = z;
            let (bytes, unfinished) = (usize::MAX, 1usize << 20);
            let own = &raw mut *c.own;
            c.set(1, own.cast_const().cast());
            c.set(2, answer as *const c_void);
            c.set(5, name as *const c_void);
            c.set(7, size as *const c_void);
            c.set(8, scheme as *const c_void);
            c.set(47, status as *const c_void);
            c.set(3, bell as *const c_void);
            c.set(31, progress as *const c_void);
            c.set(43, step as *const c_void);
            c.set(28, (&raw const bytes).cast());
            c.set(29, (&raw const LINES).cast());
            c.set(32, (&raw const unfinished).cast());
            c
        }
    }
    unsafe fn set(&self, option: c_int, value: *const c_void) {
        assert_eq!(unsafe { ghostty_terminal_set(self.t, option, value) }, 0, "option {option}");
    }
    /// A copy that answers nobody.
    fn copy(&self) -> Core {
        // SAFETY: the snapshot outlives the decoder.
        unsafe {
            let (mut p, mut n) = (null_mut(), 0);
            assert_eq!(ghostty_snapshot_encode_alloc(self.t, null(), &mut p, &mut n), 0);
            let b = taken(p, n);
            let (mut d, mut t) = (null_mut(), null_mut());
            assert_eq!(ghostty_snapshot_decoder_new_buf(null(), &mut d, b.as_ptr(), b.len()), 0);
            assert_eq!(ghostty_snapshot_decoder_decode(d, &mut t), 0);
            ghostty_snapshot_decoder_free(d);
            Core { t, own: Box::default() }
        }
    }
    pub fn write(&mut self, b: &[u8]) {
        // SAFETY: plain call.
        unsafe { ghostty_terminal_vt_write(self.t, b.as_ptr(), b.len()) }
    }
    /// What it has said to its program since the last time.
    pub fn answers(&mut self) -> Vec<u8> {
        std::mem::take(&mut self.own.answers)
    }
    pub fn resize(&mut self, z: Size) {
        self.own.size = z;
        let (cols, rows) = (z.cols.max(1), z.rows.max(1));
        // SAFETY: plain call.
        unsafe { assert_eq!(ghostty_terminal_resize(self.t, cols, rows, (z.width / cols as u32).max(1), (z.height / rows as u32).max(1)), 0) }
    }
    pub fn look(&mut self, l: Look) {
        // SAFETY: as in `new`.
        unsafe {
            self.set(12, l.foreground.as_ptr().cast());
            self.set(13, l.background.as_ptr().cast());
        }
        self.own.look = l;
    }
    pub fn looks(&self) -> &Look {
        &self.own.look
    }
    fn get<T: Default>(&self, what: c_int) -> T {
        let mut v = T::default();
        // SAFETY: callers name the type that terminal.h gives.
        unsafe { ghostty_terminal_get(self.t, what, (&raw mut v).cast()) };
        v
    }
    pub fn news(&mut self) -> &mut News {
        &mut self.own.news
    }
    pub fn columns(&self) -> u16 {
        self.get(1)
    }
    pub fn lines(&self) -> u16 {
        self.get(2)
    }
    pub fn wants_mouse(&self) -> bool {
        self.get(11)
    }
    pub fn wants_kitty_keys(&self) -> bool {
        self.get::<u8>(8) != 0
    }
    /// A mode that programs set (`CSI ? n h`).
    pub fn mode(&self, n: u16) -> bool {
        #[repr(C)]
        struct Mode(u16, bool);
        let mut m = Mode(n, false);
        // SAFETY: as terminal.h has it.
        unsafe { ghostty_terminal_get(self.t, 37, (&raw mut m).cast()) == 0 && m.1 }
    }
    /// The shell waits for a command, by its own marks.
    pub fn at_prompt(&self) -> bool {
        self.get(39)
    }
    /// A full-screen program shows.
    pub fn other_screen(&self) -> bool {
        self.get::<c_int>(6) != 0
    }
    /// Rows in all, history included.
    pub fn rows(&self) -> i64 {
        self.get::<usize>(14) as i64
    }
    /// The one the cursor is in, from the beginning of the history.
    pub fn row(&self) -> i64 {
        self.rows() - self.get::<u16>(2) as i64 + self.get::<u16>(4) as i64
    }
    /// Its history is full: rows no longer keep their numbers.
    pub fn is_full(&self) -> bool {
        self.rows() >= LINES as i64
    }
    /// The history in little memory, until it is needed.
    pub fn compress(&mut self) {
        let mut r = 0;
        // SAFETY: plain call.
        unsafe { ghostty_terminal_compress(self.t, 1, &mut r) };
    }
    /// `last`: so many rows at the end, none before them.
    fn format(&self, last: Option<usize>) -> Vec<u8> {
        // Everything but the table of colours, which each front end has its own of.
        static EXTRAS: u32 = 0xfff & !1;
        // SAFETY: the formatter lives no longer than this call.
        unsafe {
            // Trimming would lose cells coloured to the end of the line.
            let (mut f, vt, trim, mut p, mut n) = (null_mut(), 1 as c_int, 0u8, null_mut(), 0);
            assert_eq!(ghostty_formatter_terminal_new(null(), &mut f, self.t), 0);
            for (o, v) in [(1, (&raw const vt).cast::<c_void>()), (3, (&raw const trim).cast()), (5, (&raw const EXTRAS).cast())] {
                assert_eq!(ghostty_formatter_set(f, o, v), 0, "option {o}");
            }
            let (rows, place) = (self.get::<usize>(14), || Place(null_mut(), 0, 0));
            let mut part = Part(place(), place(), false);
            if let Some(n) = last.filter(|n| *n < rows) {
                let at = |x, y: usize| Point { tag: 2, _gap: 0, x, y: y as u32, _room: 0 };
                if ghostty_terminal_grid_ref(self.t, at(0, rows - n), &mut part.0) == 0 && ghostty_terminal_grid_ref(self.t, at(self.columns().max(1) - 1, rows - 1), &mut part.1) == 0 {
                    assert_eq!(ghostty_formatter_set(f, 4, (&raw const part).cast()), 0);
                }
            }
            assert_eq!(ghostty_formatter_format_alloc(f, null(), &mut p, &mut n), 0);
            ghostty_formatter_free(f);
            let mut out = taken(p, n);
            if !self.other_screen() {
                self.from_below(&mut out);
            }
            out
        }
    }
    /// The cursor's row counted from the last one, in which the content ends. The window that is
    /// given this may be higher or lower by now, and by the number of the row the next lines
    /// would go over those that are there. (A full-screen program draws again.)
    fn from_below(&self, out: &mut Vec<u8>) {
        let (x, y, mut up) = (self.get::<u16>(3), self.get::<u16>(4), self.lines() - 1 - self.get::<u16>(4));
        // At a full line with a wide character at its end it is said one to the left.
        let said = [x + 1, x].into_iter().find_map(|x| {
            let s = format!("\x1b[{};{x}H", y + 1);
            Some((out.windows(s.len()).rposition(|w| w == s.as_bytes())?, s.len(), x))
        });
        let Some((at, n, x)) = said else { return };
        let row = out[..at].iter().rposition(|c| *c == b'\n').map_or(0, |i| i + 1);
        // Rows that scroll alone have been said in between, which moves the cursor.
        let ends = |s: &[u8]| s.strip_prefix(b"[").and_then(|s| s.iter().find(|c| (b'@'..=b'~').contains(c)).copied());
        if out[row..at].split(|c| *c == 0x1b).skip(1).any(|s| matches!(ends(s), Some(b'r' | b's'))) {
            return;
        }
        // With no history the empty rows below are nothing: a lower window need not scroll.
        let empty = if self.rows() == self.lines() as i64 { out[..row].rchunks(2).take_while(|c| *c == b"\r\n").count().min(up as usize) } else { 0 };
        up -= empty as u16;
        out.splice(at..at + n, (if up > 0 { format!("\x1b[{up}A") } else { String::new() } + &format!("\x1b[{x}G")).into_bytes());
        out.drain(row - 2 * empty..row);
    }
    /// What it shows as text, the last `lines` rows of it with its history: lines that are folded
    /// are whole again. `coloured`: with the sequences that colour it.
    pub fn shown(&self, lines: usize, coloured: bool) -> String {
        let rows = self.rows() as usize;
        self.part(rows.saturating_sub(lines.max(1)), rows, coloured)
    }
    /// The rows of the screen alone.
    pub fn screen(&self) -> String {
        self.shown(self.lines() as usize, false)
    }
    /// From one row to before another, counted from the beginning of the history.
    fn part(&self, from: usize, to: usize, coloured: bool) -> String {
        if to <= from {
            return String::new();
        }
        static EXTRAS: u32 = 0;
        // SAFETY: as in `format`.
        unsafe {
            let (mut f, emit, yes, mut p, mut n) = (null_mut(), coloured as c_int, 1u8, null_mut(), 0);
            assert_eq!(ghostty_formatter_terminal_new(null(), &mut f, self.t), 0);
            for (o, v) in [(1, (&raw const emit).cast::<c_void>()), (2, (&raw const yes).cast()), (3, (&raw const yes).cast()), (5, (&raw const EXTRAS).cast())] {
                assert_eq!(ghostty_formatter_set(f, o, v), 0, "option {o}");
            }
            let place = || Place(null_mut(), 0, 0);
            let mut part = Part(place(), place(), false);
            let at = |x, y: usize| Point { tag: 2, _gap: 0, x, y: y as u32, _room: 0 };
            let is_part = ghostty_terminal_grid_ref(self.t, at(0, from), &mut part.0) == 0 && ghostty_terminal_grid_ref(self.t, at(self.columns().max(1) - 1, to - 1), &mut part.1) == 0;
            if is_part {
                assert_eq!(ghostty_formatter_set(f, 4, (&raw const part).cast()), 0);
            }
            let ok = ghostty_formatter_format_alloc(f, null(), &mut p, &mut n) == 0;
            ghostty_formatter_free(f);
            if ok { String::from_utf8_lossy(&taken(p, n)).replace("\r\n", "\n") } else { String::new() }
        }
    }
    /// What the last command printed that has ended, or the one that runs: between its prompt and
    /// the next one. None: the shell makes no marks.
    pub fn last(&self, coloured: bool) -> Option<String> {
        let rows = self.rows() as usize;
        let kind = |y: usize| self.mark_of(Point { tag: 2, _gap: 0, x: 0, y: y as u32, _room: 0 });
        let begins = |before: usize| (0..before).rev().take(20_000).find(|y| kind(*y) == 1);
        let last = begins(rows)?;
        // At a prompt: that of the command is the one before.
        let (from, to) = if self.at_prompt() { (begins(last)?, last) } else { (last, rows) };
        // The line with the command, and those that it goes on in.
        let more = (from + 1..to).take_while(|y| kind(*y) == 2).count();
        let all = self.part(from, to, coloured);
        Some(all.split('\n').skip(1 + more).collect::<Vec<_>>().join("\n").trim_end().to_string())
    }
    pub fn title(&self) -> &[u8] {
        self.said(12)
    }
    /// Where the shell says that it is (OSC 7), as an address.
    pub fn place(&self) -> &[u8] {
        self.said(13)
    }
    fn said(&self, what: c_int) -> &[u8] {
        let mut t = Text(null(), 0);
        // SAFETY: borrowed until the terminal is written to again.
        unsafe {
            ghostty_terminal_get(self.t, what, (&raw mut t).cast());
            if t.0.is_null() { &[] } else { std::slice::from_raw_parts(t.0, t.1) }
        }
    }
    /// 1: a prompt begins in this row of the screen; 2: it goes on there.
    fn prompt_in(&self, y: u16) -> c_int {
        self.mark_of(Point { tag: 0, _gap: 0, x: 0, y: y as u32, _room: 0 })
    }
    fn mark_of(&self, at: Point) -> c_int {
        let (mut p, mut row, mut kind) = (Place(null_mut(), 0, 0), 0, 0);
        // SAFETY: nothing is written to the terminal before the row is asked.
        unsafe {
            if ghostty_terminal_grid_ref(self.t, at, &mut p) == 0 && ghostty_grid_ref_row(&p, &mut row) == 0 {
                ghostty_row_get(row, 6, (&raw mut kind).cast());
            }
        }
        kind
    }
    /// The shell stands at its prompt: says so, row by row. At a new width a terminal clears
    /// the prompt for the shell to draw again, if it knows it (technical-design.md §4.4).
    fn prompt(&self) -> String {
        let (x, y) = (self.get::<u16>(3), self.get::<u16>(4));
        let first = (0..=y).rev().find(|r| self.prompt_in(*r) == 1);
        let (true, Some(first)) = (self.get::<bool>(39), first) else { return String::new() };
        // From the row the cursor is in, as above.
        let begin = if y > first { format!("\x1b[{}F", y - first) } else { "\r".into() };
        format!("{begin}\x1b]133;A\x07{}\x1b[{}G\x1b]133;B\x07", "\x1b[E\x1b]133;P;k=s\x07".repeat((y - first) as usize), x + 1)
    }
    /// What is set, asked as a program would ask, between two sequences only.
    fn setting(&mut self, what: &str) -> Vec<u8> {
        if !self.rests() {
            return vec![];
        }
        let before = self.answers();
        self.write(format!("\x1bP$q{what}\x1b\\").as_bytes());
        let said = std::mem::replace(&mut self.own.answers, before);
        said.strip_prefix(b"\x1bP1$r").map_or(vec![], <[u8]>::to_vec)
    }
    /// The cursor's shape, as a program sets it.
    fn shape(&mut self) -> Vec<u8> {
        let said = self.setting(" q");
        said.first().filter(|n| n.is_ascii_digit()).map_or(vec![], |n| vec![0x1b, b'[', *n, b' ', b'q'])
    }
    /// How text looks now: what stands in `CSI … m`.
    pub fn pen(&mut self) -> String {
        String::from_utf8_lossy(&self.setting("m")).split('m').next().unwrap_or("").into()
    }
    /// What brings another terminal of this size to where this one is: both screens, what is
    /// set, and the beginning of a sequence that has not ended yet.
    pub fn picture(&mut self) -> Vec<u8> {
        let shape = self.shape();
        let pending = unsafe {
            let (mut p, mut n) = (null_mut(), 0);
            // SAFETY: as above.
            if ghostty_terminal_continuation_alloc(self.t, null(), &mut p, &mut n) == 0 { taken(p, n) } else { vec![] }
        };
        let mut out = self.format(None);
        out.extend(self.prompt().bytes());
        if self.other_screen() {
            let front = out;
            // The other screen as it will be when the program leaves this one, from a copy that
            // leaves it now; CAN ends what is unfinished there.
            let mut left = self.copy();
            left.write(b"\x18\x1b[?1049l");
            out = left.format(None);
            // Drawn with nothing set that moves or shifts text; `front` ends with what is set.
            out.extend(b"\x1b[?1049h\x1b[r\x1b[?6l\x1b[?69l\x1b[?7h\x1b[4l\x1b[20l\x1b(B\x1b)B\x0f\x1b[m\x1b[H");
            out.extend(front);
        }
        if !self.title().is_empty() {
            out.splice(0..0, [b"\x1b]2;", self.title(), b"\x1b\\"].concat());
        }
        out.extend(shape);
        out.extend(pending);
        out
    }

    /// For a device: the last `lines` lines, or while a full-screen program shows its screen
    /// alone. And whether there is more.
    pub fn picture_for(&mut self, lines: usize) -> (Vec<u8>, bool) {
        let (shape, full, rows) = (self.shape(), self.other_screen(), self.rows() as usize);
        let lines = lines.max(self.lines() as usize);
        let mut out = if full { b"\x1b[?1049h\x1b[H".to_vec() } else { vec![] };
        out.extend(self.format((!full).then_some(lines)));
        out.extend(self.prompt().bytes());
        out.extend(shape);
        (out, !full && rows > lines)
    }
    /// Between two sequences, where a picture can be taken without what is unfinished.
    pub fn rests(&self) -> bool {
        self.get(38)
    }
}

impl Drop for Core {
    fn drop(&mut self) {
        // SAFETY: made in `new` or `copy`, freed once.
        unsafe { ghostty_terminal_free(self.t) }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SIZE: Size = Size { cols: 80, rows: 24, width: 800, height: 480 };

    /// What the shell runs, by its marks; and what the last command has printed.
    #[test]
    fn what_a_shell_runs() {
        let mut c = Core::new(SIZE);
        let prompt = "\x1b]133;A\x07$ \x1b]133;B\x07";
        c.write(format!("{prompt}make\r\n\x1b]133;C;cmdline_url=make%20a\x07one\r\n\x1b[31mtwo\x1b[0m\r\n").as_bytes());
        assert_eq!((c.news().runs.as_ref().map(|r| r.0.clone()), c.last(false)), (Some("make a".into()), Some("one\ntwo".into())));
        c.write(format!("\x1b]133;D;3\x07{prompt}").as_bytes());
        let n = c.news();
        assert!(n.runs.is_none() && n.ran.len() == 1 && n.ran[0].code == Some(3) && n.ran[0].command == "make a");
        assert!(c.at_prompt() && c.last(false).as_deref() == Some("one\ntwo") && c.last(true).is_some_and(|l| l.contains("[31m") || l.contains("38;5;1m")));
        // Return at an empty prompt is no command.
        c.write(format!("\r\n\x1b]133;D\x07{prompt}\x07").as_bytes());
        assert_eq!((c.news().ran.len(), c.news().bells), (1, 1));
        assert!(c.shown(2, false).lines().count() <= 2 && c.shown(1000, false).contains("two"));
    }

    /// All that can be asked of a terminal from outside.
    fn state(c: &mut Core) -> Vec<String> {
        let modes = [1, 6, 7, 9, 12, 25, 45, 66, 69, 1000, 1002, 1003, 1004, 1006, 1007, 2004, 2026, 2027, 2031, 2048];
        let questions = modes.map(|m| format!("\x1b[?{m}$p")).concat() + "\x1b[4$p\x1b[20$p\x1bP$qr\x1b\\\x1bP$qm\x1b\\\x1b[?u\x1bP$q q\x1b\\\x1b[6n";
        let mut v = vec![format!("other screen {} rows {} title {}", c.other_screen(), c.rows(), String::from_utf8_lossy(c.title())), c.prompt()];
        // Said or not, that nothing is switched to line drawing is the same.
        v.extend(String::from_utf8_lossy(&c.format(None)).replace("\x1b(B", "").replace("\x1b)B", "").lines().map(String::from));
        c.answers();
        c.write(questions.as_bytes());
        v.extend(c.answers().split(|&b| b == 0x1b).map(|a| String::from_utf8_lossy(a).into_owned()));
        v
    }

    /// Wherever it is taken, a picture and the rest lead to where all of it does.
    fn check(name: &str, z: Size, b: &[u8]) {
        let mut all = Core::new(z);
        all.write(b);
        let want = state(&mut all);
        let mut x = 1u64;
        for i in 0..120 {
            x = x.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            let cut = if i == 0 { b.len() } else { (x >> 20) as usize % b.len() };
            let (mut early, mut late) = (Core::new(z), Core::new(z));
            early.write(&b[..cut]);
            let ground = early.get::<bool>(38);
            late.write(&early.picture());
            late.write(&b[cut..]);
            let mut got = state(&mut late);
            if !ground && let (Some(a), Some(b)) = (got.iter_mut().find(|l| l.ends_with(" q")), want.iter().find(|l| l.ends_with(" q"))) {
                // Not asked in the middle of a sequence.
                a.clone_from(b);
            }
            if let Some(i) = (0..got.len().max(want.len())).find(|&i| got.get(i) != want.get(i)) {
                panic!("{name}, cut at {cut} after {:?}: {:?} is not {:?}", String::from_utf8_lossy(&b[cut.saturating_sub(24)..cut]), got.get(i), want.get(i));
            }
        }
    }

    #[test]
    fn a_picture_shows_all() {
        let mut b = "\x1b]2;a shell\x07".to_string();
        for i in 0..120 {
            b += &format!("\x1b]133;D\x07\x1b]133;A\x07\x1b[32m~/src\x1b[0m on main\r\n\x1b]133;P;k=s\x07$ \x1b]133;B\x07make {i}\x1b]133;C\x07\r\n\x1b[38;5;{i}m中文 {i}\x1b[0m \x1b[48;2;1;{i};3m{}\x1b[0m\r\n", "wide ".repeat(i % 40));
        }
        b += "\x1b]133;A\x07~/src on main\r\n\x1b]133;P;k=s\x07$ \x1b]133;B\x07vi\x1b]133;C\x07\r\n";
        b += "\x1b[?1049h\x1b[?25l\x1b[2;20r\x1b[?1002h\x1b[?1006h\x1b[>5u\x1b[3;4H\x1b[7mstatus\x1b[0m\x1b[5 q\x1b[?2004h";
        for i in 0..60 {
            b += &format!("\x1b[{};{}H\x1b[1m{i}\x1b[0m line\x1b[K", i % 24 + 1, i % 70 + 1);
        }
        check("a full-screen program", SIZE, b.as_bytes());
        b += "\x1b[?1002l\x1b[?1006l\x1b[<u\x1b[r\x1b[?25h\x1b[?1049l\x1b]133;D\x07\x1b]133;A\x07~/src on main\r\n\x1b]133;P;k=s\x07$ \x1b]133;B\x07git st";
        check("a shell", SIZE, b.as_bytes());
    }

    /// RECORDINGS: a folder of `*.rec`, "cols rows\n" and then what a program wrote.
    #[test]
    fn recordings() {
        let Ok(dir) = std::env::var("RECORDINGS") else { return };
        for f in std::fs::read_dir(dir).unwrap().map(|f| f.unwrap().path()).filter(|f| f.extension().is_some_and(|e| e == "rec")) {
            let b = std::fs::read(&f).unwrap();
            let i = b.iter().position(|&c| c == b'\n').unwrap();
            let head = std::str::from_utf8(&b[..i]).unwrap().split_once(' ').unwrap();
            let z = Size { cols: head.0.parse().unwrap(), rows: head.1.parse().unwrap(), width: 0, height: 0 };
            check(f.file_name().unwrap().to_str().unwrap(), z, &b[i + 1..]);
        }
    }

    /// The window may have changed its size on the way: no line is lost, none is there twice.
    #[test]
    fn a_picture_for_a_terminal_of_another_height() {
        let lines = |c: &Core| {
            let b = String::from_utf8_lossy(&c.format(None)).into_owned();
            let mut out = vec![String::new()];
            let mut it = b.chars();
            while let Some(c) = it.next() {
                match c {
                    // Of the sequences only their ends matter: there are none but CSI and OSC 133.
                    '\x1b' if it.next() == Some('[') => _ = it.find(|c| ('@'..='~').contains(c)),
                    '\n' => out.push(String::new()),
                    '\r' | '\x07' => {}
                    c => out.last_mut().unwrap().push(c),
                }
            }
            out.retain(|l| !l.is_empty());
            out
        };
        for (before, clears) in [(3, false), (300, false), (300, true)] {
            for rows in [18, 24, 31, 60] {
                let (mut one, mut other) = (Core::new(SIZE), Core::new(Size { rows, ..SIZE }));
                (0..before).for_each(|i| one.write(format!("n{i}.\r\n").as_bytes()));
                if clears {
                    one.write(b"\x1b[2J\x1b[H");
                }
                one.write(b"\x1b]133;A\x07~/src on main\r\n\x1b]133;P;k=s\x07$ \x1b]133;B\x07ls");
                other.write(&one.picture());
                for c in [&mut one, &mut other] {
                    c.write(b" -l\x1b]133;C\x07\r\n");
                    (0..9).for_each(|i| c.write(format!("then {i}\r\n").as_bytes()));
                }
                let (got, want) = (lines(&other), lines(&one));
                // A lower one has empty rows between a cleared screen and what comes next.
                if clears && rows < SIZE.rows { assert_eq!(got.concat(), want.concat()) } else { assert_eq!(got, want, "{before} lines, cleared {clears}, {rows} rows") }
            }
        }
    }

    #[test]
    fn marks_the_prompt() {
        let mut c = Core::new(SIZE);
        c.write(b"\x1b]133;A\x07one\r\n\x1b]133;P;k=s\x07two $ \x1b]133;B\x07ls");
        assert_eq!(c.prompt(), "\x1b[1F\x1b]133;A\x07\x1b[E\x1b]133;P;k=s\x07\x1b[9G\x1b]133;B\x07");
        c.write(b"\x1b]133;C\x07\r\nfile\r\n");
        assert_eq!(c.prompt(), "");
    }
}
