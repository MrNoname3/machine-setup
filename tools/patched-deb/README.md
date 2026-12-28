# patched-deb — Debian and Ubuntu packages with a fix of ours

[build-deb.sh](build-deb.sh) rebuilds a package from its distribution's source
with the [patches/](patches/) named after the source package, and puts the
binary packages it is asked for into an output directory:

```
build-deb.sh [--keep-version] <source-package> <binary-package>[,<binary-package>...] <out-dir>
```

The version gets `+patched.<hash>` appended, the hash covering the patches.
The same source version with the same patches therefore always builds the
same version, and a newer source version or a changed patch builds a newer
one; `build-deb.sh --suffix <source-package>` prints the suffix.

`--keep-version` builds with the archive's version instead, for a source whose
packages are also installed for another architecture, such as Mesa with
Steam's i386 libraries: only the native packages are rebuilt, and the others
keep matching their version.

A patch for one upstream version takes that version as a suffix,
`<source-package>-<name>.<version>.patch`, and replaces
`<source-package>-<name>.patch` for sources whose upstream version starts with
it; the longest matching suffix wins.

## The patches

| Source package | Patch | What it fixes |
|---|---|---|
| iwd | [iwd-psk-sha256-needs-mfp.patch](patches/iwd-psk-sha256-needs-mfp.patch) | iwd picks PSK-SHA256 on WPA2/WPA3 networks even when the Wi-Fi chip cannot do management frame protection, and the chip never associates |
| intel-vaapi-driver | [intel-vaapi-driver-export-unrendered-surface.patch](patches/intel-vaapi-driver-export-unrendered-surface.patch) | the i965 VA-API driver cannot export a surface before anything is decoded into it, so Chromium-based browsers decode video in software |
| xwayland | [xwayland-guess-compositor-gpu.patch](patches/xwayland-guess-compositor-gpu.patch), and [.23.2](patches/xwayland-guess-compositor-gpu.23.2.patch) for Ubuntu 24.04's own Xwayland | under a compositor that offers only linux-dmabuf v3 and no wl_drm, such as Muffin before 6.8 on a current Mesa, Xwayland finds no GPU and every X client renders in software; the patch takes the boot VGA device |
| muffin | [muffin-presentation-time.patch](patches/muffin-presentation-time.patch), from [linuxmint/muffin#843](https://github.com/linuxmint/muffin/pull/843) | Muffin before 6.8 has no presentation-time protocol, so Chromium paces its frames off a timer the frame callbacks keep re-phasing, and Brave drops about every eighth frame of a 30 fps video it decodes on the GPU; [muffin-modifier-key-events.patch](patches/muffin-modifier-key-events.patch), from Muffin 6.8, passes a lone Shift, Ctrl or Alt press on to clients, without which Wine under Xwayland types lower-case letters and reads Ctrl+V as V; [muffin-mint-cinnamon-desktop.patch](patches/muffin-mint-cinnamon-desktop.patch) makes a build in the PPA link against Linux Mint's cinnamon-desktop: it drops a build dependency of the tests, which do not exist and which on Ubuntu pull in Ubuntu's older library, and requires Mint's version |
| mesa | the `mesa-*` patches, for kisak's 26.3 ([below](#the-mesa-patches)) | video decoding and its display on nouveau cards from GeForce 8 on, and Wayland EGL without wl_drm |

### The mesa patches

| Patch | What it fixes |
|---|---|
| [mesa-nv84-ring-clear](patches/mesa-nv84-ring-clear.patch) | the VP2 decoder (GeForce 8 and 9) clears its rings through a surface with fields left unset |
| [mesa-vp3-destroy-wait](patches/mesa-vp3-destroy-wait.patch), [mesa-nv84-destroy-wait](patches/mesa-nv84-destroy-wait.patch) | a decoder torn down mid-stream hangs the video engine |
| [mesa-nv84-slots](patches/mesa-nv84-slots.patch) | VP2 runs its two engines one after the other, too slow for 1080p30 |
| [mesa-nv84-vpring-clear](patches/mesa-nv84-vpring-clear.patch) | VP2 starts a stream on a black picture when its ring reuses memory |
| [mesa-nv84-motion-vectors](patches/mesa-nv84-motion-vectors.patch) | VP2 decodes some B frames with another picture's motion vectors |
| [mesa-nv84-ref-places](patches/mesa-nv84-ref-places.patch) | VP2 gets B frames with temporal direct prediction wrong when the application reorders its reference list |
| [mesa-nv84-mbring-clear-height](patches/mesa-nv84-mbring-clear-height.patch) | VP2 clears more of its macroblock ring than it allocated, which writes past it or hangs the 3D engine |
| [mesa-vp2-mpeg2-1-dequant](patches/mesa-vp2-mpeg2-1-dequant.patch) … [-4-skipped](patches/mesa-vp2-mpeg2-4-skipped.patch) | VP2 decodes MPEG-2 wrong in P and B pictures, field pictures, dual prime prediction and skipped macroblocks |
| [mesa-vp2-slice-count](patches/mesa-vp2-slice-count.patch) | VP2 decodes only the first slice of an H.264 picture with several, as cloud gaming streams have, and leaves the rest green |
| [mesa-va-mpeg2-matrices](patches/mesa-va-mpeg2-matrices.patch) | VA-API hands MPEG-2 quantiser matrices to the driver transposed |
| [mesa-va-export-interlaced](patches/mesa-va-export-interlaced.patch) | VA-API refuses to export the field-split surfaces the engines decode into, so browsers decode in software |
| [mesa-nvc0-yuv-modifiers](patches/mesa-nvc0-yuv-modifiers.patch) | on Fermi and later, EGL refuses the block-linear NV12 surfaces VA-API exports, and a browser shows black |
| [mesa-egl-wayland-guess-gpu](patches/mesa-egl-wayland-guess-gpu.patch) | under a compositor without wl_drm, Wayland EGL finds no GPU and renders in software |

## Where it runs

- **In a throwaway container, as root**, for [tools/tablet-image](../tablet-image/):
  the script installs the build tools and build dependencies itself. The
  container's apt needs `deb-src` entries.
- **On the host itself, as a user**, from the
  [patched-debs](../../roles/patched-debs/) role: the role adds the `deb-src`
  entries and the build dependencies for the build, removes them again, and
  installs and holds every binary package of the source the host has, since
  they often require each other's exact version. It rebuilds once the archive
  carries a newer version, so the held packages keep getting the distribution's
  updates, and puts the archive's build back once the source is no longer
  listed for the host.

## The PPA

[ppa.sh](ppa.sh) builds the source packages of
[ppa:mrnoname3/machine-setup](https://launchpad.net/~mrnoname3/+archive/ubuntu/machine-setup)
on the desktop and uploads them, so that Launchpad builds the packages for
Ubuntu 24.04 and Linux Mint 22, amd64 and i386:

```
tools/patched-deb/ppa.sh source work/ppa/upload   # build the source packages
tools/patched-deb/ppa.sh upload work/ppa/upload   # sign and upload them
```

Both run in a throwaway Ubuntu 24.04 container (podman), and build the archive
versions [ppa-sources.yml](ppa-sources.yml) names. A package takes that
version with `+patched<n>` appended, `<n>` being the number of commits that
touched its patches, so a new archive version or a changed patch uploads a
newer one.

Renovate watches the archives behind ppa-sources.yml and opens a pull request,
never merged on its own, when one carries a newer version. The **PPA sources**
workflow builds the source packages for every change here, so the pull request
shows whether the patches still apply; once it is merged, `ppa.sh source` and
`upload` publish the rebuild. `ppa.sh check <out-dir>` is that build without a
container, as root on any Ubuntu release.

Mesa and Xwayland build against kisak's PPAs, which the PPA lists as
dependencies. Muffin builds against Linux Mint's cinnamon-desktop,
which [ppa:mrnoname3/machine-setup-build-deps](https://launchpad.net/~mrnoname3/+archive/ubuntu/machine-setup-build-deps)
carries for the build alone; no host adds that one.

The uploads are signed with the OpenPGP key
`EF66147B218C737F9D35DFC518E1A4A55AAF217D`, which lives in the desktop's
`~/.gnupg`, with its passphrase in KeePassXC; the container signs through the
host's gpg-agent. pinentry gives up after about a minute, so have the
passphrase at hand before `upload`.

Running it:

- **Keep the out-dir.** `upload` skips the source packages the out-dir records
  as uploaded (their `.ppa.upload` files); a fresh directory uploads the
  unchanged packages again, which Launchpad rejects by email. The out-dir must
  lie inside the checkout, which has to be on main.
- **Wait for the binaries.** Launchpad publishes a finished build up to about an
  hour later; switch a host only once the package is in the archive's index.
- **Pin build dependencies by version.** A build that starts before a
  build-deps package is published takes Ubuntu's older one instead.
- **Try a build without installing it:** fetch the `.deb` from the PPA's
  `pool/`, unpack it with `dpkg-deb -x`, and point `LD_LIBRARY_PATH` (and
  `LIBVA_DRIVERS_PATH` for a video driver) at it.
- The packages are native: the patches are applied in the source tree, with no
  `debian/patches`, so check an upload by comparing its files with the tested
  tree.
