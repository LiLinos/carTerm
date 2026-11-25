# Third-party notices

carTerm is licensed under the GNU General Public License v3.0 or later (see `LICENSE` and `NOTICE`). It includes the following third-party
software. The terminal engine, libghostty, is linked statically from the
libghostty-spm prebuilt package (tag `2.2.2026112201`, Ghostty `5ebe501a`); the
components listed under it are the ones identifiable in that binary.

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

## Fonts shipped in carTerm's resources

| Component | License | Source |
|---|---|---|
| JetBrains Mono 2.304 (`Contents/Resources/fonts`: Regular, Bold, Italic, BoldItalic) — Copyright 2020 The JetBrains Mono Project Authors | SIL Open Font License 1.1 (full text in `fonts/JetBrainsMono-OFL.txt`) | https://github.com/JetBrains/JetBrainsMono |

The same release libghostty embeds, registered for carTerm's process only so the terminal's
font list can name it ahead of the Chinese font. Not modified.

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
