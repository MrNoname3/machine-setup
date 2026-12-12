---
name: github
description: Work with GitHub through the `github` command — read pull requests, issues, CI runs and the API, fork a repository, push a branch to your fork, and prepare a pull request or issue for the user to submit. Authentication is automatic and the token never reaches you. Anything that would appear under the user's name (a PR, an issue, a comment, an edit) is never sent by you: `github draft` prints a GitHub page with the text filled in, and the user reviews and submits it. Use this for any GitHub task, including contributing a fix upstream.
---

# GitHub, with the user pressing submit

Call it by its full path, `~/.claude/skills/github/github`, which always works.
gh runs in a container with its login in a podman volume, so nothing is
installed on the host. Never look for the token and never try to print it.

Run it from a project directory: the container mounts the current directory at
`/work`, and refuses to mount your home directory.

```bash
github status                     # signed in? which scopes?
github whoami                     # login, and the noreply address to commit with
github pr view 123 -R owner/repo  # read-only gh passes through
github api repos/owner/repo       # GET only
github fork owner/repo
github push <remote> <branch> [--force-with-lease]
github draft pr <owner/repo> <branch> "<title>" <body-file> [--base <branch>]
github draft issue <owner/repo> "<title>" <body-file>
```

## Contributing upstream

1. `github fork owner/repo`, then a plain `git clone` of upstream and
   `git remote add fork https://github.com/<login>/<repo>.git`.
2. Read the project's CONTRIBUTING and AI policy; follow both (changelog
   fragments, disclosure trailers such as `Assisted-by:`).
3. Commit with the address `github whoami` prints:
   `git -c user.name=<login> -c user.email=<noreply> commit …`. `push` refuses
   any unpushed commit that carries another address, so the user's private
   email never reaches GitHub.
4. `github push fork <branch>`. It refuses a remote the user does not own, and
   it runs no git hooks, so run the project's own checks before pushing.
5. Write the description to a file, following the project's PR template, and
   run `github draft pr …`. Hand the user the link; they review the diff and
   text on that page and submit it themselves.

Once a PR is open, pushing to its branch changes it: show the user the change
and get their go-ahead before you push.

## What it will not do

Every gh command that publishes or changes something — create, comment,
review, edit, merge, close, release, a non-GET `api` call, `api graphql` — is
refused. Do not work around it: put the text in a `draft`, or give it to the
user to paste. Comments and edits on an existing PR have no prefilled page, so
write them in your reply for the user to post.

## Signing in

`github login` prints a one-time code and waits until the user enters it at
https://github.com/login/device. Run it in the background, read the code from
its output, and give the user the code and the link. `github logout` signs out
and deletes the stored login; the grant itself is revoked under
https://github.com/settings/applications.

The image is rebuilt on its own when its Containerfile changes, and the old
one removed. `github update` rebuilds it with current packages regardless.
