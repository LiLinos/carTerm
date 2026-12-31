#!/usr/bin/env python3
"""String Catalogs (technical-design.md §9.8).

  Scripts/dev/l10n.py sync     Debug build, then xcstringstool sync every catalog from the
                               compiler's .stringsdata; fill the Chinese originals; drop keys
                               the code no longer uses.
  Scripts/dev/l10n.py check    Fail on Chinese string literals outside L("…") and on catalog
                               keys without English.
  Scripts/dev/l10n.py status   Like check, but only report counts (exit 0).

Chinese literals that are not UI text: put `l10n: ignore` in a comment on that line.
"""
import bisect
import glob
import json
import os
import re
import subprocess
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
DERIVED = os.environ.get("DERIVED", os.path.join(ROOT, "build", "DerivedData"))
INTERMEDIATES = os.path.join(DERIVED, "Build", "Intermediates.noindex")
PKG = "Packages/CarTermKit/Sources"

# name: (catalog, sources, .stringsdata folder under Intermediates.noindex)
MODULES = {
    "CarTerm": ("App/Resources/Localizable.xcstrings", "App/Sources", "CarTerm.build/Debug/CarTerm.build"),
    **{m: (f"{PKG}/{m}/Resources/Localizable.xcstrings", f"{PKG}/{m}", f"CarTermKit.build/Debug/{m}-t.build")
       for m in ("SSHControl", "SFTPKit", "SessionCore", "TerminalEngine")},
}
SKIP_FILES = {"DebugSelfTests.swift", "DebugPageTest.swift"}
CJK = re.compile("[　-〿一-鿿＀-￯]")


# MARK: Source scan

def scan(src):
    """Every string literal as (start, end, text, localized). `localized`: directly inside
    L(…) or after `localized:`. Interpolations show as \\x00; literals inside them are scanned too."""
    out, n = [], len(src)

    def string(i, ok):
        start, j, hashes = i, i, 0
        while src[j] == "#":
            hashes += 1
            j += 1
        quote = '"""' if src.startswith('"""', j) else '"'
        j += len(quote)
        close, escape, text = quote + "#" * hashes, "\\" + "#" * hashes, []
        while j < n:
            if src.startswith(close, j):
                j += len(close)
                break
            if src.startswith(escape, j):
                k = j + len(escape)
                if k < n and src[k] == "(":
                    text.append("\x00")
                    j = code(k + 1, until_paren=True)
                    continue
                text.append(src[j:k + 1])
                j = k + 1
                continue
            text.append(src[j])
            j += 1
        out.append((start, j, "".join(text), ok))
        return j

    def code(i, until_paren=False):
        stack, prev = [], ""          # stack: True for an L( frame
        while i < n:
            c = src[i]
            if until_paren and c == ")" and not stack:
                return i + 1
            if src.startswith("//", i):
                e = src.find("\n", i)
                i = n if e < 0 else e
                continue
            if src.startswith("/*", i):
                depth, i = 1, i + 2
                while i < n and depth:
                    if src.startswith("/*", i):
                        depth, i = depth + 1, i + 2
                    elif src.startswith("*/", i):
                        depth, i = depth - 1, i + 2
                    else:
                        i += 1
                continue
            if c == '"' or (c == "#" and re.match(r'#+"', src[i:i + 8])):
                ok = bool(stack and stack[-1]) or prev == "localized:"
                i = string(i, ok)
                prev = "literal"
                continue
            if c.isalpha() or c == "_":
                j = i
                while j < n and (src[j].isalnum() or src[j] == "_"):
                    j += 1
                word = src[i:j]
                if j < n and src[j] == ":":
                    prev, i = word + ":", j + 1
                    continue
                if word == "L" and j < n and src[j] == "(" and src[i - 1:i] != ".":
                    stack.append(True)
                    prev, i = "(", j + 1
                    continue
                prev, i = word, j
                continue
            if c == "(":
                stack.append(False)
            elif c == ")" and stack:
                stack.pop()
            if not c.isspace():
                prev = c
            i += 1
        return i

    code(0)
    return out


def unlocalized(spans=False):
    """(path, line, text) of Chinese literals outside L(…); with `spans`, also (start, end)."""
    found = []
    for name, (_, sources, _) in MODULES.items():
        for path in sorted(glob.glob(os.path.join(ROOT, sources, "**", "*.swift"), recursive=True)):
            if os.path.basename(path) in SKIP_FILES:
                continue
            src = open(path, encoding="utf-8").read()
            starts = [0] + [m.end() for m in re.finditer("\n", src)]
            lines = src.split("\n")
            for start, end, text, ok in scan(src):
                if ok or not CJK.search(text):
                    continue
                line = bisect.bisect_right(starts, start)
                if "l10n: ignore" in lines[line - 1]:
                    continue
                item = (os.path.relpath(path, ROOT), line, text.replace("\x00", "\\(…)"))
                found.append(item + ((start, end),) if spans else item)
    return found


