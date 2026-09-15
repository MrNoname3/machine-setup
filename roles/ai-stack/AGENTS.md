# ai-stack — notes for coding agents

CI runs on a **self-hosted Gitea**, not GitHub. Nothing about a build is
visible in the working tree, so never try to answer "did CI pass" by reading
files — query the server with the `gitea` skill's `gitea-api` command, which
authenticates itself and needs no token:

```bash
gitea-api ci        # latest run: status and conclusion
gitea-api ci log    # the failing job's log
gitea-api ci rerun  # re-run failed jobs (only helps a transient failure)
```

The same command covers repositories, branches, issues and pull requests —
see the skill for the full list.
