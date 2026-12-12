#!/usr/bin/env python3
"""readlat.py FILE OUT — O_DIRECT 4 KiB random reads from FILE every 100 ms until SIGINT/SIGTERM;
the raw samples go to OUT as JSON."""
import json
import mmap
import os
import random
import signal
import sys
import time
from types import FrameType

path, out = sys.argv[1:3]
stop: list[int] = []


def on_signal(_signum: int, _frame: FrameType | None) -> None:
    stop.append(1)


for s in (signal.SIGINT, signal.SIGTERM):
    signal.signal(s, on_signal)
fd = os.open(path, os.O_RDONLY | os.O_DIRECT)
blocks = os.fstat(fd).st_size // 4096
buf = mmap.mmap(-1, 4096)
m0 = time.monotonic()
t0 = time.time()
lat: list[tuple[float, float]] = []
while not stop:
    start = time.monotonic()
    os.preadv(fd, [buf], random.randrange(blocks) * 4096)
    lat.append((round(start - m0, 2), round((time.monotonic() - start) * 1000, 2)))
    time.sleep(max(0, 0.1 - (time.monotonic() - start)))
with open(out, "w") as f:
    json.dump({"t0": t0, "lat": lat}, f)
