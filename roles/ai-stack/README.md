# ai-stack

Self-hosted AI services, each a rootless **Podman** container managed by a
**systemd** user *quadlet* so it survives reboots and starts on its own. The
first (and so far only) service here is **[Ollama](https://ollama.com)**
(local LLM server, GPU-accelerated) — more may join later; this README and
the layout below currently describe just that one.

---

## How it works

| Piece | Role |
|-------|------|
| `ollama/ollama` container | Serves the Ollama API on `127.0.0.1:11434`; pulls, loads, and unloads models on demand. |
| `ollama.env.example` → `ollama.env` | Per-machine tuning (max loaded models, parallelism, load timeout, context length). **Not secret** — gitignored because it's VRAM/RAM-dependent, not portable. |
| `data/` | Pulled models + ollama's runtime state. Several GB per model, machine-specific — gitignored (kept via `.gitkeep`). |
| `ollama.container` | Quadlet unit template; `scripts/setup.sh` installs it. |
| systemd user service + lingering | Auto-start on boot, restart on failure, no login needed. |

---

## Prerequisites

- Rootless **Podman ≥ 4.4** (developed on 5.8.4).
- A **systemd** user session (`systemctl --user` works).
- Permission to enable **lingering** (`loginctl enable-linger <user>`; may need sudo).
- A GPU with the right host driver and a `/dev/dri` render node for the
  Vulkan backend (AMD/Intel; NVIDIA works too via its own Vulkan ICD). No GPU?
  Drop the `AddDevice=`/`GroupAdd=`/`SecurityLabelDisable=` lines from
  `ollama.container` and it runs on CPU.
- An existing Podman network named `AI-network`
  (`podman network create AI-network`) that other containers on this host also
  join, so they can reach Ollama at `ollama.local:11434`. Not using that
  setup? Replace `Network=`/`NetworkAlias=` in `ollama.container` with
  whatever fits (e.g. `Network=host`, or drop both for Podman's default
  network).

---

## Quick start

```bash
git clone <this-repo> ai-stack
cd ai-stack

# 1. Per-machine tuning (defaults are fine to start; adjust for your VRAM/RAM).
cp ollama.env.example ollama.env

# 2. Install + start (idempotent — safe to re-run; add --dry-run to preview).
./scripts/setup.sh
```

```bash
curl -s http://127.0.0.1:11434/api/version
```

---

## GPU backend: Vulkan, not ROCm

`ollama.container` pins the **plain** image (`docker.io/ollama/ollama:X.Y.Z`),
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

The machine-specific knobs live in **`ollama.env`** (gitignored, not secret),
so the same repo can drive a laptop with a small GPU and a desktop with a big
one using different settings. Edit it, then `./scripts/setup.sh` to restart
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
Check `podman logs ollama` for `offloaded N/M layers` and `kv_cache: size`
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
./scripts/status.sh          # service + container status
./scripts/logs.sh            # follow logs (optional arg: tail line count)
systemctl --user restart ollama.service
git pull && ./scripts/setup.sh   # apply an image version bump (Renovate PR) + restart
./scripts/uninstall.sh       # stop + remove (keeps data/, i.e. your pulled models)
./scripts/uninstall.sh --purge   # also delete data/ (every pulled model is lost)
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
| `gitea` | Manage the Gitea instance (repos, descriptions, PRs, issues, raw API) through `gitea-api`, a wrapper that reads the token from git's credential helper, passes it to curl over stdin so it never appears in `ps`, and scrubs it from all output. The agent never sees the credential. |

---

## Files

| File | Committed? | Notes |
|------|-----------|-------|
| `ollama.container` | ✅ | Quadlet template (path is a placeholder). |
| `ollama.env.example` | ✅ | Template for `ollama.env`. |
| `scripts/*.sh` | ✅ | setup / uninstall / status / logs (`--help` on the first two). |
| `.github/workflows/lint.yml`, `.yamllint` | ✅ | Lint CI + its config. |
| `renovate.json` | ✅ | Renovate config. No custom manager needed: Renovate's built-in `quadlet` manager reads the pinned image straight from `ollama.container`. |
| `LICENSE`, `SECURITY.md` | ✅ | MIT license, security notes. |
| `ai-stack.code-workspace` | ✅ | Portable VS Code workspace — open it after cloning. |
| `ollama.env` | ❌ gitignored | Per-machine tuning. Not secret, just not portable. |
| `data/` | ❌ gitignored | Pulled models + ollama's runtime state. |

---

## Troubleshooting

- **A model never responds; `ollama ps` / `/api/ps` stays empty while you
  wait** → it's still loading, not "not working." Check `./scripts/logs.sh`
  for `load_tensors: offloaded N/N layers to GPU` (weights are on the GPU) vs.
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
  stall described above. Switch `ollama.container`'s `Image=` to the non
  `-rocm` tag (Vulkan) and re-run `./scripts/setup.sh`.
- **`podman network exists AI-network` fails in `setup.sh`** → create it:
  `podman network create AI-network`.
- **Commands not found from inside a sandboxed shell** (e.g. a Flatpak'd
  editor terminal) → run `podman` / `systemctl` on the host, prefixing with
  the sandbox's host escape (e.g. `flatpak-spawn --host`).

---

## License

[MIT](LICENSE).
