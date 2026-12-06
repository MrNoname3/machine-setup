# Re-flashing an SMI SATA SSD with the factory tool

How a cheap Silicon Motion SATA SSD (SM2258XT here; SM2259XT and SM2246XT
are similar) gets re-initialised with SMI's mass-production tool, MPTool,
from winpe-remote. Re-flashing rebuilds the flash translation layer from
scratch, which is what helps when a drive has lost its mapping: it reports a
wrong size, its writes revert after a reset, or it no longer accepts TRIM.
**It erases the whole drive.**

MPTool may not be redistributed. It goes into the ISO with `build.sh -x`, or
is copied over afterwards with `winpe.sh push`, never into this repository.
Packages circulate on SSD forums, usbdev.ru keeps a catalogue of them.

## What is needed

- **A USB–SATA bridge** to attach the drive. On the motherboard's own SATA
  ports MPTool fails: in AHCI mode with "Not MPISP Mode", in IDE mode with
  "Download MPISP fail". Through a bridge that passes ATA commands through
  (a Genesys Logic one, USB ID 05e3:0731, did) it works.
- **The flash ID** of the drive, read with Ochkin Vadim's *SMI Flash ID*
  tool (`smi_flash_id`). It names the controller, the NAND part and the
  firmware family, and that decides the package.
- **An MPTool package for that controller and that NAND**, named like
  `SM2258XT_<NAND>_PKGS<date>_FWS<version>`. A package for the right
  controller but the wrong NAND does not fit.

## Steps

1. Boot winpe-remote with the drive on the bridge; check with
   `winpe.sh ssh` and `wmic diskdrive get model,size` that it is there.
2. Read the flash ID. Write down the NAND part and its ID bytes.
3. In the package, `Config/Default.ini` (or the `.ini` the tool loads) has
   `FLASHNAME` and `FLASHDBINFO`. They must name the NAND exactly as the
   package's `FlashDB/<controller>/Flash.SET` does, for the ID read in step 2.
   A wrong entry fails with "Compare Flash Fail (17)".
4. Start MPTool with `winpe.sh run`, press **Scan** (`winpe.sh click`), then
   **Start**, and watch it with `winpe.sh shot`. A pass shows the port in
   green with "Pass".
5. Power the drive off and on (unplug the bridge) before using it.

## When the tool sees no drive

- **ROM mode.** Most boards have two pads or holes marked **ROM** near the
  SATA connector. Short them while plugging the drive in, then open the
  short after a few seconds. The controller then starts from its mask ROM and
  shows up with a nominal 1 GB and a model like `SM2258AB`; MPTool sees it
  even when the firmware on the flash is broken.
- **Newer MPTool executables find nothing under Windows PE**, whatever the
  port mapping settings say. An older executable with its own DLL, combined
  with the newer package's `Firmware/<controller>` and `FlashDB` directories
  and a config naming the new NAND entry, worked.

## Afterwards

- The package's default config sets the model and serial number. Two drives
  re-flashed with it get the same serial, so `/dev/disk/by-id` names collide.
  Set a distinct serial in the config before flashing, or refer to the drives
  by partition label or UUID.
- Check the result from Linux rather than trusting the green "Pass": TRIM
  (`blkdiscard`, then read the range back as zeros), a full write with verify
  (`fio --verify=crc32c`), and the same verify again after a power cycle.

## Windows PE pitfalls

- A drive with a broken FTL can make `wmic` or PowerShell disk queries hang
  for minutes; run them with a timeout from a second SSH session.
- Archives are easier to unpack on Linux and send as a directory
  (`winpe.sh push dir X:/`) than to unpack on the PE.
