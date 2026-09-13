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

## Reporting a vulnerability

Please report security issues **privately** — do not open a public issue.
On GitHub use *Security → Report a vulnerability* (private advisory), or
contact the maintainer directly. You will get an acknowledgement as soon as
possible.
