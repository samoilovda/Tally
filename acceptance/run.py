#!/usr/bin/env python3
"""Запуск: python3 acceptance/run.py <путь к tally-cli>. Не менять."""
import os, subprocess, sys, tempfile
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, here)
from cases import CASES
bad = total = 0
for cid, lines, want in CASES:
    assert len(lines) == len(want), cid
    with tempfile.NamedTemporaryFile("w", suffix=".txt", encoding="utf-8") as f:
        f.write("\n".join(lines)); f.flush()
        p = subprocess.run([sys.argv[1], "--now", "2026-12-10", "--rates", os.path.join(here, "rates.json"), f.name],
                           capture_output=True, text=True, timeout=20)
    got = p.stdout.split("\n")
    if got and got[-1] == "" and len(got) == len(lines) + 1: got.pop()
    if p.returncode or len(got) != len(lines):
        print(f"FAIL {cid}: код {p.returncode}, строк {len(got)} из {len(lines)}; {p.stderr[:200]}"); bad += len(lines); total += len(lines); continue
    for l, w, g in zip(lines, want, got):
        total += 1
        if w != g: bad += 1; print(f"FAIL {cid}: {l!r}: ждали {w!r}, получили {g!r}")
print(f"{total - bad}/{total}")
sys.exit(bool(bad))
