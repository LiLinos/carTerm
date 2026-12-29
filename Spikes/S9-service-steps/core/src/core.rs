//! A terminal without a picture: libghostty-vt through its C interface.
use std::ffi::{c_int, c_void};
use std::ptr::{null, null_mut};

type Handle = *mut c_void;
#[link(name = "ghostty-vt", kind = "static")]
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
    fn ghostty_free(a: *const c_void, p: *mut u8, n: usize);
}

pub struct Core {
    t: Handle,
    /// What the terminal answers its program; boxed, as the library keeps its address.
    answers: Box<Vec<u8>>,
}

unsafe extern "C" fn answer(_: Handle, to: *mut c_void, p: *const u8, n: usize) {
    // SAFETY: `to` is the box of the Core that is being written to.
    unsafe { (*to.cast::<Vec<u8>>()).extend(std::slice::from_raw_parts(p, n)) }
}

unsafe fn taken(p: *mut u8, n: usize) -> Vec<u8> {
    // SAFETY: from a call that has just succeeded.
    unsafe {
        let v = if p.is_null() { vec![] } else { std::slice::from_raw_parts(p, n).to_vec() };
        ghostty_free(null(), p, n);
        v
    }
}

impl Core {
    pub fn new(cols: u16, rows: u16, lines: usize) -> Core {
        // SAFETY: values are of the types that terminal.h gives for each option.
        unsafe {
            let mut t = null_mut();
            assert_eq!(ghostty_terminal_new(null(), &mut t, cols, rows), 0);
            let mut answers = Box::new(Vec::new());
            let (bytes, unfinished) = (usize::MAX, 1usize << 20);
            for (o, v) in [(1, (&raw mut *answers) as *const c_void), (2, answer as *const c_void), (28, (&raw const bytes).cast()), (29, (&raw const lines).cast()), (32, (&raw const unfinished).cast())] {
                assert_eq!(ghostty_terminal_set(t, o, v), 0, "option {o}");
            }
            Core { t, answers }
        }
    }
    /// All of it, for another terminal of this library.
    pub fn snapshot(&self) -> Vec<u8> {
        // SAFETY: plain call.
        unsafe {
            let (mut p, mut n) = (null_mut(), 0);
            assert_eq!(ghostty_snapshot_encode_alloc(self.t, null(), &mut p, &mut n), 0);
            taken(p, n)
        }
    }
    /// It answers nobody.
    pub fn restored(b: &[u8]) -> Core {
        // SAFETY: `b` outlives the decoder.
        unsafe {
            let (mut d, mut t) = (null_mut(), null_mut());
            assert_eq!(ghostty_snapshot_decoder_new_buf(null(), &mut d, b.as_ptr(), b.len()), 0);
            assert_eq!(ghostty_snapshot_decoder_decode(d, &mut t), 0);
            ghostty_snapshot_decoder_free(d);
            Core { t, answers: Box::default() }
        }
    }
    pub fn write(&mut self, b: &[u8]) {
        // SAFETY: plain call.
        unsafe { ghostty_terminal_vt_write(self.t, b.as_ptr(), b.len()) }
    }
    pub fn answers(&mut self) -> Vec<u8> {
        std::mem::take(&mut *self.answers)
    }
    pub fn resize(&mut self, cols: u16, rows: u16) {
        // SAFETY: plain call.
        unsafe { assert_eq!(ghostty_terminal_resize(self.t, cols, rows, 8, 16), 0) }
    }
    fn get<T: Default>(&self, what: c_int) -> T {
        let mut v = T::default();
        // SAFETY: callers name the type that terminal.h gives.
        unsafe { ghostty_terminal_get(self.t, what, (&raw mut v).cast()) };
        v
    }
    pub fn cursor(&self) -> (u16, u16, bool) {
        (self.get(3), self.get(4), self.get::<u8>(7) != 0)
    }
    pub fn waits(&self) -> bool {
        self.get::<u8>(5) != 0
    }
    pub fn other_screen(&self) -> bool {
        self.get::<c_int>(6) != 0
    }
    pub fn rows(&self) -> usize {
        self.get(14)
    }
    /// Bytes of memory in use, all pages.
    pub fn memory(&self) -> u64 {
        // GhosttyTerminalMemoryUsage: its size, whether it compresses, then for each screen
        // pages, reserved, resident, compressed pages, compressed bytes, images.
        let mut m = [0u64; 14];
        m[0] = size_of_val(&m) as u64;
        // SAFETY: as large as its first field says.
        unsafe { assert_eq!(ghostty_terminal_get(self.t, 42, m.as_mut_ptr().cast()), 0) };
        m[4] + m[7] + m[10] + m[13]
    }
    pub fn compress(&mut self) {
        let mut r = 0;
        // SAFETY: plain call.
        unsafe { ghostty_terminal_compress(self.t, 1, &mut r) };
    }
    fn format(&self, vt: bool, extras: u32) -> Vec<u8> {
        // SAFETY: the formatter lives no longer than this call.
        unsafe {
            let (mut f, emit, mut p, mut n) = (null_mut(), vt as c_int, null_mut(), 0);
            assert_eq!(ghostty_formatter_terminal_new(null(), &mut f, self.t), 0);
            // Trimming would lose cells coloured to the end of the line.
            let trim = !vt as u8;
            for (o, v) in [(1, (&raw const emit).cast::<c_void>()), (3, (&raw const trim).cast()), (5, (&raw const extras).cast())] {
                assert_eq!(ghostty_formatter_set(f, o, v), 0, "option {o}");
            }
            assert_eq!(ghostty_formatter_format_alloc(f, null(), &mut p, &mut n), 0);
            ghostty_formatter_free(f);
            taken(p, n)
        }
    }
    pub fn text(&self) -> String {
        String::from_utf8_lossy(&self.format(false, 0)).into_owned()
    }
    /// What brings another terminal of this size to where this one is: both screens, what
    /// is set, and the beginning of a sequence that has not ended yet.
    pub fn picture(&self) -> Vec<u8> {
        const ALL: u32 = 0xfff & !1; // colours of the palette are each front end's own
        let mut out = vec![];
        let pending = unsafe {
            let (mut p, mut n) = (null_mut(), 0);
            // SAFETY: as above.
            if ghostty_terminal_continuation_alloc(self.t, null(), &mut p, &mut n) == 0 { taken(p, n) } else { vec![] }
        };
        if self.other_screen() {
            let front = self.format(true, ALL);
            // The other screen as it will be when the program leaves this one, from a copy that
            // leaves it now; CAN ends what is unfinished there.
            let mut left = Core::restored(&self.snapshot());
            left.write(b"\x18\x1b[?1049l");
            out = left.format(true, ALL);
            // Drawn with nothing set that moves or shifts text; `front` ends with what is set.
            out.extend(b"\x1b[?1049h\x1b[r\x1b[?6l\x1b[?69l\x1b[?7h\x1b[4l\x1b[20l\x1b(B\x1b)B\x0f\x1b[m\x1b[H");
            out.extend(front);
        } else {
            out.extend(self.format(true, ALL));
        }
        out.extend(pending);
        out
    }
}

impl Drop for Core {
    fn drop(&mut self) {
        // SAFETY: made in `new`, freed once.
        unsafe { ghostty_terminal_free(self.t) }
    }
}
