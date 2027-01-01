# Third-party notices

carTerm is licensed under the GNU General Public License v3.0 or later (see `LICENSE` and `NOTICE`). It includes the following third-party
software. The terminal engine, libghostty, is linked statically from the
libghostty-spm prebuilt package (tag `2.2.2026112201`, Ghostty `5ebe501a`); the
components listed under it are the ones identifiable in that binary.

What comes along on Windows only is in the last section.

## Ghostty

https://github.com/ghostty-org/ghostty — MIT License.
Parts of `Packages/CarTermKit/Sources/TerminalEngine` are adapted from Ghostty's macOS
app and keep their notice in the source files.

```
Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## libghostty-spm

https://github.com/Lakr233/libghostty-spm — MIT License.

```
Copyright (c) 2026 @Lakr233

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Sparkle

https://github.com/sparkle-project/Sparkle (2.11.0) — MIT License, with the external
licenses listed below. Shipped as `Contents/Frameworks/Sparkle.framework`, without the parts
carTerm does not use.

```
Copyright (c) 2006-2013 Andy Matuschak.
Copyright (c) 2009-2013 Elgato Systems GmbH.
Copyright (c) 2011-2014 Kornel Lesiński.
Copyright (c) 2015-2017 Mayur Pawashe.
Copyright (c) 2014 C.W. Betts.
Copyright (c) 2014 Petroules Corporation.
Copyright (c) 2014 Big Nerd Ranch.
All rights reserved.

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

=================
EXTERNAL LICENSES
=================

bspatch.c and bsdiff.c, from bsdiff 4.3 <http://www.daemonology.net/bsdiff/>:

Copyright 2003-2005 Colin Percival
All rights reserved

Redistribution and use in source and binary forms, with or without
modification, are permitted providing that the following conditions 
are met:
1. Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright
   notice, this list of conditions and the following disclaimer in the
   documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE AUTHOR ``AS IS'' AND ANY EXPRESS OR
IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
ARE DISCLAIMED.  IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY
DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS
OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT,
STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING
IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
POSSIBILITY OF SUCH DAMAGE.

--

sais.c and sais.h, from sais-lite (2010/08/07) <https://sites.google.com/site/yuta256/sais>:

The sais-lite copyright is as follows:

Copyright (c) 2008-2010 Yuta Mori All Rights Reserved.

Permission is hereby granted, free of charge, to any person
obtaining a copy of this software and associated documentation
files (the "Software"), to deal in the Software without
restriction, including without limitation the rights to use,
copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following
conditions:

The above copyright notice and this permission notice shall be
included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES
OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
OTHER DEALINGS IN THE SOFTWARE.

--

Portable C implementation of Ed25519, from https://github.com/orlp/ed25519

Copyright (c) 2015 Orson Peters <orsonpeters@gmail.com>

This software is provided 'as-is', without any express or implied warranty. In no event will the
authors be held liable for any damages arising from the use of this software.

Permission is granted to anyone to use this software for any purpose, including commercial
applications, and to alter it and redistribute it freely, subject to the following restrictions:

1. The origin of this software must not be misrepresented; you must not claim that you wrote the
   original software. If you use this software in a product, an acknowledgment in the product
   documentation would be appreciated but is not required.

2. Altered source versions must be plainly marked as such, and must not be misrepresented as
   being the original software.

3. This notice may not be removed or altered from any source distribution.

--

SUSignatureVerifier.m:

Copyright (c) 2011 Mark Hamlin.

All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted providing that the following conditions
are met:
1. Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright
   notice, this list of conditions and the following disclaimer in the
   documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE AUTHOR ``AS IS'' AND ANY EXPRESS OR
IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
ARE DISCLAIMED.  IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY
DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS
OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT,
STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING
IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
POSSIBILITY OF SUCH DAMAGE.
```

## Fonts shipped in carTerm's resources

