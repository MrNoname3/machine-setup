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

nginx listens in two places. `127.0.0.1:4000` is plain HTTP and needs only the
key, since nothing leaves the machine. `:8443` faces the LAN and speaks TLS
only, and on top of the key it demands a client certificate issued by the
stack's own CA and still listed as accepted — so a key that leaks is useless
from a machine without a certificate, and a certificate that leaks is useless
without a key.

The CA's private key stays in `services/nginx/ca/`, outside the container: the
process facing the network can check certificates but never issue one. The
two services behind nginx must stay unpublished, or all of this is simply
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

- **opencode** — `permission.external_directory: "deny"`, which
  `scripts/install-opencode.sh` installs *and verifies*. It stops the `read`,
  `glob` **and** `bash` tools from touching anything outside the project, while
  still allowing the skill directories, so `gitea-api` and `host-exec` keep
  working. It costs some legitimate reads too — `/etc/os-release` and the like
  are refused — which is the price of the rule, not a bug.
- **Claude Code** — a `permissions.deny` entry of
  `Read(//<you>/.git-credentials)`, installed and verified by
  `scripts/install-credential-guard.sh`. It works out which file git's `store`
  helper actually uses, merges the rule into your existing settings rather than
  replacing them, and refuses to touch the file if it is not valid JSON.
  Verified to block the file tools (Read/Grep/Glob). It does **not** cover
  Bash: a `cat` of the same path still runs, so this is one layer, not a wall.
  Prefix rules against `cat` would be theatre — `sed`, `head` and `python` all
  walk around them — so none are shipped.

Keep the token's scopes as narrow as the work needs — this one is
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
