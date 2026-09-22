# Security

## No secrets in this repo

Unlike some of the other container repos here, `ollama.env` holds only
per-machine performance tuning (max loaded models, parallelism, load timeout)
— no tokens or credentials. It's gitignored because it's machine-specific
(VRAM/RAM-dependent), not because it's sensitive.

## The real risk: the Ollama API has no authentication

Anyone who can reach `127.0.0.1:11434` can pull, run, and delete models, and
submit arbitrary prompts — there is no login, no API key, no request signing.
`ollama.container` binds the port to `127.0.0.1` only, so by default this is
contained to processes already running on this machine. If you ever widen
`PublishPort` beyond loopback, put something in front of it first — a reverse
proxy with auth, a VPN/tailnet, or at minimum firewall rules.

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

## Reporting a vulnerability

Please report security issues **privately** — do not open a public issue.
On GitHub use *Security → Report a vulnerability* (private advisory), or
contact the maintainer directly. You will get an acknowledgement as soon as
possible.
