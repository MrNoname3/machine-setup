# appimages role — Gear Lever's AppImage set and their update sources

A handful of apps ship only as AppImages (no Flathub build, or the Flathub build
lags). [Gear Lever](https://github.com/mijorus/gearlever) (`it.mijorus.gearlever`,
installed by the **flatpaks** role) integrates them: it moves the binary into
`~/AppImages`, extracts the icon, writes a desktop entry — and, per app, knows
where to look for a new version.

That last part is what this role manages. The app *set* is recorded in
`host_vars/<host>/main.yml`; the binaries themselves are not in git (they are
hundreds of MB each) and are integrated once by hand — see below.

## Why the role writes the update sources

Gear Lever 4.x's one-shot migration from `apps.json` to `gearlever.conf` reads
the manager from the wrong key and drops every app's update source; the app
then shows `UpdatesNotAvailable`, indistinguishable from never having had one.
The role writes those sections from host_vars, so a lost source is one
`./scripts/apply.sh` away from restored.

## How the config is written

Gear Lever keys each app's update config by the **md5 of the AppImage's absolute
path**:

```ini
[app.<md5 of file_path>.update_manager]
manager = GithubUpdater
repo = R2NorthstarTools/FlightCore
repo_filename = FlightCore_*_amd64.AppImage
allow_prereleases = False
```

The role computes that hash (`hash('md5')` over `appimages_dir` + `file`) and
sets each key with `ini_file`. The equivalent supported command is:

```sh
flatpak run it.mijorus.gearlever --set-update-source ~/AppImages/flightcore.appimage \
  --manager GithubUpdater repo=R2NorthstarTools/FlightCore \
  repo_filename='FlightCore_*_amd64.AppImage' allow_prereleases=false
```

`ini_file` is used instead because the CLI rewrites the whole section on every
invocation (so it can never report `changed=0`), and because it needs no
`flatpak run` per app; both write the same keys.

Because the key is the *path*, `file:` in host_vars must match the filename Gear
Lever actually gave the AppImage (it derives it from the AppImage's own desktop
entry, lower-cased with `_`). A mismatch is silent: the config lands under a
hash nothing looks up.

## What silently drops the update source — re-run the role afterwards

**"Reload metadata" in the GUI wipes an app's update source.** That button
(`AppDetails.py` → `AppImageProvider.reload_metadata()`) copies the AppImage aside
and calls:

```python
self.uninstall(el, remove_configuration=False)
```

but `uninstall()` deletes the `.update_manager` section regardless, and the
re-install restores only `[app.<md5>]`. Ordinary updates, in the GUI or the
CLI, keep the config.

The repair is to re-run the role:

```sh
./scripts/apply.sh desktop-bazzite --tags appimages -e ansible_become=false
```

**The role checks its own work.** Writing the config is not proof that Gear Lever
accepts it, so the last step asks (`--list-installed --json`) which manager it
actually resolves for each declared app, and fails with an actionable message if
an integrated app resolves no manager, a different one, or a different path than
host_vars declares. That last check matters as much as the first: because the
config is keyed by md5 of the AppImage's path, a `file:` value that has drifted
from the name Gear Lever gave the file writes a perfectly valid section under a
hash nothing ever reads — silent, and otherwise indistinguishable from working.
Apps that are not integrated yet are skipped, and reported separately.

## Launch environment

An app that needs environment variables to start lists them under `env:` in
host_vars. The role writes them where Gear Lever keeps an app's own variables,
the `env K=V ...` prefix of the desktop entry's `Exec` line: they show up in the
app's page in the GUI, an update carries them over, and variables set there by
hand are left alone. Values must not contain whitespace, because Gear Lever
writes them unquoted.

A reinstall starts from a fresh entry without them; re-running the role puts
them back.

FlightCore uses it to preload the host's `libwayland-client`. The copy bundled in
the AppImage does not work with the host's Mesa EGL, so WebKit aborts with
`Could not create default EGL display: EGL_BAD_PARAMETER` and the window stays
white.

## USB hardware

An app that drives USB hardware lists the devices' `vendor:product` ids under
`usb_devices:` in host_vars, and the role writes them to
`/etc/udev/rules.d/70-appimages.rules` with the `uaccess` tag. That gives the
user logged in at the machine access to the device, and no one else; the rule
files the vendors ship use `MODE="0666"` instead, which opens the device to every
local account. Taking the ids from the vendor's file keeps the two lists in step.

## The update managers, and why each app uses the one it does

| App | Manager | Source |
|-----|---------|--------|
| FlightCore | `GithubUpdater` | `R2NorthstarTools/FlightCore`, `FlightCore_*_amd64.AppImage` |
| MQTT Explorer | `GithubUpdater` | `thomasnordquist/MQTT-Explorer`, `MQTT-Explorer-*.AppImage`, **pre-releases on** |
| Logic (Saleae) | `StaticFileUpdater` | `https://logic2api.saleae.com/download?os=linux&arch=x64` |
| Radmin VPN | `GithubUpdater` | `baptisterajaut/radmin-vpn-linux`, `RadminVPN-Linux-x86_64.AppImage` |

**`StaticFileUpdater`** does a `HEAD` (following redirects) and compares
`content-length` against the local file's size. The vendor URL above is a
`302` to a versioned file and answers with a `content-length`, which is what
makes it usable — a redirect target without one would make the app look
permanently up to date.

**`GithubUpdater`** queries the releases API and glob-matches asset names:

- `allow_prereleases: false` uses `/releases/latest`, which also returns a
  `sha256` digest per asset — an exact comparison rather than a size heuristic.
  Right for FlightCore, which publishes only full releases.
