# ai-stack

Self-hosted AI services, each a rootless **Podman** container managed by a
**systemd** user *quadlet*, so it starts at boot on its own.

| Service | Serves | Reachable at |
|---------|--------|--------------|
| **[nginx](https://nginx.org)** | the front door: authentication and routing | `127.0.0.1:4000` |
| **[ollama](https://ollama.com)** | LLMs, image understanding and decision models included | `ollama.local:11434` (AI-network) |
| **[LocalAI](https://localai.io)** | speech-to-text, text-to-speech, image generation and editing | `localai.local:8080` (AI-network) |

**One port, one key.** Only nginx publishes a port; the two behind it
authenticate nobody and are reachable over the container network alone. nginx
checks the key, picks the upstream from the path, and serves a `/v1/models`
built from both. Both inference services use the GPU through **Vulkan**, not
ROCm ([GPU backend](#gpu-backend-vulkan-not-rocm)).

## Layout

```
templates/<name>.container.j2    a service's Quadlet unit
files/<name>.image               its image, pinned; Renovate proposes updates
templates/<name>.env.j2          its settings; the per-machine ones are variables
files/ai-network.network         the AI-network the services share
files/nginx.conf, gateway.js     the gateway
files/ai-*, templates/ai-key.sh.j2   the command-line tools, as ~/.local/bin/ai-*
files/opencode.json              opencode's config for the local models
```

The state is in `containers/<name>/` of the main checkout
([containers-dir](../containers-dir/README.md)): ollama's models, LocalAI's
models and backends, nginx's client keys. `files/<name>.gitignore` keeps the
models out of the containers repository.

The services need a `/dev/dri` render node and the host's Vulkan driver (AMD,
Intel, or NVIDIA's own ICD); without a GPU, drop the `AddDevice=` and
`GroupAdd=` lines of the quadlets and they run on the CPU. Other containers on
the host can join `AI-network` and reach the services by their aliases.

## Running it

The stack runs where the host's `roles_enabled` lists `ai-stack`; the role
needs no root:

```bash
./scripts/apply.sh <host> --tags ai-stack    # desktop-ryzen-5950x: add -e ansible_become=false
```

nginx refuses everything until a client has a key. The role creates one
named `opencode`; the command-line tools take one named `cli`:

```bash
ai-key new cli
curl -s -H "Authorization: Bearer $(ai-key cli)" http://127.0.0.1:4000/v1/models
```

`ai_stack_state: absent` stops the stack and removes its units and commands,
keeping the models; `purged` deletes those too.

## Operating it

```bash
ai-status              # every service: systemd state, container, ports
ai-logs localai        # follow one service's logs (optional tail count)
curl -s localhost:4000/healthz
systemctl --user restart ollama.service
```

An image update is a Renovate pull request against `files/<name>.image`;
after the merge, `--tags ai-stack` pulls it and restarts the stack.

---

## GPU backend: Vulkan, not ROCm

On the desktop's RDNA4 card (`gfx1201`, RX 9070 XT), serving `gpt-oss:20b`
at a 65536 context, measured the same day with the same settings:

| | Vulkan | ROCm |
|---|---|---|
| generation | **120 tok/s** | 103 tok/s |
| host RAM held | **1.6 GB** | 3.1 GB |
| VRAM | 14.8 GB | 15.0 GB |

ROCm works; it is behind on both numbers that matter for a resident service.
On other hardware, measure again ([Measuring a change](#measuring-a-change)).

For LocalAI the variant decides more than speed: the image's
`/run/localai/capability` picks which build of each backend gets pulled. With
`vulkan`, whisper arrives as a 488 MB GPU build; the ROCm speech backend is
20 GB and, for an 82M-parameter TTS model, slower than the CPU build.

---

## nginx — the front door

Every client talks to `127.0.0.1:4000` with `Authorization: Bearer <key>`.
`/v1/audio/*` and `/v1/images/*` go to LocalAI, everything else to ollama, so
nothing has to read a model name out of a request body. `files/nginx.conf`
replaces the image's own configuration, because `load_module` is legal only in
the main context.

### One key per client

Each client has its own key, so one is revoked without touching the rest, and
the access log names who asked:

```console
192.0.2.10   opencode [24/Sep/2026:16:23:09 +0000] "POST /v1/chat/completions HTTP/1.1" 200 …
```

```bash
ai-key new homeassistant    # prints the new key
ai-key homeassistant        # prints it again later
ai-key list
ai-key revoke homeassistant
```

The keys are in `containers/nginx/keys/clients.map`, one `"Bearer <key>"
<name>;` line each, which nginx's `map` reads; a header that matches no line
maps to an empty name, which is refused. nginx rereads the file on reload,
which reaches the workers a moment later, so `ai-key` returns only once the
gateway answers 200 for a new key or 401 for a revoked one.

### What gateway.js answers

Three routes go through `files/gateway.js` (njs, which is why the image is
`nginx:alpine`, not `alpine-slim`):

- **`/v1/models`** concatenates both listings; an upstream that is down
  contributes nothing instead of failing the request.
- **`/healthz`** asks each upstream its own probe, with short timeouts, and
  needs no key. 200 means every service can take work; 503 names the one that
  cannot:

  ```console
  {"status":"degraded","nginx":"ok","ollama":"unreachable (504)","localai":"ok"}
  ```

- **`/v1/images/*`** gives image generation the GPU to itself: nginx unloads
  every ollama model and stops every LocalAI model first, and stops the image
  model once the answer is in. A request arriving *during* a generation is not
  covered: ollama then places part of its model on the CPU. A generated image
  comes back as `b64_json` or as a `url` under `/generated-images/`, guarded by
  the same key.

`/api/*`, ollama's management API, answers 404: managing models goes through
`podman exec` ([Managing models](#managing-models)).

### Streaming

nginx forwards streams untouched. Chat completions stream on `"stream":
true`; image generation does not stream. Speech-to-text streams on
`stream=true` as `transcript.text.delta` events, one per whisper window, so a
short clip arrives in a single event.

Text-to-speech streams on `"stream": true`: audio starts as synthesis
proceeds instead of at the end, but in WAV/PCM whatever `response_format`
says. A player wants the stream; a file on disk wants the default, which is
what `ai-tts` uses.

### Why there is no gateway process

LiteLLM held about a gigabyte of memory before serving a request; nginx does
the routing and the merged listing in tens of megabytes. Model names are the
upstreams' own, with nothing to alias them. LiteLLM is worth bringing back
only if a cloud provider joins the local ones.

---

## ollama — LLMs

### Per-machine tuning

The role's `ai_stack_ollama_*` variables ([defaults/main.yml](defaults/main.yml)),
set in the host's `host_vars`, are written into `containers/ollama/ollama.env`:

| Variable | Meaning | Too high costs |
|---|---|---|
| `ai_stack_ollama_max_loaded_models` | models resident at once | VRAM, evictions |
| `ai_stack_ollama_num_parallel` | concurrent requests per model | KV-cache memory |
| `ai_stack_ollama_load_timeout` | how long a load may take | a stuck load fails later |
| `ai_stack_ollama_context_length` | default context of a load | KV-cache memory, by attention architecture (below) |

The fixed settings and the reason for each are in
[templates/ollama.env.j2](templates/ollama.env.j2) and
[templates/localai.env.j2](templates/localai.env.j2).

### Cold start

An unloaded model is reloaded on the next request. Timed to the first audio
of a speech round trip (whisper, the LLM, the voice):

| | first audio |
|---|---|
| everything resident | **1.9 s** |
| everything cold | **14.0 s** |

The containers cost about a second; the rest is the three loads.
`OLLAMA_KEEP_ALIVE` and `LOCALAI_WATCHDOG_IDLE_TIMEOUT` are both ten minutes,
so the stack goes cold together. Keeping all of it resident would hold about
14.5 GB of VRAM permanently.

### Why the KV cache is quantised

`OLLAMA_KV_CACHE_TYPE=q8_0` saves about 730 MB at a 65536 context. On an
empty card it costs a few percent of speed (158.0 vs 151.4 tok/s), but with
whisper resident the f16 cache no longer fits and part of the model spills to
the CPU:

| with whisper resident | f16 | q8_0 |
|---|---|---|
| layers on GPU | 92-93% | **all** |
| load | 10.2 s | **5.8 s** |
| generation | 131.5 tok/s | **151.4 tok/s** |

A `CPU/GPU` split in the processor column of `podman exec ollama ollama ps`
is the thing to avoid.

### Context cost is architectural

At a 65536 context on the 16 GB card:

| Model | KV cache | Layers on GPU |
|---|---|---|
| `gpt-oss:20b` — MoE, sliding-window attention, 12 KV layers | 1.5 GB | all |
| a dense ~24B, 40 KV layers | 10.2 GB | 23/41, slow |

Similar file sizes, a 7× difference in context cost, so the context is tuned
per model family. After a load, `ai-logs ollama` shows `offloaded N/M layers`
and `kv_cache: size`; a partial offload means the context is too big for that
model on this card.

### The models and their contexts

| Name | What | Context |
|---|---|---|
| `gpt-oss:20b-harmony-128k` | the default LLM for opencode and the agents | 131072 |
| `muse-glimmer-uncensored:30b-128k` | alternative in opencode; stronger, slower | 131072 |
| `gemma4:12b-it-q8_0` | images ([The vision model](#the-vision-model)) | 65536 |
| `nimble`, `clef-flash` | [decision models](#decision-models) | their own |

Each context is baked into the model, not set server-wide, so a model
loaded alongside gets ollama's default. A second name for the same weights
costs no disk, but the two load separately and replace each other. To set or
change one:

```bash
podman exec ollama sh -c "printf 'FROM <base>\nPARAMETER num_ctx <tokens>\n' \
  > /tmp/Modelfile && ollama create <name> -f /tmp/Modelfile"
```

`podman exec ollama ollama ps` shows the context each loaded model got and its
share on the GPU.

**`gpt-oss:20b-harmony-128k`** is `FROM gpt-oss:20b`, the registry build, at a
131072 context. The agents drive it through tools, and the registry build uses
ollama's `harmony` tool renderer, which handles a multi-turn tool loop
reliably; a GGUF that ships its own chat template mis-renders such a loop (the
model stalls or the request 500s), so a conductor task that needs many
sequential tool calls rarely finishes. It sits 100% on the GPU at this context
(12 GB).

opencode runs it at **high** reasoning effort by default (the `#high` on the
top-level `model`): at a lower effort gpt-oss reasons and uses tools far less,
and then fills a thin answer with unverified specifics. The `title` agent keeps
the default effort (the task is cheap). The `reverse-engineer` agent runs at
**medium**, not high: at high it spends so long reasoning per step that it
exhausts opencode's step budget before it exports, leaving no file; medium
reasons enough to name functions well and still finishes the tool loop.

**`muse-glimmer-uncensored:30b-128k`** is the slower, stronger alternative to
pick in opencode: better than gpt-oss at code, multi-step edits and Hungarian,
at about a third of its speed. It is a dense 28B, but its sliding-window
attention keeps the cache small, so the 12 GB IQ3_S quant sits 100% on the GPU
at this context; IQ4_XS does not fit. The `reverse-engineer-glimmer` agent is
the `reverse-engineer` workflow on this model.

ollama's own `hf.co/…` pull fails on this repository, so import the file:

```bash
f=Muse-Glimmer-1.5-30B-Uncensored-IQ3_S.gguf
curl -L -o containers/ollama/data/$f \
  https://huggingface.co/AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF/resolve/main/$f
podman exec ollama sh -c "printf 'FROM /root/.ollama/$f\nRENDERER glimmer\nPARSER glimmer\nPARAMETER temperature 1\nPARAMETER top_k 64\nPARAMETER top_p 0.95\nPARAMETER num_ctx 131072\n' \
  > /tmp/Modelfile && ollama create muse-glimmer-uncensored:30b-128k -f /tmp/Modelfile"
rm containers/ollama/data/$f
```

- **Reasoning strength** is a number: a system message with
  `Reasoning strength: 256.` makes it think longer. Without one it runs at 32,
  and `reasoning_effort` has no effect.
- **ollama 0.40.25 breaks it**: with the `q8_0` KV cache its output turns into
  one repeated letter until the model is reloaded. Before merging an
  ollama update, hold a long conversation with this model on the new version.

### The vision model

`gemma4:12b-it-q8_0` answers questions about images: the same
`/v1/chat/completions`, with an `image_url` part carrying a `data:` URI. It is
the strongest vision model that fits the card whole (the 27-31B ones are
17-20 GB even at Q4); its sliding-window attention keeps the 64k cache at
about 0.6 GB. ollama swaps it with gpt-oss as requests ask.

```bash
ai-vision photo.jpg                                   # a description
ai-vision -q "What does the sign say?" street.png
ai-vision -q "What changed?" before.png after.png     # several at once
```

`-e low` (`"reasoning_effort": "low"`) shortens its thinking. In opencode it
is the provider's second model and takes images through `-f picture.png` or a
paste.

### Reverse engineering

`ai-re` is an MCP server that turns a binary into annotated C. opencode's
`reverse-engineer` agent drives it: give it a path and it decompiles the whole
binary once with headless Ghidra, then names and comments the functions that
matter and writes the result to a `.c` file.

```
opencode   →  @reverse-engineer  →  ghidra-re MCP (ai-re)  →  headless Ghidra
```

Ghidra runs a single time per binary; the decompiled corpus is cached under
`$XDG_CACHE_HOME/ai-re` by the file's sha256, so every list/search/decompile
call after that is instant and spends the model's context on code, not
re-analysis. The tools are `open_binary`, `list_functions`, `search_code`,
`decompile`, `annotate` (a rename or comment, which propagates to every later
view and to the export) and `export_c` (writes the deliverable to a file rather
than into the chat). ELF/PE/Mach-O are auto-detected, and an ESP8266 firmware
image is rewritten as an ELF, which Ghidra loads without an extension. Other raw
firmware takes a `processor` (a Ghidra language id) and a load address. The 20B
model is reliable at reading and annotating decompiled code, but weak at
navigating an unfamiliar stripped firmware to a single buggy function on its
own.

Ghidra is the host's flatpak; a machine without it uses the container of the
[reverse-engineer skill](../agents/files/skills/reverse-engineer/SKILL.md),
which also covers a machine without a local model.

### Decision models

A decision model answers typed questions about a text with probabilities,
scoring every option in one forward pass. ollama serves them on
`/v1/systemone`, which nginx passes through:

```bash
podman exec ollama ollama pull nimble       # 9B, text
podman exec ollama ollama pull clef-flash   # 9B, text and images
```

A request carries the text as `state`, images as base64 in `images`
(clef-flash only), and up to 64 named `questions`, each `choice`, `noul` (yes
or no) or `score` (ordered levels). `ai-decide` builds them:

```bash
ai-decide -s "I was charged twice, please refund one." \
  -c 'team=Which team?|billing=Payments and refunds|technical=Bugs|sales' \
  -n 'refund=Does the customer ask for a refund?' \
  -r 'urgency=How urgent?|Routine|Soon|Urgent'
ai-decide -f mail.txt -n 'Is this spam?'
ai-decide -i photo.jpg -n 'Is it snowing?'     # -i: clef-flash
```

A `noul` answer is the probability that the statement is true; a `score` is
the probability-weighted level; `confidence` says how concentrated the
probabilities are, not how likely the answer is right. The models read a
question literally: "explicitly asks for a refund" can come out no for a text
that asks for the money back in other words.

### Measuring a change

`ai-bench` reports cold start, generation speed, time to first token, prompt
intake and the largest prompt accepted, over plain `/v1/chat/completions`:

```bash
ai-bench --key "$(ai-key cli)" http://127.0.0.1:4000 gpt-oss
ai-bench -g -n 10 --key "$(ai-key cli)" http://127.0.0.1:4000 gpt-oss
```

To measure an upstream without the gateway, run it from a container on the
network: `podman run --rm --network AI-network -v
~/.local/bin/ai-bench:/bench.py:ro --entrypoint python3 <any-python-image>
/bench.py -g http://ollama.local:11434 gpt-oss:20b`.

Generation moves by 10-20% with whatever else holds the GPU, so compare
medians of runs taken back to back.

### Managing models

```bash
podman exec -it ollama ollama <pull|list|ps|rm|run> ...
```

A model added here appears in `/v1/models` on its own.

---

## LocalAI — speech and images

An OpenAI-compatible server for what is not an LLM: `POST /v1/audio/speech`
(text to speech), `POST /v1/audio/transcriptions` (speech to text), `POST
/v1/images/generations`. `containers/localai/localai.env` switches off
everything else it ships (web UI, model store, agents, MCP), so an idle server
holds tens of megabytes and no VRAM. It serves no LLM: with one resident, all
backends together would need 15.5 GB of the card's 16.3 GB.

The env sets `LOCALAI_ALLOW_INSECURE_PUBLIC_BIND=true`, because LocalAI
refuses a wildcard bind without authentication; the quadlet publishes no port
and the gateway authenticates ([SECURITY.md](SECURITY.md)).

### Speech

```bash
ai-tts -o welcome.mp3 "Dinner is ready."
ai-tts -o article.mp3 < article.txt
ai-tts -o line.flac -v af_bella "Anything you like."
ai-tts -l                        # models this server has
ai-stt recording.mp3
ai-stt -g en audio/*.mp3         # -g: a language hint; several files print name<TAB>text
ai-stt -j clip.wav > clip.json   # full response: segments and timings
ai-subtitle -g en 'Episode 01.mkv'  # writes 'Episode 01.en.srt' beside it
```

`ai-stt` sends a file in one request, which suits a clip. For a film or an
episode `ai-subtitle` cuts the audio at silences into one- to two-minute
chunks, retries a chunk that fell into Whisper's repetition loop in two
halves, and writes an `.srt`; its header says what else it drops. A file whose
`.srt` already exists is skipped, so a batch can be rerun.

`ai-tts` takes the format from the output name (mp3, opus, aac, flac, wav,
pcm, all from the server); `TTS_URL`, `TTS_MODEL` and `TTS_VOICE` change the
defaults. Both send `AI_STACK_API_KEY`, else the `cli` key. The same text in
the same voice gives the same bytes. The kokoros backend ignores the API's
`speed`.

`/v1/audio/voices` answers empty, but the voices are the names in the weights
zip:

```bash
python3 -c 'import zipfile; print(*sorted(
  n.removesuffix(".npy") for n in zipfile.ZipFile(
  "containers/localai/models/voices-v1.0.bin").namelist()))'
```

The first letter is the language (`a` American English, `b` British, then
`e`, `f`, `h`, `i`, `j`, `p`, `z`), the second the gender.

The endpoints, for what the wrappers do not cover:

```bash
curl http://127.0.0.1:4000/v1/audio/speech -H "Authorization: Bearer $KEY" \
  -H 'Content-Type: application/json' \
  -d '{"model":"kokoros","voice":"af_heart","input":"Anything here."}' -o out.wav
curl http://127.0.0.1:4000/v1/audio/transcriptions -H "Authorization: Bearer $KEY" \
  -F file=@out.wav -F model=whisper-large-q5_0
```

`whisper-large-q5_0` holds about 1.6 GB of VRAM while loaded and transcribes
at about 9× real time; beside a resident LLM, `medium` or `small` may be the
better trade.

### Backends

Each engine is a separate OCI image LocalAI downloads into
`containers/localai/backends/` and runs as a child process:

| Installed | Size | Runs on |
|---|---|---|
| `vulkan-whisper` | 488 MB | GPU |
| `cpu-kokoros` | 71 MB | CPU |
| `vulkan-stablediffusion-ggml` | 671 MB | GPU |

`kokoros` is the Rust/ONNX build of Kokoro: the PyTorch build is 1.4 GB and
holds 1.1 GB of RAM against 493 MB, sounds the same, and is twice as slow to
start, which matters more here than its speed once warm.

```bash
podman exec localai /local-ai backends list
podman exec localai /local-ai backends install localai@<backend>
podman exec localai /local-ai models install localai@<model>
systemctl --user restart localai.service   # picks up models added while running
```

A model is a small YAML in `containers/localai/models/` naming a backend and
weights, so one can be written by hand. The gallery installs backends without
signature verification, and a 404 during `models install` usually means the
upstream file was renamed.

### Image generation

`z-image-turbo` (Z-Image Turbo, 6B, eight steps, Apache 2.0, renders legible
text) turns a prompt into a PNG; a 1024×1024 image takes about 25 seconds
including the load, about 11 GB of weights.

```bash
ai-image -o cat.png "A ginger cat asleep on a knitted blanket"
ai-image -s 1344x768 -o banner.png < prompt.txt
```

`flux2-klein-9b` (FLUX.2 [klein] 9B, four steps, FLUX Non-Commercial License)
edits an image by instruction; several `-i` images combine, and the result
takes the size of the first:

```bash
ai-image -i shop.png -o shop2.png 'Change the sign to read "CUKRÁSZDA"'
ai-image -i street.png -i man.png -o out.png \
  "Put the man from the second image into the first, walking on the street"
```

Both run on the `stablediffusion-ggml` backend (`backends install
localai@stablediffusion-ggml`). `size` is rounded up to a multiple of 32, and
more `step`s than the model is distilled for gain little.
`GGML_VK_MAX_NODES_PER_SUBMIT` in `localai.env` keeps each GPU submission
short: a job past the amdgpu timeout resets the whole card. Larger models
(FLUX.2 [dev], Qwen-Image) do not fit the card or hit that timeout.

The weights go in a directory under `containers/localai/models/`, tied
together by a YAML beside it:

| Model | Files | From |
|---|---|---|
| `z-image-turbo` | `z_image_turbo-Q8_0.gguf` | [leejet/Z-Image-Turbo-GGUF](https://huggingface.co/leejet/Z-Image-Turbo-GGUF) |
| | `Qwen3-4B-Instruct-2507-Q8_0.gguf` | [unsloth/Qwen3-4B-Instruct-2507-GGUF](https://huggingface.co/unsloth/Qwen3-4B-Instruct-2507-GGUF) |
| | `ae.safetensors` | [Comfy-Org/z_image_turbo](https://huggingface.co/Comfy-Org/z_image_turbo), `split_files/vae/` |
| `flux2-klein` | `flux-2-klein-9b-Q4_0.gguf` | [leejet/FLUX.2-klein-9B-GGUF](https://huggingface.co/leejet/FLUX.2-klein-9B-GGUF) |
| | `Qwen3-8B-Q4_K_M.gguf` | [unsloth/Qwen3-8B-GGUF](https://huggingface.co/unsloth/Qwen3-8B-GGUF) |
| | `flux2-vae.safetensors` | [Comfy-Org/flux2-dev](https://huggingface.co/Comfy-Org/flux2-dev), `split_files/vae/` |

```yaml
# containers/localai/models/z-image-turbo.yaml
name: z-image-turbo
backend: stablediffusion-ggml
known_usecases:
    - image
step: 8                      # flux2-klein-9b: 4
cfg_scale: 1
parameters:
    model: z-image-turbo/z_image_turbo-Q8_0.gguf
options:
    - diffusion_model
    - llm_path:z-image-turbo/Qwen3-4B-Instruct-2507-Q8_0.gguf
    - vae_path:z-image-turbo/ae.safetensors
    - sampler:euler
    - diffusion_flash_attn:true
```

`flux2-klein-9b.yaml` is the same with its name, `step: 4` and the three
`flux2-klein/` files.

---

## opencode

[opencode](https://opencode.ai) is the terminal agent pointed at these models.
The role copies `files/opencode.json` into opencode's config directory and
writes its API key to a file beside it. The config:

- points the `ai-stack` provider at `http://127.0.0.1:4000/v1`;
- declares each model's context and whether it takes images, since opencode
  otherwise assumes 200k tokens and image input for an unknown model;
- makes the 128k gpt-oss the default, also for the agent that titles sessions;
- denies every other provider, so the built-in cloud models stay out of the
  picker (add an `allow` after the deny to let one in);
- ends `permissions` with an `external_directory` rule that denies `*`, which
  the role checks before installing ([SECURITY.md](SECURITY.md)).

From a script, call it by its full path, since Homebrew's bin is only on an
interactive shell's PATH, and run it in the background rather than under a
foreground `timeout`, which hangs it:

```bash
/home/linuxbrew/.linuxbrew/bin/opencode run -m ai-stack/gpt-oss:20b-harmony-128k "…"
```

opencode takes its project from `$PWD`. `flatpak-spawn --host` starts it in
`$HOME`, which makes the whole home the project and voids the
`external_directory` rule; `host-exec` passes the caller's `$PWD`, or `cd`
first in a host shell.

---

## Troubleshooting

- **A model never answers, `ollama ps` stays empty** → it is still loading.
  `ai-logs ollama` shows `load_tensors: offloaded N/N layers to GPU` once the
  weights are on the GPU.
- **A load times out with the GPU near idle and `llama-server` in `D` state,
  or `dmesg` shows the OOM killer** → the host is short of RAM (not VRAM) for
  this model. Free some, or lower `ai_stack_ollama_max_loaded_models` /
  `ai_stack_ollama_num_parallel`. A model larger than VRAM and RAM together
  never loads.
- **`localai.service` exits with `refusing to start: API bound to public
  address`** → `LOCALAI_ALLOW_INSECURE_PUBLIC_BIND` is missing from
  `localai.env`; apply the role.
- **A stray file in `containers/localai/models/` shows in `/v1/models`** →
  LocalAI lists everything there; remove it.
- **AI-network has another subnet than `files/ai-network.network`** → it was
  created by hand, and an existing network is kept. Recreate it with every
  container on it stopped:

  ```bash
  systemctl --user stop nginx ollama localai
  podman network rm AI-network
  systemctl --user restart ai-network-network.service   # creates it again
  systemctl --user start ollama localai nginx
  ```

- **`podman` or `systemctl --user` missing or showing nothing** → the shell
  is in a sandbox (a Flatpak editor's terminal); run them on the host
  (`flatpak-spawn --host`, or the `host-exec` skill).
