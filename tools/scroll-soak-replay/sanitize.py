#!/usr/bin/env python3
"""Turn a raw control-mode recording (record.py) into a replay fixture with none of its text.

    sanitize.py <raw.jsonl> <pane-id> <fixture.jsonl>

Keeps only the `%output %<pane>` lines of the given pane, each as {"t": <ms>, "d": <tmux-escaped data>}, the same
outputs at the same times. The pane's data is read as one stream, since tmux splits it anywhere, a character or an
escape sequence across two outputs too, and in it:
- escape sequences (CSI, and ESC with one or two characters) stay as they are, so every cursor move, erase, mode
  change and synchronized update replays exactly;
- OSC, DCS, APC and PM payloads (titles, links, clipboard) become `x`s after their number;
- every letter and digit outside them becomes a stand-in letter or digit, and every other wide character a wide
  stand-in, so widths and wraps stay the same; box drawing, blocks, braille, arrows and punctuation stay.
"""
import base64
import codecs
import json
import sys
import unicodedata

raw, pane, out = sys.argv[1], sys.argv[2], sys.argv[3]
prefix = f"%output %{pane} ".encode()
KEEP_RANGES = [(0x2190, 0x21FF), (0x2500, 0x259F), (0x25A0, 0x25FF), (0x2700, 0x27BF), (0x2800, 0x28FF),
               (0x2010, 0x205F), (0x00B7, 0x00B7)]


def unescape(data: bytes) -> bytes:
    """tmux escapes bytes below 32 and the backslash as \\ooo."""
    result = bytearray()
    i = 0
    while i < len(data):
        if data[i] == 0x5C and len(data[i + 1:i + 4]) == 3 and data[i + 1:i + 4].isdigit():
            result.append(int(data[i + 1:i + 4], 8))
            i += 4
        else:
            result.append(data[i])
            i += 1
    return bytes(result)


def escape(text: str) -> str:
    return "".join("\\%03o" % ord(c) if ord(c) < 32 or c == "\\" else c for c in text)


class Sanitizer:
    """A character at a time; what each character becomes."""

    def __init__(self):
        self.state = "text"  # text, esc, csi, string, string_esc, charset
        self.counter = 0
        self.string_head = True

    def stand_in(self, ch):
        self.counter += 1
        code = ord(ch)
        if "a" <= ch <= "z":
            return chr(ord("a") + (code * 7 + self.counter) % 26)
        if "A" <= ch <= "Z":
            return chr(ord("A") + (code * 7 + self.counter) % 26)
        if "0" <= ch <= "9":
            return chr(ord("0") + (code + self.counter) % 10)
        if code < 128 or any(low <= code <= high for low, high in KEEP_RANGES):
            return ch
        if unicodedata.east_asian_width(ch) in ("W", "F"):
            return "字"
        if unicodedata.category(ch)[0] in "LN":
            return "x"
        return ch

    def feed(self, ch):
        state = self.state
        if state == "text":
            if ch == "\x1b":
                self.state = "esc"
                return ch
            return ch if ord(ch) < 32 or ord(ch) == 0x7F else self.stand_in(ch)
        if state == "esc":
            if ch == "[":
                self.state = "csi"
            elif ch in "]P_^":
                self.state, self.string_head = "string", True
            elif ch in "()*+#%":
                self.state = "charset"
            else:
                self.state = "text"
            return ch
        if state == "charset":
            self.state = "text"
            return ch
        if state == "csi":
            if "\x40" <= ch <= "\x7e":
                self.state = "text"
            return ch
        if state in ("string", "string_esc"):
            if ch == "\x07":
                self.state = "text"
                return ch
            if ch == "\x1b":
                self.state = "string_esc"
                return ch
            if state == "string_esc":
                self.state = "text" if ch == "\\" else "string"
                return ch
            if ch == ";":
                self.string_head = False
                return ch
            return ch if self.string_head or not ch.isalnum() else "x"
        return ch


records = []
with open(raw) as source:
    for record in map(json.loads, source):
        line = base64.b64decode(record["line"])
        if line.startswith(prefix):
            records.append((record["t"], unescape(line[len(prefix):])))

decoder = codecs.getincrementaldecoder("utf-8")("replace")
sanitizer = Sanitizer()
with open(out, "w") as sink:
    for t, data in records:
        text = "".join(sanitizer.feed(ch) for ch in decoder.decode(data))
        sink.write(json.dumps({"t": t, "d": escape(text)}, ensure_ascii=False) + "\n")
print(f"{len(records)} outputs")
