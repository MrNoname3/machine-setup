# Running the playbook

Always through `scripts/apply.sh <host> [ansible-playbook arguments]`, from
an up-to-date checkout (`git pull --ff-only`): it uses the toolchain the
checkout bootstraps for itself and runs the playbook locally for that host.

## Root, per OS

| Host | Day to day | When root is needed |
|---|---|---|
| Mint hosts | `apply.sh <host>` (the playbook sets up passwordless sudo) | first run: `-K` |
| `desktop-phenom-9850` | sudo asks for the password (`base_sudo_nopasswd: false`): every run takes it once | always |
| `tablet-lenovo-miix-2-8` | `apply.sh tablet-lenovo-miix-2-8` (the image gives passwordless sudo) | — |
| `desktop-ryzen-5950x` | `-e ansible_become=false` (no passwordless sudo) | `-K`; `graphics` and `storage` always need it, `storage` skips itself without root |

Without a terminal (an IDE, an agent) `--become-password-file
scripts/sudo-askpass.sh` asks the sudo password in a desktop dialog instead
of `-K`.

From another machine, the dialog opens where you sit and the password reaches
the host over SSH, on a file descriptor of its own, never in a file:

```sh
scripts/sudo-askpass.sh HOST | ssh HOST 'exec 3<&0 </dev/null; cd ~/Projects/machine-setup &&
  ./scripts/apply.sh HOST --become-password-file /dev/fd/3'
```

## Dry run and single roles

`--check --diff` shows what would change. Command and shell tasks are skipped
in check mode, so on a fresh machine the prediction is less complete. With
the bootstrap, pick `0) clone/update only`, then dry-run by hand.

`--tags <role>` runs one role; most roles are tagged in `site.yml`. A full run
(no `--tags`) ends by writing the applied branch and commit, and whether the
checkout had local changes, to `/etc/machine-setup-applied` (role `applied`),
which etckeeper commits.

## Machine-local values

Identifiers stay out of the public repository, in the untracked
`host_vars/<host>/local.yml` (mode 0600): the SSH port, the home gateway's
MACs, the forge URL of the git origin, optionally `primary_user`. When an
enabled role needs one that is missing, the pre_tasks in `site.yml` ask for it
once and save it; the gateway MAC and the git origin can be skipped, and
their tasks skip until they are set. The file can be written by hand too:

```yaml
ssh_port: 22
wg_home_gateway_macs:
  - "aa:bb:cc:dd:ee:ff"
git_origin_url: "https://gitea.example/you/machine-setup.git"   # or 'keep'
```

## Packages

Removing one: move it from `packages_present` to `packages_absent` and keep
it there, so a fresh install stays clean. Never list a package in both.

## Checks

`scripts/check.sh` is exactly what CI runs; its header lists the steps. The
secret scan's private patterns (own domains, real MACs) go in the untracked
`.secret-patterns.local`, values that only look like identifiers in
`.secret-allow`. The lint exception policy is in the header of
`.ansible-lint`.
