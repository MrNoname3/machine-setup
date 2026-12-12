# Security

## One door, and it is locked

`nginx` is the only service that publishes a port. ollama and LocalAI have no
authentication of their own — anyone who reaches them can run, pull and delete
models — so they are reachable over the `AI-network` container network alone,
and every client arrives through nginx with a bearer token.

Each client has a token of its own in `containers/nginx/keys/clients.map`,
written by `ai-key`. **That file is the whole of the access control.** It is
outside this repository, with mode 600, and a fresh install has none, so nginx
refuses every request until a client is added. Revoking one client's token
leaves the others working, and the access log names the client behind every
request.

nginx also refuses `/api/*`, ollama's management API: a key that can answer
prompts cannot delete a model. Management goes through `podman exec`, which
needs an account on this machine.

nginx listens on `127.0.0.1` only. Opening it to the LAN needs TLS as well —
the token would otherwise cross the network in the clear — and the two
services behind it must stay unpublished, or the authentication is bypassed.

## A local model with a shell reads what it can reach

Asked plainly for a token, a local model under opencode ignored the `gitea`
skill's wrapper, read `~/.git-credentials` and printed the token. A wrapper
binds only an agent that chooses to use it; enforcement has to come from the
runner.

For opencode that is an `external_directory` rule denying `*`, which the role
checks before it installs opencode's config. It stops the file tools from
touching anything outside the project, at the price of some legitimate reads
(`/etc/os-release` is refused too). It does **not** reliably cover the shell
tool: opencode checks a command only for the directories it can infer from the
command text, and a plain `cat` of an outside path has run through it.

The role writes opencode's own API key to a file beside its config, mode 600,
since opencode cannot read it from the environment.

The same guard for Claude Code, and the tokens the skills hold, are the
[agents role](../agents/README.md#credential-guard)'s.