| Component | License | Source |
|---|---|---|
| JetBrains Mono 2.304 (`Contents/Resources/fonts`: Regular, Bold, Italic, BoldItalic) — Copyright 2020 The JetBrains Mono Project Authors | SIL Open Font License 1.1 (full text in `fonts/JetBrainsMono-OFL.txt`) | https://github.com/JetBrains/JetBrainsMono |

The same release libghostty embeds, registered for carTerm's process only so the terminal's
font list can name it ahead of the Chinese font. Not modified.

## The page for phones

In `Contents/Resources/web/lib`, sent to the phone's browser (docs/technical-design.md §21).

| Component | License | Source |
|---|---|---|
| `@xterm/headless` 6.0.0 (`xterm-headless.js`) and `@xterm/addon-unicode11` 0.9.0 (`addon-unicode11.js`), not modified — Copyright (c) 2014-2024 The xterm.js authors; Copyright (c) 2012-2013, Christopher Jeffrey; Copyright (c) 2011 Fabrice Bellard; Copyright (c) Microsoft Corporation | MIT (below) | https://github.com/xtermjs/xterm.js |
| Symbols Nerd Font Mono 3.5.1 (`symbols.woff2`, `symbols-md.woff2`: its glyphs in two WOFF2 files) — Copyright (c) 2014 Ryan L McIntyre | MIT (below) | https://github.com/ryanoasis/nerd-fonts |

```
Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

## carterm-service

`Contents/Helpers/carterm-service` is carTerm's own (source in `Service/`). Linked into it are
Ghostty's terminal, libghostty-vt (tag `vt-1.1.0`, `58deb5fb`; the notice of Ghostty above, with
simdutf, Highway and uucode as listed below), Rust's standard library and these crates, all used
under the MIT License:

| Component | License | Source |
|---|---|---|
| The Rust standard library; `libc` 0.2.192 — Copyright (c) The Rust Project Developers | MIT or Apache 2.0 | https://github.com/rust-lang |
| `serde`, `serde_core` 1.0.230, `serde_json` 1.0.157 — Erick Tryzelaar, David Tolnay | MIT or Apache 2.0 | https://github.com/serde-rs |
| `itoa` 1.0.19 — David Tolnay | MIT or Apache 2.0 | https://github.com/dtolnay/itoa |
| `zmij` 1.0.23 — David Tolnay | MIT | https://github.com/dtolnay/zmij |
| `memchr` 2.8.4 — Copyright (c) 2015 Andrew Gallant | Unlicense or MIT | https://github.com/BurntSushi/memchr |
| Lua 5.4.8 — Copyright (C) 1994-2025 Lua.org, PUC-Rio | MIT | https://www.lua.org |
| `mlua` 0.11.6, `mlua-sys` 0.10.0 — Copyright (c) 2019-2021 A. Orlenko, 2017 rlua | MIT | https://github.com/mlua-rs/mlua |
| `bstr` 1.14.0 — Copyright (c) 2018-2019 Andrew Gallant | MIT or Apache 2.0 | https://github.com/BurntSushi/bstr |
| `parking_lot` 0.12.5, `parking_lot_core` 0.9.12, `lock_api` 0.4.14 — Copyright (c) 2016 The Rust Project Developers | MIT or Apache 2.0 | https://github.com/Amanieu/parking_lot |
| `smallvec` 1.16.8, `scopeguard` 1.2.0, `cfg-if` 1.0.5, `num-traits` 0.2.19, `either` 1.19.0, `rustc-hash` 2.1.5 — The Servo Project Developers, Ulrik Sverdrup "bluss", Alex Crichton, The Rust Project Developers | MIT or Apache 2.0 | https://crates.io |

The service for Linux and Windows also has these, under the MIT License too:

| Component | License | Source |
|---|---|---|
| `fancy-regex` 0.22.0 — Copyright 2015 The Fancy Regex Authors | MIT | https://github.com/fancy-regex/fancy-regex |
| `regex-automata` 0.4.19, `regex-syntax` 0.8.12 — Copyright (c) 2014 The Rust Project Developers | MIT or Apache 2.0 | https://github.com/rust-lang/regex |
| `aho-corasick` 1.1.5 — Copyright (c) 2015 Andrew Gallant | Unlicense or MIT | https://github.com/BurntSushi/aho-corasick |
| `bit-set` 0.8.0, `bit-vec` 0.8.0 — Copyright (c) 2023 The Rust Project Developers | Apache 2.0 or MIT | https://github.com/contain-rs |
| `libz-sys` 1.1.33 — Copyright (c) 2014 Alex Crichton, Copyright (c) 2020 Josh Triplett | MIT or Apache 2.0 | https://github.com/rust-lang/libz-sys |

and zlib 1.4 — Copyright (C) 1995-2026 Jean-loup Gailly and Mark Adler, zlib License, https://zlib.net.

```
Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

