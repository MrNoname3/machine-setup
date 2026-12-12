#!/usr/bin/python3
"""Patch the Intel 3160's iwlwifi firmware so it lists networks with five or
more AKM suites (see README.md).

  iwlwifi-akm-patch apply    write the patched firmware to the updates directory
  iwlwifi-akm-patch status   is the installed state the one apply would leave
  iwlwifi-akm-patch off      switch the patch off: the packaged firmware loads again
  iwlwifi-akm-patch on       switch it on again

The switch is the file SWITCH_OFF: while it exists, apply leaves the packaged
firmware in place instead of patching it. The packaged firmware is only read;
the driver picks a change up when it next loads. Exit status: 0 done / current,
1 not current (status) or the patch does not fit this firmware.
"""
import argparse
import contextlib
import glob
import hashlib
import lzma
import os
import re
import struct
import subprocess
import sys
import syslog
import tempfile
from collections.abc import Callable, Iterator

FW_API = 17
FW_NAME = f"iwlwifi-3160-{FW_API}.ucode"
FW_DIR = "/usr/lib/firmware"
OUT_DIR = "/lib/firmware/updates"
SWITCH_OFF = "/etc/iwlwifi-akm-patch.off"

HEADER = 88  # zero, magic, human-readable name (64), version, build, ignore (8)
MAGIC = 0x0A4C5749
SEC_RT = 19  # the code section of the regular runtime image

# The RSN element's handler, in the runtime code: its AKM-count guard, `brge.d
# r0,5,<reject>` (OLD), sits at ANCHOR[GUARD:GUARD+4]. NEW is the same branch
# with the target moved TAIL_AT bytes on to TAIL, the handler's success exit.
# Both ends are matched, so a firmware this does not fit is left alone.
ANCHOR = bytes.fromhex("0c1000210f08730162bd02b80b0d051000d817f000de0af0")
GUARD = 4
OLD = bytes.fromhex("0f087301")
NEW = bytes.fromhex("31087301")
TAIL = bytes.fromhex("cf71a000000c0481b86004a101d8")
TAIL_AT = 0x32

# The builds the patch was tried on: the packaged firmware's SHA-256 and the
# patched file's.
TESTED = {
    "0e893c1ed74c3186047508e93442b2d71a07dd5fac00d9dbdb68f34407d7be14":
        "29623ad88fe9b11d4678137d7c586f70619812f9be3efd4bac1457328aa7e21a",
}


class NoFit(Exception):
    """The firmware is not one the patch fits."""


def read_stock(fwdir: str) -> bytes:
    path = os.path.join(fwdir, FW_NAME)
    if os.path.exists(path):
        with open(path, "rb") as f:
            return f.read()
    path = os.path.join(fwdir, FW_NAME + ".xz")
    if os.path.exists(path):
        with lzma.open(path, "rb") as f:
            return f.read()
    path = os.path.join(fwdir, FW_NAME + ".zst")
    if os.path.exists(path):
        return subprocess.run(["zstd", "-dc", path], check=True, capture_output=True).stdout
    raise NoFit(f"no {FW_NAME} in {fwdir}")


def sections(fw: bytes) -> Iterator[tuple[int, int, int, int]]:
    """(type, destination, payload offset, payload length) of every section TLV."""
    if len(fw) < HEADER or struct.unpack_from("<I", fw, 4)[0] != MAGIC:
        raise NoFit("not an iwlwifi firmware file")
    off = HEADER
    while off + 8 <= len(fw):
        kind, length = struct.unpack_from("<II", fw, off)
        if length >= 4 and off + 8 + length <= len(fw) and kind == SEC_RT:
            yield kind, struct.unpack_from("<I", fw, off + 8)[0], off + 12, length - 4
        off += 8 + ((length + 3) & ~3)


def patch(fw: bytes) -> bytes:
    """The firmware with the AKM-count guard moved, or NoFit."""
    sites: list[int] = []
    for _, dest, start, length in sections(fw):
        if dest != 0:
            continue
        code = fw[start:start + length]
        at = code.find(ANCHOR)
        if at < 0:
            continue
        if code.find(ANCHOR, at + 1) >= 0:
            raise NoFit("the handler's code appears twice")
        if code[at + TAIL_AT:at + TAIL_AT + len(TAIL)] != TAIL:
            raise NoFit("the handler's success exit is not where the patch expects it")
        sites.append(start + at + GUARD)
    if len(sites) != 1:
        raise NoFit(f"found the RSN handler {len(sites)} times, expected once")
    out = bytearray(fw)
    assert out[sites[0]:sites[0] + 4] == OLD
    out[sites[0]:sites[0] + 4] = NEW
    return bytes(out)


def driver_check(fwdir: str, driver_max: int | None) -> None:
    """The 3160 firmware the driver loads must be the patched one: it takes the
    newest API it supports that a file exists for."""
    if driver_max is None:
        try:
            out = subprocess.run(["modinfo", "-F", "firmware", "iwlwifi"], check=True,
                                 capture_output=True, text=True).stdout
            driver_max = max(int(n) for n in re.findall(r"iwlwifi-3160-(\d+)\.ucode", out))
        except (OSError, subprocess.CalledProcessError, ValueError):
            driver_max = None
    found = [int(n) for p in glob.glob(os.path.join(fwdir, "iwlwifi-3160-*.ucode*"))
             for n in re.findall(r"3160-(\d+)\.ucode", p)]
    loaded = max((n for n in found if driver_max is None or n <= driver_max), default=None)
    if loaded != FW_API:
        raise NoFit(f"the driver would load firmware API {loaded}, not {FW_API}")


