# containers role — rootless Podman that behaves like Docker

The variables are in [defaults/main.yml](defaults/main.yml).

## What the role does

On **Mint and Debian** it sets up what Bazzite's image ships:

- asserts unprivileged user namespaces (`unshare --user`), so a regression
  fails clearly;
- installs Podman with the rootless stack (`uidmap`, `netavark`,
  `aardvark-dns`, `passt`, `fuse-overlayfs`), Distrobox and Docker Compose v2,
  and the user's `subuid`/`subgid` ranges;
- searches **docker.io** for unqualified names
  (`/etc/containers/registries.conf.d/99-docker-like.conf`), so `podman run
  nginx` works as with Docker; Ubuntu's Podman ships an empty search list;
- optionally the `docker` command (`container_docker_cli`, the `podman-docker`
  shim) and a `DOCKER_HOST` pointing at the rootless socket
  (`container_docker_host_export`), for Docker-API clients.

**Everywhere** it enables lingering, the rootless `podman.socket` and
`podman-restart.service` (restart-policy containers at boot), and the image
tidy below.

## Image tidy

A user timer (`podman-image-tidy.timer`) removes the images that a newer one
of the same repository replaces and no container uses, and the dangling ones,
since each pull of a new tag leaves the old one behind. Per repository the
highest tag stays, or with no tag left the newest copy; `localhost/` builds
are never touched. Where podman has `system check`, a quick one follows, so
storage damage shows as a failed unit. `container_image_tidy: false` turns it
off.

```sh
podman-image-tidy --dry-run                      # what the next run removes
journalctl --user -u podman-image-tidy.service   # what the last runs removed
```

## Worth knowing

- Containers resolve each other by name only on a **user-defined network**,
  not on the default `podman` one.
- Rootless containers cannot bind ports below 1024; the role keeps that.
- Bazzite has SELinux, where a bind mount needs `:Z` (private) or `:z`
  (shared); on Mint (AppArmor, which does not confine rootless containers)
  the flag is a no-op, so keep it in commands and compose files meant for
  both.
- A long-running Quadlet service here has `Restart=always`, not `on-failure`:
  `on-failure` ignores a clean (status-0) exit, so a stop from outside the
  service (host maintenance, a network reset) would leave it dead. An explicit
  `systemctl --user stop` still wins over `Restart=`.

## Troubleshooting

- **`short-name "nginx" did not resolve`** → the docker.io search drop-in is
  missing; apply the role.
- **`docker compose` or an API client cannot connect** → `DOCKER_HOST` is set
  only in a new login shell, and only with `container_docker_host_export`.
