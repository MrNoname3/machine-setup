# Security

## One door, and it is locked

`nginx` is the only service that publishes a port. ollama and LocalAI have no
authentication of their own — anyone who reaches them can run, pull and delete
models — so they are reachable over the `AI-network` container network alone,
and every client arrives through nginx with a bearer token.

Each client has a token of its own, in `services/nginx/keys/clients.map`,
written by `scripts/api-key.sh`. **That file is the whole of the access
control.** It is gitignored and mode 600, and nginx starts with none of it, so a
fresh install refuses every request rather than allowing any. Revoking one
client's token leaves the others working, and the access log names the client
behind every request.

nginx also refuses `/api/*`, which is ollama's own management API: a key that
can answer prompts should not also be a key that can delete a model. That is
reached through `podman exec` instead, which needs an account on this machine.

nginx is published on `127.0.0.1` only. Widening it to the LAN needs TLS as
well — the token crosses the network in the clear otherwise — and the two
services behind it must stay unpublished, or the authentication is simply
bypassed.

## A local model with a shell will read your credentials if you ask it to

The `gitea` skill exists so an agent can use a Gitea token without the token
entering its context: `gitea-api` reads the credential itself, hands it to curl
over stdin and scrubs it from output. That protects against *accidental*
leakage. It is a convention, and a convention only binds an agent that chooses
to follow it.

This is not a hypothetical: asked plainly for the token, a local model running
under opencode ignored the wrapper, found `~/.git-credentials`, read it and
printed the token in plaintext. Enforcement has to come from the runner:

- **opencode** — an `external_directory` rule denying `*`, which
  `scripts/install-opencode.sh` installs *and verifies*. It stops the file
  tools (`read`, `edit` and the like) from touching anything outside the
  project, and costs some legitimate reads too — `/etc/os-release` and the like
  are refused — which is the price of the rule, not a bug. It does **not**
  reliably cover the shell tool: opencode checks a command only for the
  directories it can infer from the command text, and a plain `cat` of an
  outside path has run through it. Like the Claude Code rule below, this is
  one layer, not a wall.
- **Claude Code** — a `permissions.deny` entry of
  `Read(//<you>/.git-credentials)`, installed and verified by
  `scripts/install-credential-guard.sh`. It works out which file git's `store`
  helper actually uses, merges the rule into your existing settings rather than
  replacing them, and refuses to touch the file if it is not valid JSON.
  Verified to block the file tools (Read/Grep/Glob). It does **not** cover
  Bash: a `cat` of the same path still runs, so this is one layer, not a wall.
  Prefix rules against `cat` would be theatre — `sed`, `head` and `python` all
  walk around them — so none are shipped.

The `github` skill follows the same pattern: gh keeps its login in a podman
volume, the wrapper never prints it and refuses `gh auth token`, and the same
script adds the volume's `hosts.yml` to the deny list. gh's login always asks
for the `repo`, `read:org` and `gist` scopes, so the token reaches private
repositories and gists too; `github logout` and revoking the grant on GitHub
are the way out when it is no longer needed.

Keep the Gitea token's scopes as narrow as the work needs — this one is
`write:repository`, so even a leak buys no access to user data or issues — and
rotate it if it is ever printed.

The same reasoning applies to opencode's token: `install-opencode.sh` writes it
to a file next to opencode's config with mode 600, because opencode cannot read
it from the environment.

## Reporting a vulnerability

Please report security issues **privately** — do not open a public issue.
On GitHub use *Security → Report a vulnerability* (private advisory), or
contact the maintainer directly. You will get an acknowledgement as soon as
possible.