def alert(message: str) -> None:
    """Journal and, best effort, every graphical session."""
    syslog.openlog("iwlwifi-akm-patch")
    syslog.syslog(syslog.LOG_ERR, message)
    print(message, file=sys.stderr)
    if os.geteuid() != 0:
        return
    try:
        sessions = subprocess.run(["loginctl", "list-sessions", "--no-legend", "--no-pager"],
                                  capture_output=True, text=True, timeout=10).stdout.splitlines()
    except (OSError, subprocess.SubprocessError):
        return
    for line in sessions:
        fields = line.split()
        if len(fields) < 3:
            continue
        session, uid, user = fields[:3]
        try:
            kind = subprocess.run(["loginctl", "show-session", session, "-p", "Type", "--value"],
                                  capture_output=True, text=True, timeout=10).stdout.strip()
            if kind in ("x11", "wayland"):
                subprocess.run(["runuser", "-u", user, "--", "notify-send", "-u", "critical",
                                "-i", "network-wireless", "Wi-Fi firmware patch", message],
                               env={"DBUS_SESSION_BUS_ADDRESS": f"unix:path=/run/user/{uid}/bus",
                                    "PATH": "/usr/sbin:/usr/bin:/sbin:/bin"},
                               capture_output=True, timeout=10)
        except (OSError, subprocess.SubprocessError):
            pass


def installed(out_dir: str) -> bytes | None:
    path = os.path.join(out_dir, FW_NAME)
    try:
        with open(path, "rb") as f:
            return f.read()
    except FileNotFoundError:
        return None


def switched_off(args: argparse.Namespace) -> bool:
    return os.path.exists(args.switch)


def remove(args: argparse.Namespace) -> bool:
    try:
        os.unlink(os.path.join(args.out, FW_NAME))
        return True
    except FileNotFoundError:
        return False


def build(args: argparse.Namespace) -> tuple[bytes, bytes]:
    stock = read_stock(args.fwdir)
    driver_check(args.fwdir, args.driver_max)
    patched = patch(stock)
    assert len(patched) == len(stock)
    return stock, patched


def cmd_apply(args: argparse.Namespace) -> int:
    if switched_off(args):
        print("switched off, packaged firmware" + (" (patched file removed)" if remove(args) else ""))
        return 0
    try:
        stock, patched = build(args)
    except (NoFit, subprocess.CalledProcessError, OSError) as err:
        alert(f"the Wi-Fi firmware patch does not fit the installed firmware ({err}); "
              f"an earlier patched file stays in {args.out}")
        return 1
    if installed(args.out) == patched:
        if not args.quiet:
            print("unchanged")
        return 0
    os.makedirs(args.out, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=args.out, prefix=".iwlwifi-akm-patch.")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(patched)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, 0o644)
        os.replace(tmp, os.path.join(args.out, FW_NAME))
    except BaseException:
        os.unlink(tmp)
        raise
    tested = TESTED.get(hashlib.sha256(stock).hexdigest()) == hashlib.sha256(patched).hexdigest()
    print("patched" + ("" if tested else " (a firmware build the patch was not tried on)"))
    return 0


def cmd_status(args: argparse.Namespace) -> int:
    if switched_off(args):
        if installed(args.out) is None:
            print("switched off, packaged firmware")
            return 0
        print("switched off, but a patched file is still installed")
        return 1
    try:
        _, patched = build(args)
    except (NoFit, subprocess.CalledProcessError, OSError) as err:
        print(f"does not fit: {err}")
        return 1
    if installed(args.out) == patched:
        print("current")
        return 0
    print("not installed or out of date")
    return 1


def cmd_off(args: argparse.Namespace) -> int:
    with open(args.switch, "w") as f:
        f.write("The Wi-Fi firmware patch is off; run iwlwifi-akm-patch on to switch it on.\n")
    return cmd_apply(args)


def cmd_on(args: argparse.Namespace) -> int:
    with contextlib.suppress(FileNotFoundError):
        os.unlink(args.switch)
    return cmd_apply(args)


def main() -> int:
    parser = argparse.ArgumentParser(description=(__doc__ or "").splitlines()[0])
    parser.add_argument("command", choices=("apply", "status", "off", "on"))
    parser.add_argument("--fwdir", default=FW_DIR, help="where the packaged firmware is")
    parser.add_argument("--out", default=OUT_DIR, help="where the patched firmware goes")
    parser.add_argument("--switch", default=SWITCH_OFF, help="the file that switches the patch off")
    parser.add_argument("--driver-max", type=int, help="the newest 3160 API the driver supports (default: ask modinfo)")
    parser.add_argument("--quiet", action="store_true", help="say nothing when there is nothing to do")
    args = parser.parse_args()
    commands: dict[str, Callable[[argparse.Namespace], int]] = {
        "apply": cmd_apply, "status": cmd_status, "off": cmd_off, "on": cmd_on,
    }
    return commands[args.command](args)


if __name__ == "__main__":
    sys.exit(main())
