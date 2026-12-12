# iwlwifi-akm-patch — the Intel 3160 lists networks with five or more AKM suites

The Intel Dual Band Wireless-AC 3160 never lists a network whose beacon
advertises five or more AKM suites in its RSN element: WPA3 transition mode
(PSK, SAE) together with 802.11r and management frame protection is exactly
that (PSK, FT-PSK, PSK-SHA256, SAE, FT-SAE). The beacon is dropped inside the
card's firmware, so the driver, the kernel and `iw scan` never see it, while
neighbouring networks with vendor-specific elements are listed. The firmware
API the kernel loads is `iwlwifi-3160-17.ucode`, the newest the driver lists.

[iwlwifi-akm-patch.py](iwlwifi-akm-patch.py) fixes that by moving one branch in the
firmware. Nothing from the firmware is in this directory — only the bytes it
looks for and the hashes of the build it was tried on. Without the patch the
alternative is a router that advertises four AKM suites at most.

## What the firmware does

The firmware parses the elements of every beacon during a scan. A table
(id → handler slot, then handler pointer) picks the handler of each element;
the RSN element (48) has one, the mobility domain element (54) has none and is
skipped, and vendor-specific elements (221) have one. The RSN handler reads
the pairwise and AKM suites into two arrays of four entries and rejects the
element when either count is five or more:

```
brge.d r0,5,<reject>      ; pairwise count (and, further on, the AKM count)
...
reject: mov_s r0,0        ; the walk over the elements drops the whole beacon
```

The patch retargets the AKM guard's branch to the handler's success exit
instead, so an element with five or more AKM suites is accepted and its suites
are left unread (the arrays are not made larger, so nothing can overflow; the
host reads the suites from the raw element it is handed). Four bytes of the
runtime code section change, one of them in value (`0f087301` → `31087301`).
The pairwise guard is untouched, as is every other firmware image in the file.

The firmware's matching of received beacons against cipher and AKM
requirements (0x21934, through the suite check at 0x1aa20) is the one reader
of the arrays the decompiled code shows. The handler stores the AKM count as
the element advertises it, before the guard, and the check walks that many
entries and stops at the first one that is not a standard suite. For an element
with five or more suites the first four entries are those of an earlier element
and the rest are the words that follow the array in the firmware's data RAM, so
that match can come out wrong for such a network. It only reads.

## Keeping it

`iwlwifi-akm-patch apply` reads the packaged firmware (`/usr/lib/firmware`),
and writes the patched copy to `/lib/firmware/updates`, the first place the
kernel looks and one no package owns. It finds the code by its bytes — the
handler's code and the success exit 0x32 bytes on — not by an offset, so a
rebuilt firmware with the same handler is patched too, and anything else is
left alone: the earlier patched file stays, the failure goes to the journal and
to every graphical session, and `status` fails. It also refuses when the driver
would load a newer 3160 firmware API than the patched one.

The role runs it after every apt run (`DPkg::Post-Invoke`) and at boot, so a
new `linux-firmware` package is patched without a playbook run. The driver
loads the firmware when it starts, so a change takes effect after a reboot, or
`sudo modprobe -r iwlwifi && sudo modprobe iwlwifi` (the module's remove hook
takes `iwlmvm` and `mac80211` with it). The running `wpa_supplicant` keeps the
driver capabilities it read when the interface appeared, and after a reload
those are empty: it offers neither SAE nor FT until
`sudo systemctl restart wpa_supplicant`.

## Patched or packaged

`iwlwifi_akm_patch_state` in the host's variables: `patched` (the default) or
`original`. By hand, on the machine:

```
sudo iwlwifi-akm-patch off      # the packaged firmware, and it stays so
sudo iwlwifi-akm-patch on
iwlwifi-akm-patch status        # current / not installed / does not fit
```

The switch is the file `/etc/iwlwifi-akm-patch.off`, which the role writes and
removes.

## Tests

```
python3 -I -m unittest discover -s tools/iwlwifi-akm-patch -p 'test_*.py'
```

runs on a synthetic firmware, and also on a packaged one when
`IWLWIFI_TEST_FW` names a decompressed `iwlwifi-3160-17.ucode`: the patched
copy must differ in the four bytes alone, and match the recorded hash if the
build is the one it was tried on.

## How it was found

The firmware's code is ARCompact (ARC700), little-endian, loaded from the
`SEC_RT` section (type 19) at address 0. [Ghidra](https://ghidra-sre.org/)
decompiles it with Nicolas Iooss's ARCompact module (`ARCompact:LE:32:default`,
the `arcompact` branch of github.com/niooss-ledger/ghidra; compile
`ARCompact.slaspec` with `sleigh` and put it in Ghidra's user extensions, with
the `.slaspec` next to the `.sla`). Import the section at 0x0 and the data
section (type 19, destination 0x800000) as a block there. The addresses in
the build tried:

| What | Where |
| --- | --- |
| walk over the elements of a beacon | 0x19808 |
| element id → handler slot | data 0x802c68 |
| handler table, 8 bytes a slot (pointer; id at +6) | data 0x802be8 |
| RSN handler | 0x149a4 |
| guard on the pairwise count / on the AKM count | 0x149f2 / 0x14a2a |
| success exit the AKM guard is sent to | 0x14a58 |

[ghidra/](ghidra/) holds three headless post-scripts: `DumpFunc` (decompile
the function at an address, with its callers), `Disasm` (an instruction
listing) and `PokeDisasm` (write bytes, disassemble them: how a hand-encoded
branch is checked). Ghidra's ARC assembler cannot encode a compare-and-branch
or a load, so the new branch was derived from two existing ones with the same
condition (the displacement is the low bits of the first halfword) and read
back with `PokeDisasm`.

The cause was shown by injecting beacons: a router's beacon with its RSN
element rebuilt with a chosen AKM list, sent from a second card in monitor
mode (each frame needs a fresh sequence number, or the receiver's duplicate
filter drops it) while the 3160 scanned. Four identical PSK suites were listed,
five were not.

The patched firmware lists the network, and the card associates with it.
