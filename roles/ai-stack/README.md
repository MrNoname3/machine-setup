# ai-stack

Self-hosted AI services, each a rootless **Podman** container managed by a
**systemd** user *quadlet* so it survives reboots and starts on its own. The
first service here is **[Ollama](https://ollama.com)** (local LLM server,
GPU-accelerated); each lives in its own directory under `services/`.

```
services/<name>/<name>.container     quadlet template — this is what defines a service
services/<name>/<name>.env.example   per-machine tuning template
services/<name>/{data,…}/            state; created by setup.sh, gitignored

scripts/                             lifecycle + agent tooling, service-agnostic
skills/  rules/  opencode/           agent configuration, not tied to a service
```

Adding a service means adding `services/<name>/<name>.container`. The scripts
read the rest out of it — including which state directories to create, which
they take from its `Volume=` lines — so none of them needs an edit.

---

## How it works

| Piece | Role |
|-------|------|
| `ollama/ollama` container | Serves the Ollama API on `127.0.0.1:11434`; pulls, loads, and unloads models on demand. |
| `services/ollama/ollama.env.example` → `ollama.env` | Per-machine tuning (max loaded models, parallelism, load timeout, context length). **Not secret** — gitignored because it's VRAM/RAM-dependent, not portable. |
| `services/ollama/data/` | Pulled models + ollama's runtime state, including a generated private key. Several GB per model, machine-specific — gitignored, created by `setup.sh`. |
| `services/ollama/ollama.container` | Quadlet unit template; `scripts/setup.sh` installs it. |
| systemd user service + lingering | Auto-start on boot, restart on failure, no login needed. |

---

## Prerequisites

- Rootless **Podman ≥ 4.4** (developed on 5.8.4).
- A **systemd** user session (`systemctl --user` works).
- Permission to enable **lingering** (`loginctl enable-linger <user>`; may need sudo).
- A GPU with the right host driver and a `/dev/dri` render node for the
  Vulkan backend (AMD/Intel; NVIDIA works too via its own Vulkan ICD). No GPU?
  Drop the `AddDevice=`/`GroupAdd=`/`SecurityLabelDisable=` lines from the
  quadlet and it runs on CPU.
- An existing Podman network named `AI-network`
  (`podman network create AI-network`) that other containers on this host also
  join, so they can reach Ollama at `ollama.local:11434`. Not using that
  setup? Replace `Network=`/`NetworkAlias=` in the quadlet with
  whatever fits (e.g. `Network=host`, or drop both for Podman's default
  network).

---

## Quick start

```bash
git clone <this-repo> ai-stack
cd ai-stack

# Install + start (idempotent — safe to re-run; add --dry-run to preview).
# Copies each <name>.env.example to <name>.env on first run; the defaults are
# fine to start with, and tuned per machine afterwards.
./scripts/setup.sh
```

```bash
curl -s http://127.0.0.1:11434/api/version
```

---

## GPU backend: Vulkan, not ROCm

The quadlet pins the **plain** image (`docker.io/ollama/ollama:X.Y.Z`),
not the `-rocm` variant — on purpose. The plain image ships a Vulkan backend
(Mesa RADV) alongside ROCm/CUDA and auto-detects whichever applies.

The hard-won reason: on this host's AMD RDNA4 card (`gfx1201`, RX 9070 XT),
the ROCm/HIP path reliably stalled loading larger models in the ~13-14GB
class (`gpt-oss:20b` among them) — tensors would finish offloading to the GPU, then it would
sit for 15+ minutes with the GPU basically idle (~5% busy) before ollama's own
load timeout gave up. `dmesg` showed the kernel OOM-killer stepping in on one
attempt; on others it just never finished. The suspected mechanism:
`libamd_comgr` JIT-compiling GPU kernels for this still-fairly-new
architecture, competing for RAM against everything else on a machine with
only ~15GB system RAM. Neither a fresh model re-download, the latest ollama
version, nor a smaller context/parallelism setting changed the outcome.
Switching the image to Vulkan fixed it outright — same models load in
20–35 seconds, at the same generation speed once loaded.

