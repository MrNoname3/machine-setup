"""Tests for iwlwifi-akm-patch on a synthetic firmware file that holds only the
handler's code, and, when IWLWIFI_TEST_FW names a packaged iwlwifi-3160-17.ucode
(decompressed), on that file: the patched copy must differ in the guard's four
bytes alone, and match the recorded hash when the build is a tested one."""
import hashlib
import importlib.machinery
import importlib.util
import os
import struct
import subprocess
import sys
import tempfile
import unittest
from typing import Any, override

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.join(HERE, "iwlwifi-akm-patch.py")
loader = importlib.machinery.SourceFileLoader("akm", TOOL)
spec = importlib.util.spec_from_loader("akm", loader)
assert spec is not None
module = importlib.util.module_from_spec(spec)
loader.exec_module(module)
akm: Any = module


def firmware(code: bytes) -> bytes:
    """A TLV container with one unrelated TLV and the runtime section `code`."""
    head = bytes(4) + struct.pack("<I", akm.MAGIC) + bytes(80)
    other = struct.pack("<II", 1, 4) + bytes(4)
    section = struct.pack("<I", 0) + code
    section += bytes(-len(section) % 4)
    return head + other + struct.pack("<II", akm.SEC_RT, 4 + len(code)) + section


def handler(gap: int | None = None) -> bytes:
    if gap is None:
        gap = 0x32 - len(akm.ANCHOR)
    return bytes(100) + akm.ANCHOR + bytes(gap) + akm.TAIL + bytes(50)


class Patch(unittest.TestCase):
    def test_moves_only_the_guard(self):
        fw = firmware(handler())
        out = akm.patch(fw)
        diff = [i for i in range(len(fw)) if fw[i] != out[i]]
        self.assertEqual(len(out), len(fw))
        self.assertEqual(len(diff), 1)
        self.assertEqual(out[diff[0]:diff[0] + 4], akm.NEW)
        self.assertEqual(fw[diff[0]:diff[0] + 4], akm.OLD)

    def test_refuses_code_that_does_not_fit(self):
        with self.assertRaises(akm.NoFit):
            akm.patch(firmware(bytes(300)))
        with self.assertRaises(akm.NoFit):
            akm.patch(firmware(handler(gap=40)))  # success exit elsewhere
        with self.assertRaises(akm.NoFit):
            akm.patch(firmware(handler() + handler()))  # ambiguous
        with self.assertRaises(akm.NoFit):
            akm.patch(bytes(200))  # not a firmware file

    def test_ignores_other_sections(self):
        head = bytes(4) + struct.pack("<I", akm.MAGIC) + bytes(80)
        wowlan = struct.pack("<II", 21, 4 + 200) + struct.pack("<I", 0) + handler()[:200]
        with self.assertRaises(akm.NoFit):
            akm.patch(head + wowlan)


class Command(unittest.TestCase):
    tmp: tempfile.TemporaryDirectory[str]
    fwdir: str
    out: str
    switch: str
    fw: bytes

    @override
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.fwdir = os.path.join(self.tmp.name, "fw")
        self.out = os.path.join(self.tmp.name, "updates")
        self.switch = os.path.join(self.tmp.name, "off")
        os.mkdir(self.fwdir)
        self.fw = firmware(handler())
        with open(os.path.join(self.fwdir, akm.FW_NAME), "wb") as f:
            f.write(self.fw)

    @override
    def tearDown(self) -> None:
        self.tmp.cleanup()

    def run_tool(self, command: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, "-I", TOOL, command, "--fwdir", self.fwdir, "--out", self.out,
             "--switch", self.switch, "--driver-max", "17"],
            capture_output=True, text=True)

    def installed(self) -> bytes | None:
        path = os.path.join(self.out, akm.FW_NAME)
        if not os.path.exists(path):
            return None
        with open(path, "rb") as f:
            return f.read()

    def test_apply_is_idempotent_and_status_follows(self):
        self.assertEqual(self.run_tool("status").returncode, 1)
        self.assertEqual(self.run_tool("apply").returncode, 0)
        self.assertEqual(self.installed(), akm.patch(self.fw))
        self.assertEqual(self.run_tool("apply").stdout.strip(), "unchanged")
        self.assertEqual(self.run_tool("status").returncode, 0)

    def test_switch_off_restores_the_packaged_firmware(self):
        self.run_tool("apply")
        self.assertIsNotNone(self.installed())
        self.assertEqual(self.run_tool("off").returncode, 0)
        self.assertIsNone(self.installed())
        self.assertEqual(self.run_tool("status").returncode, 0)
        self.assertEqual(self.run_tool("apply").returncode, 0)  # the hook runs it again
        self.assertIsNone(self.installed())
        self.assertEqual(self.run_tool("on").returncode, 0)
        self.assertEqual(self.installed(), akm.patch(self.fw))

    def test_new_firmware_is_patched_anew(self):
        self.run_tool("apply")
        newer = firmware(handler() + bytes([1]))
        with open(os.path.join(self.fwdir, akm.FW_NAME), "wb") as f:
            f.write(newer)
        self.assertEqual(self.run_tool("status").returncode, 1)
        self.run_tool("apply")
        self.assertEqual(self.installed(), akm.patch(newer))

    def test_unfit_firmware_keeps_the_earlier_patched_file(self):
        self.run_tool("apply")
        before = self.installed()
        with open(os.path.join(self.fwdir, akm.FW_NAME), "wb") as f:
            f.write(firmware(bytes(300)))
        result = self.run_tool("apply")
        self.assertEqual(result.returncode, 1)
        self.assertIn("does not fit", result.stderr)
        self.assertEqual(self.installed(), before)
        self.assertEqual(self.run_tool("status").returncode, 1)

    def test_newer_api_than_the_patched_one_is_refused(self):
        with open(os.path.join(self.fwdir, "iwlwifi-3160-18.ucode"), "wb") as f:
            f.write(self.fw)
        result = subprocess.run(
            [sys.executable, "-I", TOOL, "apply", "--fwdir", self.fwdir, "--out", self.out,
             "--switch", self.switch, "--driver-max", "18"], capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        self.assertIsNone(self.installed())


@unittest.skipUnless(os.environ.get("IWLWIFI_TEST_FW"), "IWLWIFI_TEST_FW not set")
class PackagedFirmware(unittest.TestCase):
    def test_patched_copy(self):
        with open(os.environ["IWLWIFI_TEST_FW"], "rb") as f:
            fw = f.read()
        out = akm.patch(fw)
        diff = [i for i in range(len(fw)) if fw[i] != out[i]]
        self.assertEqual(len(diff), 1)
        self.assertEqual(out[diff[0]:diff[0] + 4], akm.NEW)
        known = akm.TESTED.get(hashlib.sha256(fw).hexdigest())
        if known:
            self.assertEqual(hashlib.sha256(out).hexdigest(), known)


if __name__ == "__main__":
    unittest.main()