- `allow_prereleases: true` lists *all* releases and takes the newest match.
  **Required** for MQTT Explorer: its entire 0.4.x line is tagged pre-release, so
  `/releases/latest` returns 0.3.5 and Gear Lever would offer a **downgrade**.
- When a glob matches several assets (MQTT Explorer publishes arm64 and armv7l
  AppImages under the same pattern), Gear Lever drops the ones whose names look
  like another architecture and keeps the plain x86_64 build.

Other managers Gear Lever supports, if an app ever needs one:
`GitlabUpdater`, `CodebergUpdater`, `ForgejoUpdater`, `FTPUpdater`.

## Manual steps (the GUI/app owns these)

**Integrating the declared AppImages.** A normal run never downloads anything —
it only reports which declared entries are missing. Bootstrapping a fresh machine
is opt-in, because the set runs to hundreds of MB:

```sh
./scripts/apply.sh desktop-bazzite --tags appimages \
  -e ansible_become=false -e appimages_install_missing=true
```

That resolves each app's download URL — the vendor URL for `StaticFileUpdater`
apps, the newest matching release asset from the API for `GithubUpdater` ones,
using the same glob and architecture filtering Gear Lever itself applies — stages
it in `~/.cache/appimages-bootstrap`, and hands it to
`--integrate … --replace -y`. The staging directory has to be on disk (`/tmp` is
a tmpfs) and outside `/var/tmp`, which Gear Lever's flatpak replaces with a
private directory of its own.

It decides what is missing from the **app name** Gear Lever reports
(`--list-installed --json`), never from the file name: Gear Lever derives the file
name from the AppImage's own desktop entry, so a filename check would re-download
on every run after an upstream rename.

That is why `--replace` matters. The CLI's default conflict mode, *keep both*,
appends the version to the app's name, or the first six hex digits of the file's
md5 when the AppImage declares no version (`Radmin VPN (909f22)`). Such a name
matches no `name:` in host_vars, so the role's verification silently skips the
app and the next bootstrap downloads it again. `--replace` writes the name the
AppImage itself declares, which is also what every later update writes.

Note that this installs whatever is *current* upstream, not the version recorded
here — the role reproduces a working machine, not an exact set of versions.

Adding a new app by hand instead:

```sh
flatpak run it.mijorus.gearlever --integrate ~/Downloads/Whatever.AppImage --replace -y
flatpak run it.mijorus.gearlever --list-installed     # confirm the name and file name
```

Then add it to `appimages:` in host_vars with that exact `name:` and `file:`.

**Background update checks** (`gearlever_fetch_updates_in_background`) are off,
Gear Lever's own default. The role only mirrors the value into the config file;
the effective switch is a GSettings key that the GUI sets *together with* a
background-portal autostart permission, which Ansible cannot grant. To turn it
on: Gear Lever → Preferences → Updates management → *Check updates on system
startup*. Everything else in Gear Lever's GSettings is at its schema default on
this host (including `appimages-default-folder = ~/AppImages`), so there is
nothing else to record.

Note that the check only *notifies*; it never installs. Also worth knowing before
enabling it: the notification carries an "Open Gear Lever" action and Gear Lever
waits on it, so the fetch process lingers for up to its 10-minute expiry on every
session start.

Bazzite's `uupd` updates the system, Flatpaks, brew and distroboxes only, and
takes no hooks, so AppImages get their own timer:

## Checking and applying updates

A user timer (`appimage-update.timer`, on while `appimages_auto_update` is true)
runs `~/.local/bin/appimage-update` half an hour after login, then about once a
day, at a random point within an hour. It skips the run while Gear Lever's window
is open, since the GUI and the CLI write the same config file, and updates each
app with its own `--update <file>`, so a failed download does not stop the
others. An app that is running is left for the next run. It prints one line per
app it touched:

```sh
journalctl --user -t appimage-update
# Logic: 2.4.44 -> 2.4.50
# FlightCore: 2026-10-02 -> 2026-11-14     (no version in the AppImage: file date)
```

Gear Lever deletes the replaced AppImage, so there is no rollback: going back
means downloading the older release by hand. Its own log does not help here
either — it names no versions and is emptied once it passes 5000 lines.

By hand:

```sh
systemctl --user start appimage-update.service          # one run now
flatpak run it.mijorus.gearlever --list-updates          # what is out of date
```

**Radmin VPN** updates in two layers. The AppImage carries Wine and the launcher,
and pins the Radmin build it was validated with; the Radmin installed in its Wine
prefix (`~/.local/share/radmin-vpn-linux/`) only moves to that build when the
AppImage is run once with `--update`, which keeps the Radmin ID. Radmin's own
"Automatic updates" stays off in its settings: it installs into the live prefix
and takes the running service down with it.

## Troubleshooting

- **App shows `UpdatesNotAvailable`** — its `[app.<md5>.update_manager]` section
  has no `manager` key. Re-run the role; if it comes back, the AppImage's path
  changed and `file:` in host_vars no longer matches (`--list-installed` prints
  the real path).
- **A pre-release-only project offers a downgrade** — it needs
  `allow_prereleases: true`.
- **`Invalid URL 'None'` in the log** — a `manager` key with no accompanying
  `url`, i.e. a half-written section. Re-running the role restores every key.
- **Log** — `~/.var/app/it.mijorus.gearlever/.local/state/gearlever/gearlever.log`
  (older entries under `cache/logs/`). Verbose logging: Preferences → debug logs.
