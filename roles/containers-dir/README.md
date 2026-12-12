# containers-dir role — the services' state, inside the checkout

The services the playbook runs keep their state (a runner's registration,
models, keys) under `containers/` in the main checkout, one directory each.
This repository ignores the whole directory; it is a local-only git
repository of its own, so what the services change stays visible and
reversible without their data or secrets reaching the public repository. A
plain `git clean -fdx` in the checkout leaves a nested repository alone.

The service roles (`ci-runner`, `ai-stack`) import this role. It creates the directory
and the repository, commits what the services changed since the last run as
`service changes`, and after a role deployed, commits the result as
`deployed machine-setup@<revision>`.

The path is `containers_dir` (`group_vars/all.yml`): the main checkout's,
even when the playbook runs from a worktree, so the installed units never
point into a worktree. Large data a service keeps there goes into that
service's own `.gitignore` in `containers/`.

```sh
git -C containers log --stat     # what changed, and which run deployed it
```
