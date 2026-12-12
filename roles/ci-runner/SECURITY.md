# Security — the CI runner

## Who can run code on this machine

A registered runner executes whatever the workflows it serves tell it to.
Anyone who can make a workflow run on it, by pushing to a repository it serves
or by any other event that repository's workflows react to, runs code on this
machine, inside a job container.

**What a job container gets:** the runner's network, with outbound access, the
LAN included, shared with the runner and with every other job running at that
moment; the per-job `--memory`/`--cpus` caps (`ci_runner_job_*`); and the
secrets its repository is given. It does **not** get the Podman socket
(`docker_host: "-"`), any host path (`valid_volumes: []` forbids every mount),
or privileged mode (`privileged: false`). With privileged off, the runner also
drops the options from a workflow's own `container.options` that could escape
the container (`--pid`, `--cap-add`, `--security-opt`, `--device` and the
like). Loosening any of these three settings loosens them for every workflow
on every repository the runner serves.

**What the runner container holds:** the host's rootless Podman socket, which
it needs to start job containers. Whoever controls that socket controls every
container of the account running the runner, and through a bind mount that
account's files, so treat it as a login as that user. That is why the socket
stops at the runner and never reaches a job. Its cache server, which jobs do
reach, ties each entry to the repository of the job that saved it, so a job
cannot read or overwrite another repository's cache.

**Narrowing who that is:** the token from *Site Administration* registers an
instance-wide runner, which takes jobs from every repository on the instance.
On an instance with other users, register with a token scoped to an
organization, a user or a single repository instead, so that only that scope's
workflows run here.

## Its secrets

Both live in the checkout's untracked `containers/gitea-runner/`, never in this
repository:

- **The registration token** — instance-wide: whoever holds it can register
  runners against the forge. The run asks for it only while the runner is
  unregistered, and drops it from `runner.env` once the runner has registered.
- **`data/.runner`** — the runner's identity after registration (a secret UUID
  that authenticates *this* runner to Gitea).

## If a secret leaks

- **Registration token** — in Gitea, go to *Site Administration → Actions →
  Runners*, delete the runners registered with it, and create a new runner to
  rotate the token.
- **`data/.runner`** — delete the runner in the Gitea UI, then apply the role
  with `ci_runner_state: purged`, and once more with `present` to register
  again.
