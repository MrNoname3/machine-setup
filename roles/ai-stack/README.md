# ai-stack

Self-hosted AI services, each a rootless **Podman** container managed by a
**systemd** user *quadlet* so it survives reboots and starts on its own.

| Service | Serves | Reachable at |
|---------|--------|--------------|
| **[nginx](https://nginx.org)** | The front door: authentication, later TLS | `127.0.0.1:4000` |
| **[LiteLLM](https://litellm.ai)** | Routing by model name, one catalogue | `litellm.local:4000` (AI-network) |
| **[ollama](https://ollama.com)** | Local LLM inference | `ollama.local:11434` (AI-network) |
| **[LocalAI](https://localai.io)** | Speech-to-text and text-to-speech | `localai.local:8080` (AI-network) |

**One port, one key.** Only nginx publishes anything; the three behind it
authenticate nobody and are reachable over the container network alone. nginx
checks the key, LiteLLM decides which upstream holds the model, so
`/v1/models` lists the language model and both speech models together.

Splitting those two jobs keeps the key out of the Python process — LiteLLM's
own authentication needs a Postgres this stack does not run — and puts TLS,
when the LAN gets an opening, in the program built for it.

The two inference services use the GPU through **Vulkan** rather than ROCm —
see [GPU backend](#gpu-backend-vulkan-not-rocm).

---

## Layout

```
services/<name>/<name>.container     quadlet template — this is what defines a service
services/<name>/<name>.env.example   per-machine tuning template
services/<name>/{data,models,…}/     state; created by setup.sh, gitignored

scripts/                             lifecycle + agent tooling, service-agnostic
skills/  rules/  opencode/           agent configuration, not tied to a service
work/                                working files; in the repo, out of git
```

Adding a service means adding `services/<name>/<name>.container`. The scripts
read the rest out of it — including which state directories to create, which
they take from its `Volume=` lines — so none of them needs an edit.

---

## Prerequisites

- Rootless **Podman ≥ 4.4** (developed on 5.8.7).
- A **systemd** user session (`systemctl --user` works).
- Permission to enable **lingering** (`loginctl enable-linger <user>`; may need sudo).
- A GPU with the right host driver and a `/dev/dri` render node for the
  Vulkan backend (AMD/Intel; NVIDIA works too via its own Vulkan ICD). No GPU?
  Drop the `AddDevice=`/`GroupAdd=` lines from the
  quadlet and it runs on CPU.
- An existing Podman network named `AI-network`
  (`podman network create AI-network`) that other containers on this host also
  join. The services find each other by alias on it — `ollama.local:11434`,
  `localai.local:8080`, `litellm.local:4000` — and it is the only way to reach
  the three that publish no port.

---

## Quick start

```bash
git clone <this-repo> ai-stack
cd ai-stack

# Install + start everything (idempotent — safe to re-run; --dry-run previews).
# Copies each <name>.env.example to <name>.env on first run; the defaults are
# fine to start with, and tuned per machine afterwards.
./scripts/setup.sh
```

`setup.sh` writes `services/nginx/nginx.env` from its example on the first run.
Put a key of your own in it before anything else — the file says how — and
re-run. Then:

```bash
KEY=$(sed -n 's/^AI_STACK_API_KEY=//p' services/nginx/nginx.env)
curl -s -H "Authorization: Bearer $KEY" http://127.0.0.1:4000/v1/models
```

`scripts/tts.sh` and `scripts/stt.sh` read that key themselves, so they need no
setting up.

One service at a time: `./scripts/setup.sh ollama`.

---

## GPU backend: Vulkan, not ROCm

Both quadlets pin a **Vulkan** image, not a `-rocm` one, on purpose.

On this host's AMD RDNA4 card (`gfx1201`, RX 9070 XT), serving `gpt-oss:20b`
at a 65536 context, Vulkan is the faster and lighter of the two:

| | Vulkan | ROCm |
|---|---|---|
| generation | **120 tok/s** | 103 tok/s |
| host RAM held | **1.6 GB** | 3.1 GB |
| VRAM | 14.8 GB | 15.0 GB |

Both columns were taken on the same day with the same settings, so they compare
like for like — but neither is this host's best: that came later, from flash
attention and a different packaging of the same weights (see below), and the
comparison was not re-run afterwards.

ROCm is not broken here — it loads the same model in seconds and answers
correctly. It is simply behind on both numbers that matter for a service that
stays resident.

It has not always worked. On this card the ROCm path once stalled past any
load timeout on models in the ~13-14GB class, with the GPU near-idle and the
OOM killer appearing in `dmesg` — which is why Vulkan was picked in the first
place. That was memory pressure on a machine with far less RAM than it has
now, not a property of the driver: with 31GB installed and a current ROCm, the
stall does not reproduce. Persisting `libamd_comgr`'s kernel cache makes no
difference either way — it is a few hundred kilobytes, and clearing it costs
about a second.

All of which is a measurement of one card on one day. On other hardware, or
after the stack moves, run it again rather than reading this.

For LocalAI the image variant decides more than speed. The image bakes its
acceleration into `/run/localai/capability`, and that string picks which
variant of each backend gets pulled: with `vulkan` the whisper backend arrives
as `gpu-vulkan-whisper` (488MB, runs on the GPU). The ROCm equivalent of a
speech backend is 20GB and, for an 82M-parameter TTS model, slower than the CPU
build — GPU dispatch overhead outweighs the work.

---

## nginx and LiteLLM — the front door

Every client talks to `127.0.0.1:4000` and sends the key as
`Authorization: Bearer <key>`. nginx checks it and passes the request to
LiteLLM, which routes by model name to whichever upstream holds it, so one
endpoint covers chat, speech-to-text and text-to-speech, and `/v1/models`
lists all three together.

`services/nginx/templates/default.conf.template` is the whole of the front
door. The image runs `envsubst` over it at startup, which is how the key
reaches the config without being written into it;
`NGINX_ENVSUBST_FILTER=AI_STACK_API_KEY` keeps that substitution away from
nginx's own `$host` and `$http_authorization`.

```bash
KEY=$(sed -n 's/^AI_STACK_API_KEY=//p' services/nginx/nginx.env)
curl -s -H "Authorization: Bearer $KEY" http://127.0.0.1:4000/v1/models
```

### Why the model names look like that

In `services/litellm/config/config.yaml` each upstream is written
`model: openai/<name>` with an `api_base`. The `openai/` prefix is what selects
the generic OpenAI-compatible path; a named provider would ignore `api_base`.
Writing the provider in a separate `custom_llm_provider` field instead is the
form that breaks the audio endpoints, so it is not used here.

The documentation's provider list for `/v1/audio/transcriptions` names cloud
services only. That list is about native integrations, not about what the
generic path accepts: a self-hosted whisper behind `api_base` transcribes
through it.

### No admin UI

LiteLLM's `/ui` cannot be logged into without a database: the login path writes
a user record, and with no Postgres it answers
`Authentication Error, Not connected to DB!`. `UI_USERNAME` and `UI_PASSWORD`
do not change that, and `DISABLE_ADMIN_UI` does not remove the pages either, so
nginx returns 404 for `/ui`, `/docs` and `/redoc`.

Running the UI means adding Postgres, which also brings per-client keys that
can be revoked one at a time. That is the trade to revisit when the LAN gets an
opening; until then one key and no database is the smaller thing to keep
working.

### What does not pass through

The gateway serves OpenAI-shaped routes. ollama's own `/api/*` — `pull`,
`tags`, `ps`, `delete` — has no equivalent and is not forwarded; those go
through `podman exec` (see "Managing models").

Adding a model to an upstream is therefore two steps: install it there, then
name it in `config.yaml` and restart the gateway.

### What streams and what does not

| | upstream streams | survives the gateway |
|---|---|---|
| chat completions | yes | **yes** — token by token |
| text-to-speech | no | — |
| speech-to-text | no, see below | no |

Two separate limits, and only the first one bites today.

**The speech server does not stream.** kokoros returns the whole file in one
piece: first byte and last arrive together. whisper accepts `stream=true` and
answers in server-sent events, but every delta arrives at the end, at the same
moment the non-streaming call would have returned — it has nothing to emit
until it has processed the file.

**The gateway buffers audio on its model-routed path** regardless of the
upstream, and turns an SSE transcript into a JSON string. This is known and
closed as not planned. `pass_through_endpoints` does forward a route
byte-for-byte, SSE intact — but such a route **is not covered by the master
key** and cannot take over `/v1/audio/*`, so it is not used here.

For a voice assistant this means the wait before audio starts playing is the
whole generation, and it grows with the length of the answer.

---

## ollama — local LLM server

### Per-machine tuning

The machine-specific knobs live in **`services/ollama/ollama.env`** (gitignored,
not secret), so the same repo can drive a laptop with a small GPU and a desktop
with a big one. Edit it, then `./scripts/setup.sh ollama` to restart with the
new values.

| Variable | Meaning | Too high costs you |
|---|---|---|
| `OLLAMA_MAX_LOADED_MODELS` | how many models stay resident at once | VRAM pressure, evictions |
| `OLLAMA_NUM_PARALLEL` | concurrent requests per loaded model | KV-cache memory at load time |
| `OLLAMA_LOAD_TIMEOUT` | how long ollama waits for a model to finish loading | just makes a genuinely stuck load take longer to fail |
| `OLLAMA_CONTEXT_LENGTH` | default context window for every model load | KV-cache memory at load time — but how much depends on the model's attention architecture, not its size (see below) |

### Context cost is architectural, not proportional to model size

Measured on this host's 16GB card at `OLLAMA_CONTEXT_LENGTH=65536`:

| Model | KV cache | Layers on GPU | Verdict |
|---|---|---|---|
| `gpt-oss:20b` — MoE, sliding-window attn, 12 KV layers | 1.5 GB | all | comfortable, fast |
| a dense ~24B, 40 KV layers | 10.2 GB | 23/41 (6 GB of weights spill to CPU) | loads, but slow |

Near-identical file sizes (~14 GB), a ~7× difference in context cost. So this
value is tuned per model family, not per model size: a small-KV MoE handles 64k
comfortably, while a dense model of the same footprint wants 32768 or less.
Check `./scripts/logs.sh ollama` for `offloaded N/M layers` and `kv_cache: size`
after a load rather than estimating — a partial offload is the signal that the
context is too big for that model on this card.

A model whose weights alone exceed your VRAM **and** system RAM combined won't
load in any reasonable time no matter how these are tuned.

### Where `gpt-oss:20b-ggml` comes from

The registry's own `gpt-oss:20b` and the upstream
[ggml-org GGUF](https://huggingface.co/ggml-org/gpt-oss-20b-GGUF) are the same
weights packaged differently, and on this card the difference is not small:
122 vs 158 tok/s, and 1.2GB of VRAM. The faster one is imported under its own
name rather than over `gpt-oss:20b`, so a later `ollama pull` cannot quietly
put the slower packaging back:

```bash
ollama create gpt-oss:20b-ggml -f -  <<'EOF'
FROM /path/to/gpt-oss-20b-MXFP4.gguf
EOF
```

`opencode/opencode.json` and `scripts/oc-run.sh` name this one. Its 65536-token
context is baked into the model rather than set server-wide, so anything else
loaded alongside it gets ollama's own default instead of a context it will
never use:

```bash
ollama create gpt-oss:20b-ggml -f -  <<'EOF'
FROM gpt-oss:20b-ggml
PARAMETER num_ctx 65536
EOF
```

`podman exec ollama ollama ps` reports the context each loaded model actually
got and how much of it sits on the GPU, which is the way to check this rather
than reading the config.

### Measuring a change

`scripts/bench.py` reports cold start, generation throughput, time to first
token, prompt intake and the largest prompt a server accepts. It speaks plain
`/v1/chat/completions`, so the same run works against the gateway or against a
container started by hand with different settings:

```bash
KEY=$(sed -n 's/^AI_STACK_API_KEY=//p' services/nginx/nginx.env)
./scripts/bench.py --key "$KEY" http://127.0.0.1:4000 gpt-oss
./scripts/bench.py -g -n 10 --key "$KEY" http://127.0.0.1:4000 gpt-oss
```

To measure an upstream without the gateway in the way, run it from a container
on the same network: `podman run --rm --network AI-network -v
"$PWD/scripts:/s:ro" --entrypoint python3 <any-python-image> /s/bench.py -g
http://ollama.local:11434 gpt-oss:20b-ggml`.

Generation figures move by 10-20% depending on what else holds the GPU at that
moment, and a model load landing inside a run skews it further, so compare
medians from runs taken back to back rather than numbers from different days.

### Managing models

ollama's own API is not published, and the gateway does not forward it — it
serves OpenAI-shaped routes only. Model management is an administrative job, so
it goes through the container:

```bash
podman exec -it ollama ollama <pull|list|ps|rm|run> ...
```

A model added here also needs an entry in `services/litellm/config/config.yaml`
before the gateway will serve it.

Or interactively: `podman exec -it ollama ollama <pull|list|run|rm> ...`.

---

## LocalAI — speech-to-text and text-to-speech

An OpenAI-compatible speech server: `POST /v1/audio/speech` turns text into a
WAV, `POST /v1/audio/transcriptions` turns audio into text. The same endpoints
serve ad-hoc use from a shell and a Home Assistant voice pipeline.

`scripts/tts.sh` wraps the speech side, taking its text from arguments or
stdin and picking the format from the output name:

```bash
./scripts/tts.sh -o welcome.mp3 "Dinner is ready."
./scripts/tts.sh -o article.mp3 < article.txt
./scripts/tts.sh -o line.flac -v af_bella "Anything you like."
./scripts/tts.sh -l                        # models this server has
```

mp3, opus, aac, flac, wav and pcm all come from the server itself, so nothing
has to be converted afterwards. `TTS_URL`, `TTS_MODEL` and `TTS_VOICE` change
the defaults; `LOCALAI_API_KEY` is sent as a bearer token when set. The same
text in the same voice gives the same bytes, so regenerating a set of files
only changes the ones whose text changed.

`/v1/audio/voices` answers empty — the kokoros backend does not announce its
voices — but the weights file is a zip, so the names are in it:

```bash
python3 -c 'import zipfile; print(*sorted(
  n.removesuffix(".npy") for n in zipfile.ZipFile(
  "services/localai/models/voices-v1.0.bin").namelist()))'
```

54 of them, prefixed by language: `a` American English, `b` British, then `e`,
`f`, `h`, `i`, `j`, `p`, `z` for the others; `f`/`m` after that is the gender.
The 28 English ones are the usable set for English text — the rest do speak it,
with their own accent.

`scripts/stt.sh` is the other direction. One file prints its transcript alone;
several print a name and a tab first, so the output stays greppable:

```bash
./scripts/stt.sh recording.mp3
./scripts/stt.sh -g en audio/*.mp3        # -g gives the model a language hint
./scripts/stt.sh -j clip.wav > clip.json  # full response: segments and timings
```

The endpoints underneath, for anything the wrappers do not cover:

```bash
curl http://127.0.0.1:4000/v1/audio/speech -H "Authorization: Bearer $KEY" \
  -H 'Content-Type: application/json' \
  -d '{"model":"kokoros","voice":"af_heart","input":"Anything here."}' -o out.wav

curl http://127.0.0.1:4000/v1/audio/transcriptions -H "Authorization: Bearer $KEY" \
  -F file=@out.wav -F model=whisper-large-q5_0
```

The `speed` parameter of the OpenAI speech API reaches the server but the
kokoros backend ignores it, so the wrapper has no flag for it.

### Why it is configured down to almost nothing

LocalAI ships a web UI, a ~1800-entry model store, an agent pool, an MCP server
and an assistants API. This host wants two endpoints, so
`services/localai/localai.env` switches the rest off. Inference is unaffected;
an idle server holds tens of megabytes of RAM and no VRAM.

It could serve LLMs too — the `llama-cpp` backend measured *faster* than ollama
on this card. It does not, for two reasons. Ollama's GGUF blobs are not
portable (ollama writes `general.architecture=gptoss`, upstream llama.cpp
expects `gpt-oss`, and refuses the file), so every model would need
re-downloading. And with an LLM resident, one server serving all three roles
needs every backend loaded at once — 15.5GB of this card's 16.3GB, leaving
nothing. Split across two services, speech only takes VRAM while it is working
and the watchdog releases it afterwards.

### Backends are separate images, pulled on demand

The core is a small Go router with no inference code; each engine is a separate
OCI image it downloads and extracts into `services/localai/backends/`, then runs
as a child process over gRPC. Only what you install is ever fetched.

| Installed here | Size | Runs on |
|---|---|---|
| `vulkan-whisper` | 488 MB | GPU |
| `cpu-kokoros` | 71 MB | CPU |

`kokoros` is the Rust/ONNX build of Kokoro. The PyTorch build of the same model
is 1.4GB and needs 1.1GB of RAM to hold its runtime, against 71MB and 493MB —
for output that is indistinguishable by ear, at the same pacing. It is about
twice as slow once warm and about twice as fast to start, which favours it here
because the watchdog unloads an idle backend anyway.

### Managing speech models

The CLI reaches the gallery even though the HTTP gallery endpoint is off:

```bash
podman exec localai /local-ai backends list
podman exec localai /local-ai backends install localai@<backend>
podman exec localai /local-ai models install localai@<model>
systemctl --user restart localai.service   # picks up models added while running
```

A model is a small YAML in `services/localai/models/` naming a backend and a
weights file, so one can also be written by hand.

Two things to expect from the gallery: it installs OCI backends **without
signature verification** and says so, and some entries carry stale download
URLs — a 404 during `models install` usually means the upstream file was
renamed, not that anything here is broken.

### Choosing a whisper size

`whisper-large-q5_0` costs ~1.6GB of VRAM while loaded and transcribes at
roughly 9× real time. On a 16GB card shared with a resident LLM, `medium` or
`small` is the better trade — accuracy per gigabyte matters more than the
headline model when something else wants the same memory.

### Binding and authentication

LocalAI refuses to start when it binds a wildcard address with no
authentication, which it does inside the container. `localai.env` sets
`LOCALAI_ALLOW_INSECURE_PUBLIC_BIND=true` because the quadlet publishes no port
at all: the address is wildcard only within AI-network, and the gateway is what
authenticates. See [SECURITY.md](SECURITY.md).

---

## Operating it

```bash
./scripts/status.sh              # every service: systemd state, container, ports
./scripts/logs.sh localai        # follow one service's logs (optional tail count)
systemctl --user restart ollama.service

git pull && ./scripts/setup.sh   # apply an image version bump (Renovate PR) + restart
./scripts/uninstall.sh           # stop + remove, keeping models and backends
./scripts/uninstall.sh --purge   # also empty each service's state directories
./scripts/uninstall.sh localai   # one service only
```

`setup.sh` enables user **lingering** and installs quadlets with
`WantedBy=default.target`, so services start automatically at boot — no login
needed.

---

## Agent skills

`skills/` holds skills for coding agents. Both Claude Code and opencode
discover skills in `~/.claude/skills/`, so one copy serves both:

```bash
./scripts/install-skills.sh      # symlinks skills/* there, helpers onto PATH
```

Symlinks, not copies — `git pull` is the whole update procedure.

| Skill | What it does |
|-------|--------------|
| `gitea` | Manage the Gitea instance (repos, descriptions, PRs, issues, CI runs and logs, raw API) through `gitea-api`, a wrapper that reads the token from git's credential helper, passes it to curl over stdin so it never appears in `ps`, and scrubs it from all output. The agent never sees the credential. |
| `host-exec` | Answer "am I in a sandbox?" and run commands on the real host when the answer is yes. A containerised shell makes an installed program look missing and a running service look stopped; `host-exec --check` settles it instead of letting an agent guess. Reports `native` plainly on a bare machine and passes commands straight through, so it never invents a sandbox that isn't there. |
| `scratch` | Keep installs off the host. `scratch install` / `scratch run` put packages and experiments in a throwaway podman box that mounts the current directory at `/work`; `scratch venv` covers Python-only needs; `scratch list` / `scratch rm` make cleanup possible. Deliberately not distrobox: that mounts the real `$HOME`, which is what we are protecting. |
| `commits-and-comments` | Where each kind of prose belongs in a change, and the pass to run before pushing — including the scan that keeps a private forge's hostname, a token or a home path out of what gets published. |
| `audit-findings` | How to work through a review or static-analyser list: confirm each finding against the code before fixing it, and prove a fix by making the test fail without it. |

Call skill helpers by their full path — `~/.claude/skills/<name>/<helper>`. The
bare name needs `~/.local/bin` on PATH, which several shells here do not have,
and opencode's sandboxing rule refuses a bare name outside this repository.

### Global rules

Some instructions are about the machine rather than any one repository — "don't
install things on the host" is as true in a scratch directory as in a checkout.
Those live in `rules/` and are installed as a marked block in the files both
tools read globally:

```bash
./scripts/install-agent-rules.sh     # --dry-run to preview, --remove to undo
```

It writes `~/.claude/CLAUDE.md` (Claude Code) and `~/.config/opencode/AGENTS.md`
(opencode), touching only the text between its own markers, and refuses to run
inside a flatpak sandbox where the second path is redirected.

A rule reaches the local model reliably; a skill's description alone does not.
It reached for `scratch` only once the rule was in place, and it still writes
commit messages without opening `commits-and-comments` unless the skill is
named in the prompt.

---

## Driving the local models: opencode

[opencode](https://opencode.ai) is the terminal client used to point an agent
at the models this stack serves.

```bash
./scripts/install-opencode.sh    # config + provider package + a safety check
```

Three things have to hold, and each failed quietly at least once here:

1. **The provider config** points at the gateway, `http://127.0.0.1:4000/v1`.
   Tracked as `opencode/opencode.json` and symlinked into your opencode config
   directory. Its `apiKey` is `{file:…}` rather than `{env:…}` because
   substitution from the environment does not reach a custom provider's
   `apiKey`; the installer writes that file next to the config.
2. **`@ai-sdk/openai-compatible` must be installed** in that same directory.
   If it isn't, opencode drops the provider without a word and reports
   `Model not found: ai-stack/… Did you mean: ollama-cloud?` — which reads like
   a broken provider and is actually a missing package.
3. **`permission.external_directory: "deny"`** must be set, or a local model
   can read `~/.git-credentials` and print your token — see
   [SECURITY.md](SECURITY.md). The installer verifies this rather than assuming
   it, and refuses to finish if it is missing.

Claude Code needs the same protection from its own side, which is a separate
settings file and so a separate step:

```bash
./scripts/install-credential-guard.sh    # add --dry-run to preview
```

Ollama's own docs require **64k+ context** for opencode, which is what
`OLLAMA_CONTEXT_LENGTH=65536` in `ollama.env.example` provides.

Run the installer **on the host**, not inside a flatpak sandbox: there
`$XDG_CONFIG_HOME` is redirected and the config would land where opencode never
looks. The script detects this and stops rather than installing into the void.

### Known upstream bug: opencode stalls at `> build · <model>`

opencode intermittently prints the model banner and then never sends the
request — no CPU, no tokens, nothing in the log after `message=init`. This is
not a fault in this stack: it is widely reported against opencode's
ollama-over-`@ai-sdk/openai-compatible` path
([#17619](https://github.com/anomalyco/opencode/issues/17619),
[#22132](https://github.com/anomalyco/opencode/issues/22132),
[#25352](https://github.com/anomalyco/opencode/issues/25352)), with no upstream
fix. The one concrete root cause anyone has published is
[#21903](https://github.com/anomalyco/opencode/issues/21903): opencode's schema
accepts only `reasoning_text` / `reasoning_opaque`, so the generic `reasoning`
field fails validation silently — which would explain why a reasoning model
like `gpt-oss` is affected. Both servers in this stack emit that same generic
field, so switching LLM server would not sidestep it.

There is no setting that fixes it. Retrying does, so `scripts/oc-run.sh` runs a
task and retries past the stall:

```bash
scripts/oc-run.sh "$PWD" /tmp/answer.txt 'Did the latest CI run pass?'
```

It also hops out to the host by itself when started from inside a sandbox, and
finds the opencode binary rather than trusting PATH — Homebrew installs it
where only an *interactive* profile looks, which a `flatpak-spawn` login shell
is not. `MODEL`, `OC_TRIES`, `OC_INIT_S` and `OPENCODE` override the defaults.

**This script is meant to be deleted.** It works around someone else's bug; if
upstream fixes it, drop the file and call `opencode run` directly.

---

## Files

| File | Committed? | Notes |
|------|-----------|-------|
| `services/*/*.container` | ✅ | Quadlet templates (paths are placeholders). Adding one adds a service. |
| `services/*/*.env.example` | ✅ | Templates for the per-machine `<name>.env`. |
| `services/litellm/config/config.yaml` | ✅ | What the gateway serves and where each model lives. Same on every machine. |
| `services/nginx/templates/*.template` | ✅ | The front door: the key check, the refused paths, and the proxy settings the audio and streaming endpoints need. |
| `scripts/*.sh`, `scripts/bench.py` | ✅ | setup / uninstall / status / logs / tts / stt / bench, plus install-skills / install-opencode / install-credential-guard / install-agent-rules / oc-run (`--help` or `-h` on most). `oc-run.sh` is a temporary workaround — see the opencode section. |
| `skills/*/` | ✅ | Agent skills, symlinked into `~/.claude/skills/` by `install-skills.sh`. |
| `rules/*.md` | ✅ | Machine-wide agent rules, installed globally by `install-agent-rules.sh`. |
| `opencode/opencode.json` | ✅ | opencode provider config + the sandboxing rule. Symlinked into place by `install-opencode.sh`. |
| `.github/workflows/lint.yml`, `.yamllint` | ✅ | Lint CI + its config. |
| `renovate.json` | ✅ | Renovate config. No custom manager needed: the built-in `quadlet` manager finds the pinned images in `services/*/*.container`. |
| `LICENSE`, `SECURITY.md` | ✅ | MIT license, security notes. |
| `ai-stack.code-workspace` | ✅ | Portable VS Code workspace — open it after cloning. |
| `services/*/*.env` | ❌ gitignored | Per-machine tuning. Not secret — except `nginx.env`, which holds the one key that guards the stack. |
| `services/*/{data,models,backends,configuration}/` | ❌ gitignored | Service state: models, backends, ollama's private key. Created by `setup.sh`. |
| `work/` | ⚠️ dir only | A drop for working files — generated audio, a one-off script, a captured log. The directory is committed, its contents are not. |

---

## Troubleshooting

- **A model never responds; `ollama ps` / `/api/ps` stays empty while you
  wait** → it's still loading, not "not working." Check
  `./scripts/logs.sh ollama` for `load_tensors: offloaded N/N layers to GPU`
  (weights are on the GPU) vs. nothing after it for a long time (stuck in the
  post-load init phase — see the GPU backend note above).
- **`dmesg` shows `Out of memory: Killed process ... (llama-server)`** → the
  model's memory footprint exceeded what the host had free at that moment.
  Free up RAM, lower `OLLAMA_MAX_LOADED_MODELS`/`OLLAMA_NUM_PARALLEL`, or
  accept that this model doesn't reliably fit this machine.
- **Load reliably times out around `OLLAMA_LOAD_TIMEOUT`, GPU sits near-idle
  the whole time (`gpu_busy_percent` in low single digits), `llama-server` in
  uninterruptible sleep (`D` state)** → the host is short of RAM for this
  model, not of VRAM. Free some, or move to the Vulkan image, which needs less
  of it; this is what a `-rocm` image did here when the machine was smaller.
- **`localai.service` exits immediately with `refusing to start: API bound to
  public address`** → `LOCALAI_ALLOW_INSECURE_PUBLIC_BIND` is missing from
  `services/localai/localai.env`. See the binding note above.
- **A stray file in `services/localai/models/` shows up in `/v1/models`** →
  LocalAI treats that directory as its model registry, so it has no placeholder
  file; `setup.sh` creates the directory instead.
- **`podman network exists AI-network` fails in `setup.sh`** → create it:
  `podman network create AI-network`.
- **Commands not found from inside a sandboxed shell** (e.g. a Flatpak'd
  editor terminal) → run `podman` / `systemctl` on the host, prefixing with
  the sandbox's host escape (e.g. `flatpak-spawn --host`).

---

## License

[MIT](LICENSE).
