"""Tests of ai-re's ESP8266 images: what comes out as an ELF, and what is not one."""
import importlib.util
import struct
import unittest
from pathlib import Path
from types import ModuleType


def load() -> ModuleType:
    path = Path(__file__).parents[1] / "files" / "ai-re.py"
    spec = importlib.util.spec_from_file_location("ai_re", path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


ai_re = load()
ENTRY = 0x40100028
RAM = [(0x3FFE8000, b"data" * 4), (0x40100000, b"code" * 8)]
FLASH = (0x40201010, b"flash code..")


def image(segments: list[tuple[int, bytes]], extra: bytes = b"") -> bytes:
    out = struct.pack("<BBBBI", 0xE9, len(segments), 0, 0, ENTRY) + extra
    for addr, content in segments:
        out += struct.pack("<II", addr, len(content)) + content
    return out


def loaded(elf: bytes) -> tuple[int, list[tuple[int, bytes]]]:
    """The entry point and what an ELF loader puts where."""
    entry, table = struct.unpack_from("<II", elf, 24)
    count = struct.unpack_from("<H", elf, 44)[0]
    out: list[tuple[int, bytes]] = []
    for i in range(count):
        _, offset, addr, _, size = struct.unpack_from("<5I", elf, table + 32 * i)
        out.append((addr, elf[offset:offset + size]))
    return entry, out


class Esp8266Elf(unittest.TestCase):
    def check(self, data: bytes, segments: list[tuple[int, bytes]]) -> None:
        elf = ai_re.esp8266_elf(data)
        self.assertIsNotNone(elf)
        self.assertEqual(struct.unpack_from("<HH", elf, 16), (2, 94))
        self.assertEqual(loaded(elf), (ENTRY, segments))

    def test_version_1(self) -> None:
        self.check(image([*RAM, FLASH]), [*RAM, FLASH])

    def test_application_behind_a_boot_loader(self) -> None:
        boot = image([(0x4010F000, b"boot")]).ljust(0x1000, b"\xff")
        self.check(boot + image([FLASH, *RAM]), [FLASH, *RAM])

    def test_version_2(self) -> None:
        header = struct.pack("<BBBBIII", 0xEA, 4, 0, 0, ENTRY, 0, len(FLASH[1]))
        slot = header + FLASH[1] + image(RAM)
        self.check(slot, [FLASH, *RAM])
        self.check(b"\xff" * 0x1000 + slot, [FLASH, *RAM])

    def test_rtos_sdk_header(self) -> None:
        self.check(image([FLASH, *RAM], extra=bytes(16)), [FLASH, *RAM])

    def test_not_an_esp8266_image(self) -> None:
        esp32 = image([(0x3F400020, b"rodata.."), (0x400D0020, b"text")], extra=bytes(16))
        truncated = image([*RAM, FLASH])[:-1]
        for data in (b"", b"\xe9", b"\xea\x04", b"\x7fELF" + bytes(60), esp32, truncated,
                     image([]) + bytes(64)):
            self.assertIsNone(ai_re.esp8266_elf(data))


if __name__ == "__main__":
    unittest.main()