def not_in_catalog():
    """(path, line, text) of L("…") literals with Chinese whose key is not in the module's
    catalog: not synced yet, or the compiler could not extract it (an interpolated value of
    a type it does not format, such as an Error: interpolate a String instead)."""
    spec = r"%(?:\d+\$)?[-+ #0-9.]*(?:ll|l|h)?[a-zA-Z@]"
    found = []
    for name, (catalog, sources, _) in MODULES.items():
        keys = set(load(catalog)["strings"])
        for path in sorted(glob.glob(os.path.join(ROOT, sources, "**", "*.swift"), recursive=True)):
            if os.path.basename(path) in SKIP_FILES:
                continue
            src = open(path, encoding="utf-8").read()
            starts = [0] + [m.end() for m in re.finditer("\n", src)]
            for start, _, text, ok in scan(src):
                if not ok or not CJK.search(text):
                    continue
                # Swift escapes as they appear in source; a key holds the characters.
                plain = text.replace("\\n", "\n").replace('\\"', '"').replace("\\\\", "\\").replace("%", "%%")
                pattern = "^" + spec.join(re.escape(p) for p in plain.split("\x00")) + "$"
                rx = re.compile(pattern.replace("%%", "(?:%%|%)"))
                if not any(rx.match(k) for k in keys):
                    line = bisect.bisect_right(starts, start)
                    found.append((os.path.relpath(path, ROOT), line, text.replace("\x00", "\\(…)")))
    return found


# MARK: Catalogs

def load(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as f:
        return json.load(f)


def save(path, catalog):
    with open(os.path.join(ROOT, path), "w", encoding="utf-8") as f:
        f.write(json.dumps(catalog, ensure_ascii=False, indent=2, separators=(",", " : "), sort_keys=True) + "\n")


def has_english(entry):
    en = entry.get("localizations", {}).get("en", {})
    return bool(en.get("stringUnit", {}).get("value") or en.get("variations"))


def untranslated():
    missing = []
    for name, (catalog, _, _) in MODULES.items():
        for key, entry in load(catalog)["strings"].items():
            if entry.get("extractionState") != "stale" and not has_english(entry):
                missing.append((name, key))
    return missing


def sync():
    subprocess.run(["make", "-C", ROOT, "build", f"DERIVED={DERIVED}"], check=True, stdout=subprocess.DEVNULL)
    for name, (catalog, _, folder) in MODULES.items():
        data = sorted(glob.glob(os.path.join(INTERMEDIATES, folder, "Objects-normal", "*", "*.stringsdata")))
        if not data:
            sys.exit(f"{name}: no .stringsdata under {folder} (was SWIFT_EMIT_LOC_STRINGS on?)")
        subprocess.run(["xcrun", "xcstringstool", "sync", os.path.join(ROOT, catalog), "--stringsdata", *data], check=True)
        c = load(catalog)
        strings = {}
        for key, entry in c["strings"].items():
            if entry.get("extractionState") == "stale":
                continue
            locs = entry.setdefault("localizations", {})
            zh = locs.get("zh-Hans", {}).get("stringUnit", {})
            # An explicit Chinese value: without it no zh-Hans.lproj is built (§9.8).
            locs["zh-Hans"] = {"stringUnit": {"state": "translated", "value": zh.get("value") or key}}
            strings[key] = entry
        c["strings"] = strings
        save(catalog, c)
        print(f"{name}: {len(strings)} strings, {sum(not has_english(e) for e in strings.values())} without English")


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else "check"
    if cmd == "sync":
        sync()
        return
    loose, missing, absent = unlocalized(), untranslated(), not_in_catalog()
    if cmd == "status":
        print(f"{len(loose)} Chinese literals outside L(…), {len(absent)} L(…) not in a catalog, "
              f"{len(missing)} catalog keys without English")
        return
    for path, line, text in loose:
        print(f"{path}:{line}: not localized: {text}")
    for path, line, text in absent:
        print(f"{path}:{line}: not in the catalog (make l10n; or interpolate a String): {text}")
    for name, key in missing:
        print(f"{name}: no English for {key!r}")
    if loose or missing or absent:
        sys.exit(f"{len(loose)} unlocalized literals, {len(absent)} not in a catalog, {len(missing)} untranslated keys")
    print("l10n: all Chinese text goes through L(…) and every key has English")


if __name__ == "__main__":
    main()
