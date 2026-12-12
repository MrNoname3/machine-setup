# ci-runner role — a Gitea Actions runner

Runs a **Gitea Actions runner** as a rootless **Podman** container of the
primary user, managed by a **systemd** user *quadlet* so it survives reboots
and starts on its own. A host runs one when `ci-runner` is in its
`roles_enabled`; its limits are in its `host_vars`.

The runner uses a **pull model**: it long-polls the server over gRPC (outbound
only), so it works behind NAT/firewall with no inbound port. If the machine is
off when a job is pushed, the job simply queues on the server and runs once the
machine is back and the runner reconnects. Several runners serve the same
label, and the server hands each job to whichever is free.

---

## How it works

| Piece | Where | Role |
|-------|-------|------|
| `gitea/runner` container | `templates/gitea-runner.container.j2` → `~/.config/containers/systemd/` | Registers with the server, polls for jobs, launches a job container per job. |
| Its image | `files/gitea-runner.image` | Pins the runner's version; Renovate proposes a new one as a pull request. |
| Its network | `files/gitea-runner.network` | The `gitea-runner` network, which the runner and its jobs share. |
| `config.yaml` | `templates/config.yaml.j2` → `containers/gitea-runner/` | Runner config: the label→image mapping and the **per-machine resource limits**. |
| `runner.env` | `templates/runner.env.j2` → `containers/gitea-runner/` | The forge's URL and the runner's name; the registration token only until it has registered. |
| `data/.runner` | `containers/gitea-runner/data/` | Registration state written at the first start. **Secret.** |
| `gitea-runner-cache` volume | Podman | The actions cache (`actions/cache`), kept across restarts. |
| `gitea-runner-cleanup`, `gitea-runner-wait` | `files/` → `~/.local/bin/` | Run by the service before every start (see [Reboot](#reboot--machine-off-behavior)). |

`containers/` is the checkout's untracked state directory
([containers-dir](../containers-dir/README.md)). Lingering and the user's
Podman socket are switched on by the role, so the runner starts at boot
without a login.

Jobs labelled `ubuntu-latest` run in the image `ci_runner_job_image` names: the
small Ubuntu 26.04 image [tools/ci-job-image](../../tools/ci-job-image/Containerfile)
describes (see [The job image](#the-job-image)). It brings node, which the
runner needs inside the job container to run JavaScript actions, so a plain
`ubuntu` or a slim `node:*` image is **not** enough.

---

## Setting it up

```bash
./scripts/apply.sh <host> --tags ci-runner --check --diff   # preview
./scripts/apply.sh <host> --tags ci-runner                   # install or update, restart on change
```

It needs no root, so on `desktop-bazzite` add `-e ansible_become=false`. The
forge's URL comes from `git_forge_url` or the git origin in `local.yml`
(`ci_runner_gitea_url` overrides it). On a host that is not registered yet the
run asks for a registration token: Gitea → Site Administration → Actions →
Runners → **Create new Runner**. It is used once and then dropped from
`runner.env`. The runner then shows in that list, online (green), with the
`ubuntu-latest` label.

A changed configuration restarts the runner, which cancels the jobs running on
it, so the restart first waits until no job container runs.

---

## Settings

| Variable | Default | Meaning |
|---|---|---|
| `ci_runner_state` | `present` | `absent` stops it and removes its units; `purged` also deletes the registration and the cache (then delete the runner in Gitea's list too) |
| `ci_runner_capacity` | `1` | `runner.capacity`: how many jobs run **at once** |
| `ci_runner_job_memory` | `2g` | `--memory` on each job container: max RAM per job; `""` = no cap |
| `ci_runner_job_cpus` | `1.5` | `--cpus` on each job container: max CPUs per job (`1.5` = 150 %); `""` = no cap |
| `ci_runner_job_image` | the CI job image | what `ubuntu-latest` runs |
| `ci_runner_name` | the inventory host | the name it registers with |
| `ci_runner_gitea_url` | `git_forge_url`, else from `git_origin_url` | the forge's `https://host` |

### Per-machine resource limits

Suggested profiles:

```yaml
# small / old laptop
ci_runner_job_memory: 2g   ci_runner_job_cpus: "1.5"   ci_runner_capacity: 1
# desktop (8+ cores, 16GB+ RAM)
ci_runner_job_memory: 2g   ci_runner_job_cpus: "2"     ci_runner_capacity: 2-4
```

The desktop profile was recalibrated from a live measurement (`podman stats`
during real CI runs, not a guess): a native-firmware build job (PlatformIO,
the heaviest workload measured) peaked around 1.3GB RAM and under 2 CPUs, so
`2g`/`2` leaves comfortable headroom without reserving 4g/4 CPUs a job never
actually uses. Since the cap is a ceiling (see below), it's cheap to start
generous and size the capacity to the host's core count once you've watched a
real run or two.

**Measure before changing them.** Start a representative heavy workflow with
`workflow_dispatch`, sample `podman stats --no-stream` for the
`GITEA-ACTIONS-TASK-*` containers every ten seconds or so until it finishes,
and watch the host's load average alongside. Compare each job's peak with the
caps, and the run's duration with the jobs' `timeout-minutes`. To measure one
machine while other runners share its label, stop the others for the
duration, or the jobs may land on them instead.

> **Ceilings, not reservations — and they stack with capacity.** Each cap applies
> **per job container**: a job may use *up to* that much, nothing is pre-allocated
> (unlike a VM), and an idle job leaves the RAM/CPU free for the host. The real peak
> the host must absorb is therefore capacity × per-job cap when every slot
> is busy — e.g. capacity `2` × `--memory=4g` = an **8g** ceiling. Keep that product
> comfortably under the machine's RAM/cores. Note the asymmetry: exceeding `--memory`
> **OOM-kills** the job (hard limit), while "exceeding" `--cpus` just **throttles** it
> (soft limit) — so a too-low CPU cap slows builds, a too-low memory cap fails them.

> **Why not limit the runner container instead?** Job containers are started via
> the host Podman socket, so they are **siblings** of the runner container,
> not children. A `MemoryMax=`/`CPUQuota=` on the quadlet would only throttle the
> lightweight orchestrator, not the jobs. The per-job `--memory`/`--cpus` above is
> what actually caps a build.

> **Rootless caveat (cgroup v2 delegation).** For `--cpus`/`--memory` to take
> effect rootless, the controllers must be delegated to your user slice. Memory is
> usually delegated by default; the **CPU** controller often is not. Check with
> `cat /sys/fs/cgroup/user.slice/user-$(id -u).slice/cgroup.controllers` — if
> `cpu` is missing, add a drop-in and reboot:
>
> ```ini
> # /etc/systemd/system/user@.service.d/delegate.conf   (needs root)
> [Service]
> Delegate=cpu cpuset io memory pids
> ```
>
> Without delegation the flags are silently ignored, so limits won't apply — but
> jobs still run. The role warns when `ci_runner_job_cpus` is set but the `cpu`
> controller isn't delegated, so this doesn't fail silently.

---

## `config.yaml` — the important bits

```yaml
runner:
  capacity: 1              # ci_runner_capacity
  labels:
    - "ubuntu-latest:docker://ghcr.io/owner/act-ubuntu:26.04"   # ci_runner_job_image
container:
  options: "--memory=2g --cpus=1.5 --oom-score-adj=200"   # ci_runner_job_memory / _cpus
  docker_host: "-"
```

- **`labels`** — the label left of the first colon (`ubuntu-latest`) **must match
  the workflow's `runs-on:`**. The image right of `docker://` must bring node.
- **`docker_host: "-"`** — auto-detect the container host but do **not** bind-mount
  the socket into job containers. Without it, rootless Podman tries to create the
  socket mountpoint on the host and every job fails with *permission denied*.

---

## The job image

`ci_runner_job_image` names the image `ubuntu-latest` runs: the one
[tools/ci-job-image](../../tools/ci-job-image/Containerfile) describes, Ubuntu
26.04, as GitHub's own `ubuntu-latest` is, with node, git, curl, jq,
`lsb_release`, Ubuntu's python3 (3.14) and `python3.15` from the
[deadsnakes PPA](https://launchpad.net/~deadsnakes/+archive/ubuntu/ppa),
both with `venv`, sudo, unzip, xz and zstd (about 0.4 GB). That covers
`actions/checkout`, `actions/cache` and a workflow that installs the rest itself
with `apt-get`; a native build that expects gcc preinstalled does not get it.
For Python, use the image's `python3` or `python3.15`, with pip inside a venv
(the system Python refuses `pip install`): `setup-python`'s builds for 26.04 need
a CPU with AVX2 (x86-64-v3), and on a runner without it they stop at their
first start (see [Troubleshooting](#troubleshooting)). A workflow that needs
much more can build its own image `FROM` this one, by digest: the runners then
hold the layers they share once.

`.github/workflows/ci-job-image.yml` builds it on the GitHub mirror, whose job
token can push to ghcr.io and whose runners do the work. A branch only builds
it; `main` also pushes it as `ghcr.io/<owner>/act-ubuntu:26.04`, and as
`:26.04-<date>-<run number>` for going back to (the older `:26.04-<n>` tags
come from the runner's former repository). It runs when the recipe changes, and
on the 2nd of every month for Ubuntu's package updates; Renovate updates the
recipe's base images on the 1st. Before it pushes, the build runs node, git,
`lsb_release`, zstd and a venv of each Python in the new image.

The runner pulls job images without logging in, so the package has to be
public, and the mirror's workflow needs write access to it (the package's
settings, *Manage Actions access*).

With `force_pull`, every job re-pulls `:26.04`, so a new push reaches the next
job by itself. To go back, point `ci_runner_job_image` at an older
`:26.04-<date>-<run number>`.

An image carrying the label `gitea-act-runner.job-image=true` is kept to its
newest copy: `gitea-runner-cleanup` removes the older untagged images of the
same repository. A tagged one stays, so an older `:26.04-<date>-<run number>` gone
back to is kept until the containers role's image tidy replaces it, or you
remove it with `podman rmi`. The job image carries the label, and an image a
workflow builds `FROM` it inherits it: such an image is pulled by digest, so a
run never leaves it tagged, and without the label its old copies would pile
up.

---

## Operating it

```bash
systemctl --user status gitea-runner.service     # service status
podman logs -f --tail 50 gitea-runner            # follow the log
systemctl --user restart gitea-runner.service    # cancels the running jobs
gitea-runner-cleanup --dry-run                   # what interrupted jobs left behind (runner stopped)
```

A runner-version bump (a Renovate pull request) is applied with
`--tags ci-runner`; the containers role's image tidy removes the replaced
image. Removing the runner: `ci_runner_state: absent` (keeps the registration)
or `purged`, then a run with `--tags ci-runner`.

---

## Reboot / machine-off behavior

Lingering and `WantedBy=default.target` start the runner at boot. Turning the
machine off is safe: pushed jobs queue on the server and run by themselves
once the machine is back and the runner reconnects. Nothing hangs server-side.
Before it starts, the service waits up to a minute for the forge's hostname to
resolve (`gitea-runner-wait`), since at boot a user service can start before
the network is up; the runner would retry by itself, but with a warning in the
log at every boot.

A job running when the machine shuts down can leave its container behind, and
with it the job's two volumes, often several GB. The runner never removes such
a container, and while one holds the volumes, its idle cleanup
(`runner.idle_cleanup_interval`) logs a warning on every pass instead of
removing them. `gitea-runner-cleanup` does, and the service runs it before
every start: it removes the `GITEA-ACTIONS-TASK-*` containers that are not
running, the job volumes no container holds, and the older untagged copies of
every image labelled `gitea-act-runner.job-image=true`, which `force_pull`
leaves after a tag moves. A suspend stops nothing: after resume the same
runner still holds the job and tears it down when it ends.

While less than `health_check.min_free_disk_space_mb` is free, the runner takes
no new jobs; they wait on the server or go to another runner.

---

## Workflow-side requirement (in your app repo)

The runner is useless unless the workflow can actually match it:

1. The job's `runs-on:` must equal the runner **label** (`ubuntu-latest`).
2. Any guard that restricts jobs to github.com (e.g.
   `if: ${{ github.server_url == 'https://github.com' }}`) must be removed or
   inverted, otherwise the jobs **skip** on Gitea.

Note that Gitea also scans `.github/workflows/`, so the same workflow file is
picked up on both platforms.

### `actions/cache` on a self-hosted runner

The runner's built-in cache server serves the **v2** cache API (`cache.v2`, on
by default) next to the legacy v1 one, so the stock `actions/cache@v4+` and
`actions/upload-artifact@v4` work as they do on github.com. Entries live on the
`gitea-runner-cache` volume; the runner drops those left unused and caps each
repository's share (`cache.retention`, `cache.repo_size_limit`) and the whole
cache (`cache.size_limit`), and it sheds entries to keep the free-space floor of
`health_check`. Each machine keeps its own cache, so a job only finds what an
earlier job on the same runner saved.

Jobs reach that server because they run on the runner's own network
(`container.network: gitea-runner`, created by `gitea-runner.network`). Jobs
running at the same time share it, so they can reach each other, and two of
them with a `services:` container of the same name both answer to that name.

The older `gitea/act_runner` (0.x) speaks **v1 only**: there the save step of
`actions/cache@v4.2+` 404s in the "cleanup" phase and fails the job. On such a
runner, gate the cache step to github.com
(`if: ${{ github.server_url == 'https://github.com' }}`) or pin
`actions/cache@v3`.

---

## Troubleshooting

A failed job is often the runner, not the workflow. Build results are in the
forge's Actions API (`gitea-api ci`, `gitea-api ci log`); a job's
`runner_name` there says which machine ran it. When a job fails at "Set up
job", or at its first `uses:` step before any of the workflow's own commands
ran, look at that host first: whether `gitea-runner.service` is active, which
Podman and Buildah versions are installed, what its log shows. Podman and
systemctl act on the host's user session; from a sandboxed shell (a Flatpak
editor's terminal, a toolbox) they can be missing or reach a different
instance, so get to the host (`flatpak-spawn --host`) before concluding the
runner is down.

- **Jobs fail instantly, log shows `mkdir /var/run/docker.sock: permission
  denied`** → `docker_host: "-"` is missing from `config.yaml`.
- **`instance address is empty` at registration** → the container entrypoint
  registers from env vars and ignores CLI `register` args; make sure
  `runner.env` has `GITEA_INSTANCE_URL` and, unregistered, the token.
- **Jobs `skipped`** → the workflow guard still restricts to github.com, or
  `runs-on:` does not match the runner label.
- **Job fails at "cleanup" after building fine** → a runner whose cache server
  speaks v1 only (the old `gitea/act_runner` 0.x); see the `actions/cache`
  section above.
- **Every job fails at the first `uses:` step, log shows `failed to copy
  content to container: ... path escapes from parent`** → a Podman/Buildah
  regression, not a config issue: recent Buildah versions refuse to copy an
  archive into a container path that crosses an absolute symlink, and the job
  image's `/var/run → /run` is exactly that. Affects every job on the runner,
  not just one repo. Check `podman -v` / `buildah -v` against the [upstream
  issue](https://github.com/podman-container-tools/podman/issues/29805) for
  the current fix status; the known-working combination is
  `podman 5.8.4` / `buildah 1.43.2`.
- **Every job fails at the first `uses:` step with exit code 126, log shows
  `crun: write to /proc/self/oom_score_adj: Permission denied`** → crun 1.31+
  with a `config.yaml` that lacks `--oom-score-adj`. crun now applies an
  exec's OOM score, and the 0 Podman gives containers made through the Docker
  API is below what the user manager's `podman.service` may set
  ([crun#2466](https://github.com/containers/crun/issues/2466)). Re-apply the
  role.
- **`actions/cache` never saves: "Unable to reserve cache … another job may be
  creating this cache", and every restore "Cache not found"** → the job cannot
  reach the runner's cache server. Check that `container.network` in
  `config.yaml` names the network the runner container is on
  (`podman inspect gitea-runner`).
- **Every job and the runner lose name resolution after a job whose name has a
  space or a comma (matrix jobs such as `test (3.8)`): "Could not resolve
  host", and the runner logs `lookup … on 10.89.0.1:53: … connection refused`
  and fetches no more jobs** → Netavark older than 1.15 (Podman 4.x distros;
  `netavark --version`, under `/usr/libexec/podman/` or `/usr/lib/podman/`).
  The runner gives each job container its job name as a network alias, Netavark
  writes it unchecked into aardvark-dns's space-separated config, and
  aardvark-dns exits on its next reload
  ([netavark#1019](https://github.com/containers/netavark/issues/1019)).
  Netavark 1.15+ skips such an alias. On an older one, give the job a name
  without spaces or commas; a name with an expression gets no matrix suffix,
  e.g. `name: test-${{ matrix.python-version }}`. Restart the runner to bring
  aardvark-dns back.
- **`setup-python` fails right after the download: `./python: CPU ISA level is
  lower than required`** → the runner's CPU has no AVX2. The Python builds
  `setup-python` downloads for Ubuntu 26.04 are compiled for x86-64-v3 (`readelf
  -n` shows `x86 ISA needed: … x86-64-v3`);
  `/lib64/ld-linux-x86-64.so.2 --help` lists the levels the CPU supports. Only
  jobs that land on such a runner fail, so the same workflow can pass on the
  next run. Drop `setup-python` and use the job image's `python3` with a venv
  (see [The job image](#the-job-image)).
- **Runner not online** → its log; check the URL is reachable
  (`curl -sf <forge>/api/v1/version`) and the token was valid.

---

## Security

Who can run code on a machine with a runner, what a job gets and what to do
when a secret leaks: [SECURITY.md](SECURITY.md).
