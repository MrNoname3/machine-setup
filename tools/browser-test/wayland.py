"""Wayland backend: importing it replaces browser_test's X11 screen reads and
XTest input with Cinnamon's area screenshot over D-Bus (Spectacle's on KDE)
and the virtual devices of uinputd.py, and starts Brave as a native Wayland
client."""
import os
import socket
import struct
import subprocess
import tempfile
import time
import zlib

import browser_test as bt

os.environ.setdefault("DBUS_SESSION_BUS_ADDRESS", f"unix:path=/run/user/{os.getuid()}/bus")
SOCK = "/var/tmp/uinputd.sock"


def _send(cmd: str) -> None:
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        s.connect(SOCK)
    except OSError as e:
        raise RuntimeError(f"no {SOCK}: start uinputd.py as root first") from e
    s.sendall((cmd + "\n").encode())
    s.recv(16)
    s.close()


def _png_rgb(data: bytes) -> bt.Region:
    pos, chunks, w, h, ct = 8, b"", 0, 0, 2
    while pos < len(data):
        n, typ = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + n]
        if typ == b"IHDR":
            w, h, _, ct = struct.unpack(">IIBB", body[:10])
        elif typ == b"IDAT":
            chunks += body
        pos += 12 + n
    bpp = 4 if ct == 6 else 3
    raw, stride = zlib.decompress(chunks), w * bpp
    out, prev, i = bytearray(), bytearray(stride), 0
    for _ in range(h):
        f, line = raw[i], bytearray(raw[i + 1:i + 1 + stride])
        i += 1 + stride
        for x in range(stride):
            a = line[x - bpp] if x >= bpp else 0
            b, c = prev[x], prev[x - bpp] if x >= bpp else 0
            if f == 1:
                line[x] = (line[x] + a) & 255
            elif f == 2:
                line[x] = (line[x] + b) & 255
            elif f == 3:
                line[x] = (line[x] + ((a + b) >> 1)) & 255
            elif f == 4:
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                line[x] = (line[x] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        out += line
        prev = line
    return w, h, bpp, out


def _crop(shot: bt.Region, x: int, y: int, w: int, h: int) -> bt.Region:
    sw, _, bpp, px = shot
    out = bytearray()
    for yy in range(y, y + h):
        out += px[(yy * sw + x) * bpp:(yy * sw + x + w) * bpp]
    return w, h, bpp, out


def area_kde(x: int, y: int, w: int, h: int) -> bt.Region:
    """KWin hands screenshots only to the programs it trusts, Spectacle among
    them: a shot of the whole screen, cut to the area."""
    with tempfile.TemporaryDirectory(dir="/var/tmp") as tmp:
        fn = os.path.join(tmp, "shot.png")
        subprocess.run(["spectacle", "--background", "--nonotify", "--fullscreen", "--output", fn],
                       check=True, capture_output=True)
        with open(fn, "rb") as f:
            data = f.read()
    return _crop(_png_rgb(data), x, y, w, h)


def area(x: int, y: int, w: int, h: int) -> bt.Region:
    if "KDE" in os.environ.get("XDG_CURRENT_DESKTOP", ""):
        return area_kde(x, y, w, h)
    with tempfile.TemporaryDirectory(dir="/var/tmp") as tmp:
        return _png_rgb(_cinnamon_shot(os.path.join(tmp, "shot.png"), x, y, w, h))


def _cinnamon_shot(fn: str, x: int, y: int, w: int, h: int) -> bytes:
    subprocess.run(["busctl", "--user", "call", "org.Cinnamon", "/org/Cinnamon", "org.Cinnamon", "ScreenshotArea",
                    "biiiibs", "false", str(x), str(y), str(w), str(h), "false", fn], check=True, capture_output=True)
    data = b""
    for _ in range(250):  # Cinnamon writes the file after the call returns
        if os.path.exists(fn):
            with open(fn, "rb") as f:
                data = f.read()
            if data.endswith(b"IEND\xaeB`\x82"):
                break
        time.sleep(0.02)
    else:
        raise RuntimeError("no screenshot from Cinnamon")
    return data


def region_stats(_shot: bt.Shot, x0: float, y0: float, x1: float, y1: float, step: int = 8) -> bt.RegionStats:
    W, H = bt.SCREEN_W, bt.SCREEN_H
    w, h, bpp, px = area(int(x0 * W), int(y0 * H), int((x1 - x0) * W), int((y1 - y0) * H))
    white = black = n = rs = gs = bs = 0
    sig: list[tuple[int, int, int]] = []
    for yy in range(0, h, step):
        for xx in range(0, w, step):
            o = (yy * w + xx) * bpp
            r, g, b = px[o], px[o + 1], px[o + 2]
            n += 1
            rs += r
            gs += g
            bs += b
            white += r > 235 and g > 235 and b > 235
            black += r < 20 and g < 20 and b < 20
            sig.append((r >> 4, g >> 4, b >> 4))
    return {"white": white / n, "black": black / n, "mean": (rs // n, gs // n, bs // n), "sig": sig}


def screen() -> bt.Shot:
    return None


def region(_shot: bt.Shot, x0: float, y0: float, x1: float, y1: float) -> bt.Region:
    return area(int(x0 * bt.SCREEN_W), int(y0 * bt.SCREEN_H),
                int((x1 - x0) * bt.SCREEN_W), int((y1 - y0) * bt.SCREEN_H))


def move(x: int, y: int) -> None:
    _send(f"move {x} {y}")


def click(x: int, y: int, button: int = 1) -> None:
    _send(f"click {x} {y} {button}")


def keys(*names: str) -> None:
    _send("keys " + " ".join(names))


def session_env() -> dict[str, str]:
    return {"WAYLAND_DISPLAY": os.environ.get("WAYLAND_DISPLAY", "wayland-0"), "XDG_SESSION_TYPE": "wayland"}


def browser_flags() -> list[str]:
    return [] if os.environ.get("BT_NO_OZONE") else ["--ozone-platform=wayland"]


bt.screen = screen
bt.region_stats = region_stats
bt.region = region
bt.move = move
bt.click = click
bt.keys = keys
bt.session_env = session_env
bt.browser_flags = browser_flags