If you're on different/older GPU hardware where ROCm is known-good, the
`-rocm` tag may still be the better (or only) choice — test both and see
which one actually finishes loading your models.

---

## Per-machine tuning

The machine-specific knobs live in **`services/ollama/ollama.env`** (gitignored, not secret),
so the same repo can drive a laptop with a small GPU and a desktop with a big
one using different settings. Edit it, then `./scripts/setup.sh ollama` to restart
with the new values.

| `ollama.env` variable | Meaning | Too high costs you |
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

Suggested profiles (see `ollama.env.example` for the full comment):

```ini
# 8GB VRAM / tight RAM
OLLAMA_MAX_LOADED_MODELS=1   OLLAMA_NUM_PARALLEL=1
# 16GB VRAM (this host)
OLLAMA_MAX_LOADED_MODELS=2   OLLAMA_NUM_PARALLEL=1
# 24GB+ VRAM, ample RAM
OLLAMA_MAX_LOADED_MODELS=3   OLLAMA_NUM_PARALLEL=2
```

A model whose weights alone exceed your VRAM **and** system RAM combined
won't load in any reasonable time no matter how these are tuned — check
`ollama.env.example`'s comments and the model's file size (`ollama list` /
`/api/tags`) before assuming a stuck load is a config problem.

---

## Operating it

```bash
./scripts/status.sh          # every service: systemd state, container, ports
./scripts/logs.sh ollama     # follow one service's logs (optional tail count)
systemctl --user restart ollama.service
git pull && ./scripts/setup.sh   # apply an image version bump (Renovate PR) + restart
./scripts/uninstall.sh       # stop + remove, keeping models
./scripts/uninstall.sh --purge   # also empty each service's state directories
```

---

## Managing models

```bash
# Pull
curl -s http://127.0.0.1:11434/api/pull -d '{"model":"llama3.2:3b","stream":false}'

# List what's pulled
curl -s http://127.0.0.1:11434/api/tags

# Run a quick prompt
curl -s http://127.0.0.1:11434/api/generate \
  -d '{"model":"llama3.2:3b","prompt":"Say OK","stream":false}'

# Delete
curl -s -X DELETE http://127.0.0.1:11434/api/delete -d '{"model":"llama3.2:3b"}'
```

Or interactively: `podman exec -it ollama ollama <pull|list|run|rm> ...`.

---

## Reboot / machine-off behavior

`setup.sh` enables user **lingering** and installs the quadlet with
`WantedBy=default.target`, so Ollama starts automatically at boot — no login
needed. Turning the machine off is safe; it just comes back up with it.

---

## Agent skills

`skills/` holds skills for coding agents. Both Claude Code and opencode
discover skills in `~/.claude/skills/`, so one copy serves both:

```bash
./scripts/install-skills.sh      # symlinks skills/* there, helpers onto PATH
```

Symlinks, not copies — `git pull` is the whole update procedure.

| Skill | What it does |
|---|---|
| `gitea` | Manage the Gitea instance (repos, descriptions, PRs, issues, CI runs and logs, raw API) through `gitea-api`, a wrapper that reads the token from git's credential helper, passes it to curl over stdin so it never appears in `ps`, and scrubs it from all output. The agent never sees the credential. |
| `host-exec` | Answer "am I in a sandbox?" and run commands on the real host when the answer is yes. A containerised shell makes an installed program look missing and a running service look stopped; `host-exec --check` settles it instead of letting an agent guess. Reports `native` plainly on a bare machine and passes commands straight through, so it never invents a sandbox that isn't there. |
| `scratch` | Keep installs off the host. `scratch install` / `scratch run` put packages and experiments in a throwaway podman box that mounts the current directory at `/work`; `scratch venv` covers Python-only needs; `scratch list` / `scratch rm` make cleanup possible. Deliberately not distrobox: that mounts the real `$HOME`, which is what we are protecting. |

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
inside a flatpak sandbox where the second path is redirected. A skill's
description alone is not reliable enough for the local model — measured today:
it ignored the `scratch` skill until the rule was in place, then reached for it
first thing.

