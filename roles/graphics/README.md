# graphics — GPU fixes and tuning

Unrelated parts, split by host:

- **Mint laptop** — NVIDIA GT 520M + Intel HD 3000 Optimus: suppress a phantom
  VGA output. With `mesa_kisak_ppa` Mesa comes from the kisak-mesa "fresh"
  PPA (signing key in `files/kisak-mesa.asc`, fingerprint
  `EB8B81E14DA65431D7504EA8F63F0F2B90935439`).
- **Mint with an NVIDIA card on nouveau** — with `nouveau_patched`, nouveau
  rebuilt through DKMS with the patches in `files/nouveau-patched`; see
  [nouveau cards](#nouveau-cards).
- **Mint desktop with an NVIDIA card** — the proprietary driver
  (`graphics_nvidia_branch`) and, with `graphics_nvidia_vaapi`, hardware video
  decoding for Chromium browsers; see [VA-API on the proprietary
  driver](#va-api-on-the-proprietary-driver). The primary user's open-file
  limit is raised, because the driver leaks a descriptor in the compositor for
  every frame and Cinnamon on Wayland would otherwise crash within minutes; an
  hourly check (`compositor-fd-watch`) asks for a re-login before it runs out.
- **Bazzite desktop** — Radeon RX 9070 XT (Navi 48, RDNA4): undervolt and power
  profiles. Everything after that section is about that part.

## nouveau cards

The patches in `files/nouveau-patched` each change only the GPUs they name, so
a card can move to any host with `nouveau_patched: true` and get what it needs
there. `nouveau_pstate` picks the level nouveau sets at load and after each
runtime resume, by the card's own pstate ids below; a card without that pstate
stays at its boot clocks. `nouveau_copy_engines: false` leaves buffer moves to
the graphics engine's M2MF. `nouveau_fan_curve` runs the fan by a curve of the
host's own ([nouveau-fan.sh](files/nouveau-fan.sh)).

| Card | GPU (PCI id) | Patches | pstates, core/memory MHz | Notes |
|---|---|---|---|---|
| GeForce GT 520M | GF108 (`10de:0df7`) | 0001–0010: reclocking from the VBIOS | `03` 50/135, `07` 202/324, `0f` 672/800 | [tools/mmiotrace-live/gf108](../../tools/mmiotrace-live/gf108) |
| GeForce GT 210 | GT218 (`10de:0a65`) | 0011: push buffer reads, without which Mesa 22.3+ hangs the GPU; 0012: the copy engine's channel; 0013: moving a buffer in use | `03` 135/135, `07` 405/324, `0f` 589/500 | [tools/mmiotrace-live/tesla](../../tools/mmiotrace-live/tesla) |
| GeForce 9800 GT | G92 (`10de:0614`) | 0011–0013 as above; 0014: the video clock, without which H.264 decoding hangs; 0015: the H.264 engine enabled; 0016: the memory PLL bit without which VRAM loses its contents on reclock; 0017: reclocking allowed | `0f` 600/900 | [tools/mmiotrace-live/tesla](../../tools/mmiotrace-live/tesla#geforce-9800-gt) |

`0018` is for every card: a fence nouveau finds already signalled when someone
starts waiting on it kept a pointer to its channel, so a compositor still
showing a buffer from a client that has exited could crash in the kernel.

`nouveau_video_firmware` serves Fermi too: the GT 520M decodes H.264, MPEG-2
and VC-1 with it, and with `mesa-nvc0-yuv-modifiers.patch` of
[tools/patched-deb](../../tools/patched-deb/) a browser can show the frames.
On the laptop Brave still decodes on the Intel GPU, through the
`--render-node-override` in its `brave_flags`: the GT 520M's video engine
tops out near 50 frames a second at 1080p, short of 1080p at 60 or 1080p30
at twice the speed, which the Intel GPU plays.

A Tesla card (GeForce 8 to 300) needs more than the kernel module on Mint 22,
and a host gets all of it by joining the `nouveau_tesla` group in
`inventory.ini` ([group_vars/nouveau_tesla.yml](../../group_vars/nouveau_tesla.yml)):

- `nouveau_patched` at pstate `0f`;
- `nouveau_video_firmware`: the video engines' firmware, extracted on the host
  from NVIDIA's 340.108 driver, which may not be redistributed;
- kisak's Mesa rebuilt with the `mesa-*` patches of
  [tools/patched-deb](../../tools/patched-deb/) (VA-API surfaces a browser can
  take, decoders set up and torn down safely, nv50 clears of video surfaces,
  Wayland EGL that finds the GPU under a compositor without wl_drm), and
  Xwayland rebuilt to find the GPU as well; the Mesa build keeps the archive's
  version, so Steam's i386 Mesa stays installable;
- Brave's flags for VA-API on nouveau and the enhanced-h264ify extension, as the
  cards decode H.264 but not VP9 or AV1, and Celluloid's mpv options;
- the proprietary NVIDIA driver removed, as its packages blacklist nouveau.

A card on the proprietary driver has its group as well,
[group_vars/nvidia_580.yml](../../group_vars/nvidia_580.yml), so a card that
moves between hosts takes the host from one group to the other.

Brave then decodes H.264 in hardware, and Celluloid does through VA-API with
copy-back. The 9800 GT's decoder does not keep up with 1080p at 60 frames a
second ([tesla notes](../../tools/mmiotrace-live/tesla/README.md#video-decoding));
enhanced-h264ify's "Block 60fps" option, set by hand in each Brave profile as
the extension takes no policy, keeps YouTube at 30. VP9 and AV1 stay in
software, as the engines cannot decode them.

## VA-API on the proprietary driver

Chromium-based browsers decode video in hardware only through VA-API, which the
proprietary driver does not provide. `nvidia-vaapi-driver` implements it on top
of NVDEC; its direct backend works with Chromium from version
`graphics_nvidia_vaapi_version` on. Ubuntu 24.04 ships an older version, so
until the Ubuntu base's archive catches up the role installs it from an
unofficial PPA (`graphics_nvidia_vaapi_ppa`, Launchpad's `ubuntuhandbook1/nvidia-vaapi`),
whose later releases arrive with the system's regular updates.

- **When the archive catches up**, the role installs the archive's package,
  removes the PPA and reports a change on every run until the PPA's tasks are
  deleted from the role.
- **NVIDIA driver updates** can break the direct backend, which uses the kernel
  module's internal interface. The role checks with `vainfo` on every run and
  fails when VA-API no longer goes through `nvidia-vaapi-driver`.

The browser needs flags as well (`brave_flags_extra` in the card's group), and ANGLE
has to run on EGL (`--use-angle=gl-egl`): on GLX the decoded frames never reach
the page. The card cannot decode AV1, so YouTube is steered to H.264 with the
enhanced-h264ify extension.

---

## Radeon RX 9070 XT

The card is a factory-overclocked RX 9070 XT (ASUS, subsystem `1043:061a`,
16 GB Hynix, stock board power 317 W against a 304 W reference). At full load it
sits *exactly* on its power limit — 315.3 W measured against a 317 W cap — which
means it is power-bound, not voltage-bound. Lower the voltage and the firmware
spends the freed budget on clocks.

A `-100 mV` GFX voltage offset is worth **+9.5%** on this chip. That headroom can
be taken as speed, or traded back for less power and heat by lowering the cap.
The role ships the whole exchange rate as named profiles and applies one at boot.

## Enabling OverDrive

The voltage offset does not exist as a control until `PP_OVERDRIVE_MASK` is set
in amdgpu's feature mask, which needs a kernel argument and a reboot. Without it
`pp_od_clk_voltage` is absent and only the power cap works.

```
amdgpu.ppfeaturemask=0xfff7ffff
```

Nearly every guide says `0xffffffff`. **Do not use it.** The driver's stock value
here is `0xfff7bfff`, which is `0xffffffff` minus two bits: `PP_OVERDRIVE_MASK`
(`0x4000`) and `PP_GFX_DCS_MASK` (`0x80000`). Only the first is wanted;
`0xfff7ffff` adds exactly that one and leaves `GFX_DCS` disabled the way AMD
ships it. The role sets this with `rpm-ostree kargs --append-if-missing`.

## Choosing a profile

Seven profiles ship on this machine; what each one is worth is in
[The profiles](#the-profiles).

```
amdgpu-tune --list           # profiles and their settings
amdgpu-tune --status         # what the GPU is actually doing right now
sudo amdgpu-tune performance # switch immediately
```

`systemctl start amdgpu-tune@performance` does the same thing. Either way the
change lasts until reboot, when the profile Ansible enabled comes back. To move
the default permanently, change `amdgpu_active_profile` in host_vars and
[run the role](#running-the-role).

Profiles are data (`/etc/amdgpu-tune/profiles.conf`, generated from
`amdgpu_profiles`), so adding one is a host_vars edit, not a code change.

## The profiles

Each a −100 mV offset with a power cap, measured with FurMark 2 Vulkan at
1080p ([tools/gpu-tune/rx9070xt.md](../../tools/gpu-tune/rx9070xt.md) has the
measurements and why −100 mV):

| profile | cap | fps | vs stock | junction | VRAM | fan |
|---------|----:|----:|---------:|---------:|-----:|----:|
| `performance` | 317 W | 401.7 | +9.5% | 87 °C | 90 °C | 2530 rpm |
| `balanced` | 300 W | 390.0 | +6.3% | 84 °C | 90 °C | 2175 rpm |
| **`efficient`** | **280 W** | 371.0 | **+1.1%** | 82 °C | 88 °C | 1870 rpm |
| `quiet` | 260 W | 349.0 | −4.9% | 80 °C | 88 °C | 1590 rpm |
| `eco` | 240 W | 328.0 | −10.6% | 79 °C | 88 °C | 1358 rpm |
| `minimal` | 221 W | 313.0 | −14.7% | 78 °C | 86 °C | 1208 rpm |

`efficient` is the default. There is a seventh, `stock` (0 mV, 317 W), which is
not a tuning setting but an off switch — useful for ruling the GPU out when
diagnosing something unrelated.

280 W is the break-even point: stock performance for 37 W less, 5 °C cooler and
660 rpm quieter. Efficiency improves monotonically downwards (1.27 → 1.41 fps/W),
which is another way of saying the card ships tuned to the wasteful end of its
own curve.

## Reverting

Everything except the kernel argument is volatile — a reboot with the units
disabled returns the card to stock.

```
sudo amdgpu-tune stock                      # immediately, current session
sudo systemctl disable --now amdgpu-tune@efficient amdgpu-tune-resume
sudo rpm-ostree kargs --delete-if-present=amdgpu.ppfeaturemask=0xfff7ffff
```

Set `amdgpu_enable_overdrive: false` to keep the profiles on the machine without
the kernel argument, or drop `graphics` from `roles_enabled` to stop managing the
GPU entirely.

## Running the role

The Bazzite half writes `/usr/local/bin` and `/etc/systemd/system`, so it needs
root and cannot use the `-e ansible_become=false` invocation the other Bazzite
roles use:

```
./scripts/apply.sh desktop-ryzen-5950x --tags graphics -K
```
