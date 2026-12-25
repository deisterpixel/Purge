"""Decode engine records: one JSON array per record."""
import json, sys
f = sys.stdin.buffer.read().split(b"\0")[:-1]
i = 0
while i < len(f):
    n = int(f[i + 1])
    print(json.dumps([x.decode() for x in [f[i], *f[i + 2:i + 2 + n]]], ensure_ascii=False))
    i += 2 + n