---

## Driving the local models: opencode

[opencode](https://opencode.ai) is the terminal client used to point an agent
at the models this stack serves.

```bash
./scripts/install-opencode.sh    # config + provider package + a safety check
```

Three things have to hold, and each failed quietly at least once here:

1. **The provider config** points at `http://localhost:11434/v1`. Tracked as
   `opencode/opencode.json` and symlinked into your opencode config directory.
2. **`@ai-sdk/openai-compatible` must be installed** in that same directory.
   If it isn't, opencode drops the provider without a word and reports
   `Model not found: ollama/… Did you mean: ollama-cloud?` — which reads like a
   broken provider and is actually a missing package.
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
accepts only `reasoning_text` / `reasoning_opaque`, so Ollama's generic
`reasoning` field fails validation silently — which would explain why a
reasoning model like `gpt-oss` is affected.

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
| `scripts/*.sh` | ✅ | setup / uninstall / status / logs / install-skills / install-opencode / install-credential-guard / install-agent-rules / oc-run (`--help` on most). `oc-run.sh` is a temporary workaround — see the opencode section. |
| `skills/*/` | ✅ | Agent skills, symlinked into `~/.claude/skills/` by `install-skills.sh`. |
| `rules/*.md` | ✅ | Machine-wide agent rules, installed globally by `install-agent-rules.sh`. |
| `opencode/opencode.json` | ✅ | opencode provider config + the sandboxing rule. Symlinked into place by `install-opencode.sh`. |
| `.github/workflows/lint.yml`, `.yamllint` | ✅ | Lint CI + its config. |
| `renovate.json` | ✅ | Renovate config. No custom manager needed: the built-in `quadlet` manager finds the pinned images in `services/*/*.container`. |
| `LICENSE`, `SECURITY.md` | ✅ | MIT license, security notes. |
| `ai-stack.code-workspace` | ✅ | Portable VS Code workspace — open it after cloning. |
| `services/*/*.env` | ❌ gitignored | Per-machine tuning. Not secret, just not portable. |
| `services/*/{data,…}/` | ❌ gitignored | Service state: models and ollama's private key. Created by `setup.sh`. |

---

## Troubleshooting

- **A model never responds; `ollama ps` / `/api/ps` stays empty while you
  wait** → it's still loading, not "not working." Check
  `./scripts/logs.sh ollama` for `load_tensors: offloaded N/N layers to GPU` (weights are on the GPU) vs.
  nothing after it for a long time (stuck in the post-load init phase — see
  the GPU backend note above).
- **`dmesg` shows `Out of memory: Killed process ... (llama-server)`** → the
  model's memory footprint exceeded what the host had free at that moment.
  Free up RAM (close other heavy apps), lower `OLLAMA_MAX_LOADED_MODELS`
  /`OLLAMA_NUM_PARALLEL`, or accept that this model doesn't reliably fit this
  machine.
- **Load reliably times out around `OLLAMA_LOAD_TIMEOUT`, GPU sits near-idle
  the whole time (`gpu_busy_percent` in low single digits), `llama-server` in
  uninterruptible sleep (`D` state)** → likely the ROCm/`comgr` JIT-compile
  stall described above. Switch the quadlet's `Image=` to the non
  `-rocm` tag (Vulkan) and re-run `./scripts/setup.sh`.
- **`podman network exists AI-network` fails in `setup.sh`** → create it:
  `podman network create AI-network`.
- **Commands not found from inside a sandboxed shell** (e.g. a Flatpak'd
  editor terminal) → run `podman` / `systemctl` on the host, prefixing with
  the sandbox's host escape (e.g. `flatpak-spawn --host`).

---

## License

[MIT](LICENSE).