## Components bundled in libghostty

| Component | License | Source |
|---|---|---|
| JetBrains Mono (embedded default font) | SIL Open Font License 1.1 | https://github.com/JetBrains/JetBrainsMono |
| Symbols Nerd Font (embedded) — Copyright (c) 2016, Ryan McIntyre | MIT | https://github.com/ryanoasis/nerd-fonts |
| Kawkab Mono (embedded) — Copyright (c) 2015, Abdullah Arif | SIL Open Font License 1.1 | https://makkuk.com/kawkab-mono |
| FreeType | FreeType License (FTL) | https://freetype.org |
| zlib 1.3.1 — Copyright (C) 1995-2024 Jean-loup Gailly and Mark Adler | zlib License | https://zlib.net |
| libpng — Copyright (c) 1995-2024 the libpng authors | libpng License | http://www.libpng.org |
| Oniguruma — Copyright (c) 2002-2024 K.Kosako | BSD 2-Clause | https://github.com/kkos/oniguruma |
| simdutf | MIT or Apache 2.0 | https://github.com/simdutf/simdutf |
| Highway | Apache 2.0 or BSD 3-Clause | https://github.com/google/highway |
| Wuffs | Apache 2.0 or MIT | https://github.com/google/wuffs |
| libxev — Copyright (c) 2023 Mitchell Hashimoto | MIT | https://github.com/mitchellh/libxev |
| uucode | MIT | https://github.com/jacobsandlund/uucode |

The full license texts are in each project's repository at the linked addresses.

## On Windows: OpenSSH and ConPTY

carTerm for Windows comes with programs that others have built, unchanged, in a folder of their
own (`%LOCALAPPDATA%\carTerm\bin\parts-<n>`). It starts them; they are not part of it. The folder
has the full text of their licenses in `licenses\` and, in `SOURCES.txt`, where each comes from
and where its source is. `Scripts/dist/windows-parts.sh` puts it together.

| Program | License |
| --- | --- |
| OpenSSH 10.7p1 (`ssh`, `ssh-keygen`, `sftp-server`), https://www.openssh.com | BSD and others, see `LICENCE` |
| MSYS2 runtime 3.6.12 (`msys-2.0.dll`), https://www.msys2.org | LGPL-3.0-or-later with the Cygwin linking exception |
| dash 0.5.13 (`sh`, for `ProxyCommand`) | BSD-3-Clause |
| OpenSSL 4.1.1 (`msys-crypto-4.dll`) | Apache-2.0 |
| Heimdal 7.9.0 | BSD-3-Clause |
| SQLite 3.55.0 | public domain |
| libxcrypt 4.5.2 | LGPL-2.1-or-later |
| libedit 3.1 | BSD-3-Clause |
| ncurses 6.6 | MIT |
| zlib 1.4 | Zlib |
| libgcc 16.2.0 | GPL-3.0-or-later with the GCC Runtime Library Exception |
| ConPTY 1.25 (`conpty.dll`, `OpenConsole.exe`), https://github.com/microsoft/terminal | MIT |
