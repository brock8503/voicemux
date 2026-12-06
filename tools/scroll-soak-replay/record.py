#!/usr/bin/env python3
"""Record a tmux control-mode stream with its timing, from a private tmux server (-L), for the scroll soak's replay.

    record.py <socket-name> <seconds> <raw-out.jsonl>

Attaches `tmux -L <socket> -C attach` and writes every line it reads as {"t": <ms since start>, "line": <its bytes, base64>} to
raw-out.jsonl. The raw file holds whatever the pane printed: keep it in a private scratch folder and sanitize it
(sanitize.py) before it goes anywhere else; delete it after.
"""
import base64
import json
import subprocess
import sys
import time

socket, seconds, out = sys.argv[1], float(sys.argv[2]), sys.argv[3]
proc = subprocess.Popen(
    ["tmux", "-L", socket, "-C", "attach"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0
)
start = time.monotonic()
with open(out, "w") as f:
    buffer = b""
    while time.monotonic() - start < seconds:
        chunk = proc.stdout.read1(65536) if hasattr(proc.stdout, "read1") else proc.stdout.read(4096)
        if not chunk:
            break
        now = int((time.monotonic() - start) * 1000)
        buffer += chunk
        *lines, buffer = buffer.split(b"\n")
        for line in lines:
            # Raw bytes: tmux splits a pane's output at any byte, mid-character too.
            f.write(json.dumps({"t": now, "line": base64.b64encode(line).decode()}) + "\n")
proc.stdin.write(b"detach-client\n")
proc.stdin.flush()
proc.wait(timeout=5)
