#!/bin/bash
# brave-web-app ID: bring a web app's window to the front, or open it full
# screen when it has none. ID is the 32-letter part of the launcher's name in
# ~/.local/share/applications.
set -euo pipefail

id=${1:?usage: brave-web-app ID}
[[ ${id} =~ ^[a-p]{32}$ ]] || { echo "brave-web-app: not a web app ID" >&2; exit 2; }

# Cinnamon answers "(true, 'true')" once it has raised the window. Its own
# interface is asked because wmctrl sees no native Wayland windows.
raise="(() => { const w = global.get_window_actors().map(a => a.meta_window)
  .find(w => w.get_wm_class() === 'brave-${id}-Default');
  if (w) imports.ui.main.activateWindow(w); return !!w; })()"
if [[ $(gdbus call --session --dest org.Cinnamon --object-path /org/Cinnamon \
  --method org.Cinnamon.Eval "${raise}" 2>/dev/null) == "(true, 'true')" ]]; then
  exit 0
fi

# A web player hides the pointer only once it has moved, so it goes from the
# middle of the screen, where a session starts it, to the top left corner: the
# panel at the bottom would show a tooltip.
corner="(() => { const C = imports.gi.Clutter;
  C.get_default_backend().get_default_seat().create_virtual_device(C.InputDeviceType.POINTER_DEVICE)
    .notify_absolute_motion(imports.gi.GLib.get_monotonic_time(), 0, 0);
  return true; })()"
gdbus call --session --dest org.Cinnamon --object-path /org/Cinnamon \
  --method org.Cinnamon.Eval "${corner}" >/dev/null 2>&1 || true

# Brave installs the app at its first ordinary start and quits at once when
# asked for one it does not have, so without the launcher it starts plainly.
if [[ -e ~/.local/share/applications/brave-${id}-Default.desktop ]]; then
  exec brave-browser-stable --profile-directory=Default "--app-id=${id}" --start-fullscreen
fi
exec brave-browser-stable
