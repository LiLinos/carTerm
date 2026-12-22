#!/usr/bin/env python3
"""Fails when a UDIF dmg has a chunk outside its data fork (technical-design.md §9.3).

hdiutil on macOS 27 refuses such an image as corrupt; older versions may not, so this
reads the block tables itself. Usage: check-dmg.py <file.dmg>
"""
import plistlib
import struct
import sys

TERMINATOR = 0xFFFFFFFF

with open(sys.argv[1], "rb") as f:
    data = f.read()
trailer = data[-512:]
if trailer[:4] != b"koly":
    sys.exit(f"{sys.argv[1]}: no UDIF trailer")
fork_length = struct.unpack(">Q", trailer[32:40])[0]
xml_offset, xml_length = struct.unpack(">QQ", trailer[216:232])
tables = plistlib.loads(data[xml_offset:xml_offset + xml_length])["resource-fork"]["blkx"]
for table in tables:
    block = table["Data"]
    for i in range(struct.unpack(">I", block[200:204])[0]):
        kind, _, _, _, offset, length = struct.unpack(">IIQQQQ", block[204 + 40 * i:244 + 40 * i])
        if kind != TERMINATOR and offset + length > fork_length:
            sys.exit(f"{sys.argv[1]}: partition {table['ID']} chunk {i} ends "
                     f"{offset + length - fork_length} bytes past the data fork")
