# ai-stack

Self-hosted AI services, each a rootless **Podman** container managed by a
**systemd** user *quadlet* so it survives reboots and starts on its own.

| Service | Serves | Reachable at |
|---------|--------|--------------|
| **[nginx](https://nginx.org)** | The front door: authentication, routing, later TLS | `127.0.0.1:4000` |
| **[ollama](https://ollama.com)** | Local LLM inference, image understanding and decision models included | `ollama.local:11434` (AI-network) |
| **[LocalAI](https://localai.io)** | Speech-to-text, text-to-speech, image generation and editing | `localai.local:8080` (AI-network) |

**One port, one key.** Only nginx publishes anything; the two behind it
authenticate nobody and are reachable over the container network alone. nginx
checks the key and picks the upstream from the path, and serves a `/v1/models`
built out of both, so every model of either appears in one listing.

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
- A Podman network named `AI-network` that other containers on this host can
  also join. The services find each other by alias on it — `ollama.local:11434`,
  `localai.local:8080` — and it is the only way to reach the two that publish
  no port. `setup.sh` creates it on the private subnet `10.89.21.0/24` if it
  does not exist; set `AI_NETWORK_SUBNET` to pick another where that one is
  taken. A network that already exists is left alone, with a warning if its
  subnet differs. Moving one means recreating it, with every container on it
  stopped:

  ```bash
  systemctl --user stop nginx ollama localai
  podman network rm AI-network
  podman network create --subnet 10.89.21.0/24 AI-network
  systemctl --user start ollama localai nginx
  ```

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

nginx starts with no keys and refuses everything until it has some. Give the
command-line scripts theirs:

```bash
./scripts/api-key.sh new cli
curl -s -H "Authorization: Bearer $(./scripts/api-key.sh cli)" http://127.0.0.1:4000/v1/models
```

`scripts/tts.sh` and `scripts/stt.sh` take the `cli` key themselves, and
`scripts/install-opencode.sh` creates one named `opencode`.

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
## nginx — the front door

Every client talks to `127.0.0.1:4000` and sends the key as
`Authorization: Bearer <key>`. nginx checks it and picks the upstream from the
path: `/v1/audio/*` and `/v1/images/*` go to LocalAI, everything else to
ollama. The two never serve the same route, so nothing has to read a model name out of a
request body.

`services/nginx/conf/nginx.conf` is the whole of it. It replaces the image's
own rather than adding to `conf.d`, because `load_module` is only legal in the
main context.

### One key per client

Each client has its own key, so one that leaks or is retired is revoked without
touching the rest, and the access log names who asked:

```console
192.0.2.10   opencode [24/Sep/2026:16:23:09 +0000] "POST /v1/chat/completions HTTP/1.1" 200 …
192.0.2.10   cli      [24/Sep/2026:16:23:20 +0000] "POST /v1/audio/speech HTTP/1.1" 200 …
```

```bash
./scripts/api-key.sh new homeassistant    # prints the new key
./scripts/api-key.sh homeassistant        # prints it again later
./scripts/api-key.sh list
./scripts/api-key.sh revoke homeassistant
```

The keys live in `services/nginx/keys/clients.map`, gitignored, one
`"Bearer <key>" <name>;` line each, and nginx pulls that file into the `map`
that decides who a request belongs to. A header that matches no line maps to
an empty name, and an empty name is refused.

nginx reads the file only at startup and on reload, and a reload hands over to
new workers asynchronously, so a revoked key keeps working for about a tenth of
a second after nginx has been told. `api-key.sh` therefore does not return
until the gateway answers the way it should: 200 for a new key, 401 for a
revoked one.

### What njs answers

Three routes go through `services/nginx/js/gateway.js` rather than straight to
an upstream, because neither upstream can handle them alone.

`/v1/models` subrequests both listings and concatenates them. An upstream that
is down contributes nothing instead of failing the request, so a working model
is never hidden by a broken neighbour.

`/healthz` asks each upstream its own probe — `/api/version` and `/readyz` —
and is healthy only when both are. It needs no key, since whether the stack is
up is not a secret and whatever polls it should not have to hold one.

```console
$ curl -s localhost:4000/healthz
{"status":"ok","nginx":"ok","ollama":"ok","localai":"ok"}

$ curl -s localhost:4000/healthz          # with one service frozen
{"status":"degraded","nginx":"ok","ollama":"unreachable (504)","localai":"ok"}
```

200 means every service can take work; 503 names the one that cannot. The
probes carry their own short timeouts rather than the long one a generation
needs, so a health check answers while whatever polls it is still listening.

`/v1/images/*` gives image generation the GPU to itself. The image model needs
nearly the whole card while it works, and neither server knows what the other
holds, so nginx first unloads every ollama model and stops every model LocalAI
has loaded, speech included, then passes the request on, and stops the image
model once the answer is in rather than leave it on the card until the idle
watchdog comes round. Chat requests need nothing of the kind, since ollama
swaps its own models. What this does not cover is another request arriving
*while* an image is being generated: ollama then sees less free VRAM and places
part of its model on the CPU, and a speech model loading into what is left may
not fit.

A generated image comes back as `b64_json` or as a `url` under
`/generated-images/`, which nginx serves from LocalAI and guards with the same
key.

njs is why the image is `nginx:alpine` rather than `alpine-slim`: the slim
variant ships no modules, and `ngx_http_js_module` is one of them.

### What does not pass through

`/api/*` — ollama's own `pull`, `tags`, `ps` and `delete` — returns 404 here.
Managing models is administration, and this is the door that will one day face
the LAN, so it stays on `podman exec` (see "Managing models").

### Streaming

All three endpoints stream, and nginx forwards each one untouched.

**Chat completions** stream token by token on `"stream": true`, as usual.
Image generation does not stream; the response arrives when the image is done.

**Speech-to-text** streams on `stream=true`, in server-sent events carrying
`transcript.text.delta`. whisper works through the audio a window at a time, so
that is the granularity: on a long recording the first text arrives roughly
half way through, and the rest follows steadily. A clip short enough to fit one
window has nothing to stream and arrives in a single event, which is not a
failure.

**Text-to-speech** streams on `"stream": true`, and this is the one worth
knowing about, because the default is not obvious:

| | first audio | complete |
|---|---|---|
| default | at the end | one mp3 |
| `"stream": true` | as synthesis proceeds | sooner than the default |

Streaming also **ignores `response_format` and emits WAV/PCM**, since the
container formats want a header the encoder cannot write until it knows the
length. So a player that consumes bytes as they arrive wants `"stream": true`,
and something that wants an `.mp3` on disk wants the default — which is why
`scripts/tts.sh` does not pass it.

For a voice assistant, use it: the wait before audio starts otherwise grows
with the length of the answer.

### Why there is no gateway process

LiteLLM sat here for a while, routing by model name and merging the catalogue.
It costs about a gigabyte of resident memory before it has served a request —
an empty `model_list` measures the same — which is the price of its import
tree, not of anything configured. nginx does both jobs in tens of megabytes.

The trade is that model names are now the upstreams' own, with nothing to alias
them, and that the merge is fifteen lines in this repository rather than
somebody else's product. Put LiteLLM back if a cloud provider ever joins the
local ones: routing across vendors is what it is actually for.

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

### Cold start

A model that has been unloaded is reloaded on the next request, and each of the
three pays its own. From a standing start, timed to the moment speech begins:

| | first audio |
|---|---|
| everything resident | **1.9 s** |
| everything cold | **14.0 s** |

The containers are not the cost — the gateway lists all three models about a
second after a restart, while none of them is in VRAM. The twelve seconds are
the loads: roughly 3s for whisper, 6s for the language model, 3s for the voice.

`OLLAMA_KEEP_ALIVE` and `LOCALAI_WATCHDOG_IDLE_TIMEOUT` decide when that
happens, and are set to the same ten minutes so the stack goes cold together
rather than one piece at a time. Keeping everything resident indefinitely is
one setting away in each, at the price of about 14.5GB of VRAM held
permanently — which on a card this size leaves nothing for anything else the
machine does.

### Why the KV cache is quantised

`OLLAMA_KV_CACHE_TYPE=q8_0` takes roughly 730MB off a 65536-token context on
this model. On an empty card that is a poor trade — generation drops a few
percent and nothing needs the room. It is not an empty card: the speech server
holds about 1.6GB whenever it has transcribed something recently, and the
remaining headroom is thin enough that a model loading into it spills part of
itself onto the CPU.

That spill is what the setting is really for. With whisper resident and ollama
restarting into what is left:

| | f16 | q8_0 |
|---|---|---|
| layers on GPU | 92-93% | **all** |
| load | 10.2 s | **5.8 s** |
| generation | 131.5 tok/s | **151.4 tok/s** |

So the quantisation is faster in the case that actually happens, and slower
only in the one where nothing else is loaded (158.0 vs 151.4 tok/s). Watch
`podman exec ollama ollama ps` for a `CPU/GPU` split in the processor column —
that split is the thing worth avoiding, and it costs far more than the
quantisation does.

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
[ggml-org GGUF](https://huggingface.co/ggml-org/gpt-oss-20b-GGUF) carry the
same MXFP4 experts, but the registry keeps the attention and embedding tensors
in BF16 where ggml-org stores them as Q8_0. Both run on llama.cpp, and on this
card the difference is not small: 122 vs 155 tok/s, and about 1GB of VRAM. The
faster one is imported under its own
name rather than over `gpt-oss:20b`, so a later `ollama pull` cannot quietly
put the slower packaging back:

```bash
ollama create gpt-oss:20b-ggml -f -  <<'EOF'
FROM /path/to/gpt-oss-20b-MXFP4.gguf
EOF
```

Its 65536-token context is baked into the model rather than set server-wide,
so anything else loaded alongside it gets ollama's own default instead of a
context it will never use:

```bash
podman exec ollama sh -c "printf 'FROM gpt-oss:20b-ggml\nPARAMETER num_ctx 65536\n' \
  > /tmp/Modelfile && ollama create gpt-oss:20b-ggml -f /tmp/Modelfile"
```

opencode uses a second name for the same weights, with the model's full
131072-token context. A name costs no disk, only its own parameters:

```bash
podman exec ollama sh -c "printf 'FROM gpt-oss:20b-ggml\nPARAMETER num_ctx 131072\n' \
  > /tmp/Modelfile && ollama create gpt-oss:20b-ggml-128k -f /tmp/Modelfile"
```

At 131072 tokens the model still sits wholly on the GPU, but leaves less room
beside it for the speech models, which is why only opencode asks for it. The
two names load separately: asking for one while the other is resident
replaces it, at the cost of a cold start.

`podman exec ollama ollama ps` reports the context each loaded model actually
got and how much of it sits on the GPU, which is the way to check this rather
than reading the config.

### The vision model

`gemma4:12b-it-q8_0` answers questions about images: the same
`/v1/chat/completions`, with an `image_url` part in the message, a `data:` URI
carrying the picture. gpt-oss has no vision, so this is a second model rather
than a replacement, and ollama swaps between the two as requests ask for them.

It was picked for being the strongest model that fits on this card whole. The
27-31B vision models are 17-20GB even at Q4; of those that fit, Gemma 4 12B and
Qwen3.5 9B score within a point of each other on MMMU-Pro, and side by side on
the same images Gemma was the more consistent. Q8 rather than Q4, since the
card has the room. Its context is baked in the same way as gpt-oss's:

```bash
podman exec ollama sh -c "printf 'FROM gemma4:12b-it-q8_0\nPARAMETER num_ctx 65536\n' \
  > /tmp/Modelfile && ollama create gemma4:12b-it-q8_0 -f /tmp/Modelfile"
```

Gemma's sliding-window attention keeps the cache small: 64k costs about 0.6GB
of VRAM over the 4096 default, and the model still sits wholly on the GPU.

```bash
curl http://127.0.0.1:4000/v1/chat/completions -H "Authorization: Bearer $KEY" \
  -H 'Content-Type: application/json' -d '{"model": "gemma4:12b-it-q8_0",
  "messages": [{"role": "user", "content": [
    {"type": "text", "text": "What is in this picture?"},
    {"type": "image_url", "image_url": {"url": "data:image/jpeg;base64,'"$(base64 -w0 photo.jpg)"'"}}]}]}'
```

`scripts/vision.sh` does this from a shell, printing the answer as it arrives:

```bash
./scripts/vision.sh photo.jpg                                   # a description
./scripts/vision.sh -q "What does the sign say?" street.png
./scripts/vision.sh -q "What changed?" before.png after.png     # several at once
```

It thinks before it answers; `"reasoning_effort": "low"` (`-e low`) shortens
that. In
opencode it is the second model of the provider, and takes images through
`opencode run ... -f picture.png` or a paste.

### Decision models

A decision model answers typed questions about a text with probabilities
instead of prose: which of these options, is this true, where on this scale.
Every option is scored in one forward pass, so an answer takes a fraction of a
second once the model is loaded. ollama serves them on `/v1/systemone`, which
follows TypeSafe's Jev API, and nginx passes it through like any other path:

```bash
podman exec ollama ollama pull nimble       # Bespoke Labs, 9B, text
podman exec ollama ollama pull clef-flash   # Cloudflare, 9B, text and images
```

Both sit wholly on the GPU; the 27B `clef` does not fit the card. A request
carries the text as `state` (a string, or JSON for structured input), images
as base64 in `images` (clef-flash only), and up to 64 named `questions`, each
`choice`, `noul` (yes or no) or `score` (ordered levels):

```bash
curl http://127.0.0.1:4000/v1/systemone -H "Authorization: Bearer $KEY" \
  -H 'Content-Type: application/json' -d '{"model": "nimble",
  "state": "I was charged twice, please refund one.",
  "questions": {"refund": {"type": "noul",
                           "instructions": "Does the customer ask for a refund?"}}}'
```

`scripts/decide.sh` builds the questions from options and prints one line per
answer; with `-i` it switches to clef-flash:

```bash
./scripts/decide.sh -s "I was charged twice, please refund one." \
  -c 'team=Which team?|billing=Payments and refunds|technical=Bugs|sales' \
  -n 'refund=Does the customer ask for a refund?' \
  -r 'urgency=How urgent?|Routine|Soon|Urgent'
./scripts/decide.sh -f mail.txt -n 'Is this spam?'
./scripts/decide.sh -i photo.jpg -n 'Is it snowing?'
```

A `noul` answer is the probability that the statement is true; a `score` is
the probability-weighted level, so it can sit between two levels. `confidence`
says how concentrated the probabilities are, not how likely the answer is to
be right. The models read a question's wording literally: "explicitly asks for
a refund" can come out no for a text that asks for the money back in other
words.

### Measuring a change

`scripts/bench.py` reports cold start, generation throughput, time to first
token, prompt intake and the largest prompt a server accepts. It speaks plain
`/v1/chat/completions`, so the same run works against the gateway or against a
container started by hand with different settings:

```bash
KEY=$(./scripts/api-key.sh cli)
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

ollama's own API is not published, and nginx answers 404 for `/api/*`. Model
management is an administrative job, so it goes through the container:

```bash
podman exec -it ollama ollama <pull|list|ps|rm|run> ...
```

A model added here appears in `/v1/models` on its own — the listing is built
from what the upstreams report, not from a list kept here.

Or interactively: `podman exec -it ollama ollama <pull|list|run|rm> ...`.

---

## LocalAI — speech and image generation

An OpenAI-compatible server for everything that is not an LLM. On the speech
side, `POST /v1/audio/speech` turns text into a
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
the defaults; `AI_STACK_API_KEY` is sent as the bearer token, and the `cli` key
from `api-key.sh` when it is unset. The same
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
and an assistants API. This host wants the speech and image endpoints, so
`services/localai/localai.env` switches the rest off. Inference is unaffected;
an idle server holds tens of megabytes of RAM and no VRAM.

It could serve LLMs too. It does not, because with an LLM resident one server
serving all three roles needs every backend loaded at once — 15.5GB of this
card's 16.3GB, leaving nothing. Split across two services, speech only takes
VRAM while it is working and the watchdog releases it afterwards.

### Backends are separate images, pulled on demand

The core is a small Go router with no inference code; each engine is a separate
OCI image it downloads and extracts into `services/localai/backends/`, then runs
as a child process over gRPC. Only what you install is ever fetched.

| Installed here | Size | Runs on |
|---|---|---|
| `vulkan-whisper` | 488 MB | GPU |
| `cpu-kokoros` | 71 MB | CPU |
| `vulkan-stablediffusion-ggml` | 671 MB | GPU |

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

### Image generation

`z-image-turbo` turns a prompt into a PNG through `POST /v1/images/generations`,
on the `stablediffusion-ggml` backend (stable-diffusion.cpp). Z-Image Turbo is
a 6B model distilled to eight steps, under Apache 2.0, and renders legible text
in the image, accents included.

```bash
./scripts/image.sh -o cat.png "A ginger cat asleep on a knitted blanket"
./scripts/image.sh -s 1344x768 -o banner.png < prompt.txt
```

A 1024×1024 image takes about 25 seconds, including loading the model, which
every request does afresh since nginx stops it afterwards (see "What njs
answers"). The diffusion model, its text encoder and the VAE sit in VRAM
together, about 11GB of weights, with room left for decoding.

`GGML_VK_MAX_NODES_PER_SUBMIT` in `localai.env` hands Vulkan work to the GPU in
small pieces. A GPU job that runs past the amdgpu driver's timeout makes the
kernel reset the whole card, taking every other GPU client's VRAM with it, and
a diffusion step is heavy enough to risk it. The speech backends are no slower
for it.

Models ranked above it on the open-weights arenas do not suit this card.
FLUX.2 [dev] is 32B. Qwen-Image-2.1 fits, but held in VRAM it peaks within a
gigabyte of the card's limit and its steps have hit the driver timeout; streamed
from system memory instead it is stable but takes three minutes an image and
pins 16GB of RAM.

The backend comes from the gallery like the speech ones:

```bash
podman exec localai /local-ai backends install localai@stablediffusion-ggml
```

The three weights files go in `services/localai/models/z-image-turbo/`:

| File | From |
|---|---|
| `z_image_turbo-Q8_0.gguf` | [leejet/Z-Image-Turbo-GGUF](https://huggingface.co/leejet/Z-Image-Turbo-GGUF) |
| `Qwen3-4B-Instruct-2507-Q8_0.gguf` | [unsloth/Qwen3-4B-Instruct-2507-GGUF](https://huggingface.co/unsloth/Qwen3-4B-Instruct-2507-GGUF) |
| `ae.safetensors` | [Comfy-Org/z_image_turbo](https://huggingface.co/Comfy-Org/z_image_turbo), `split_files/vae/` |

and `services/localai/models/z-image-turbo.yaml` ties them together:

```yaml
name: z-image-turbo
backend: stablediffusion-ggml
known_usecases:
    - image
step: 8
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

The model is distilled for eight steps at a CFG scale of 1, so a request's
`step` gains little above that. `size` is rounded up to a multiple of 32.

### Image editing

`flux2-klein-9b` edits an existing image by instruction: change the text on a
sign, recolour or remove an object, change the season or the style. The
request is the same `POST /v1/images/generations`, with the image as base64 in
`ref_images`, and `image.sh -i` does it from a shell:

```bash
./scripts/image.sh -i shop.png -o shop2.png 'Change the sign to read "CUKRÁSZDA"'
./scripts/image.sh -i room.png -o room2.png "Make the sofa dark blue"
```

Several `-i` images combine, which moves a person or an object from one picture
into another. The result takes the size of the first, so the scene goes first:

```bash
./scripts/image.sh -i street.png -i man.png -o out.png \
  "Put the man from the second image into the first, walking on the street"
```

Without `-s` the result keeps the size of the first `-i` image. FLUX.2 [klein]
9B is distilled to four steps and sits in VRAM whole at Q4, with Qwen3-8B as its
text encoder. The 4B variant is Apache-licensed but misspells edited text; the
9B one is under the FLUX Non-Commercial License. It generates from a prompt
alone as well, though `z-image-turbo` stays the default for that.

The weights go in `services/localai/models/flux2-klein/`:

| File | From |
|---|---|
| `flux-2-klein-9b-Q4_0.gguf` | [leejet/FLUX.2-klein-9B-GGUF](https://huggingface.co/leejet/FLUX.2-klein-9B-GGUF) |
| `Qwen3-8B-Q4_K_M.gguf` | [unsloth/Qwen3-8B-GGUF](https://huggingface.co/unsloth/Qwen3-8B-GGUF) |
| `flux2-vae.safetensors` | [Comfy-Org/flux2-dev](https://huggingface.co/Comfy-Org/flux2-dev), `split_files/vae/` |

and `services/localai/models/flux2-klein-9b.yaml`:

```yaml
name: flux2-klein-9b
backend: stablediffusion-ggml
known_usecases:
    - image
step: 4
cfg_scale: 1
parameters:
    model: flux2-klein/flux-2-klein-9b-Q4_0.gguf
options:
    - diffusion_model
    - llm_path:flux2-klein/Qwen3-8B-Q4_K_M.gguf
    - vae_path:flux2-klein/flux2-vae.safetensors
    - sampler:euler
    - diffusion_flash_attn:true
```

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

`skills/` holds skills for coding agents. Claude Code discovers skills in
`~/.claude/skills/`, Codex in `~/.agents/skills/`, and opencode in both:

```bash
./scripts/install-skills.sh      # symlinks skills/* into both, helpers onto PATH
```

Symlinks, not copies — `git pull` is the whole update procedure.

| Skill | What it does |
|-------|--------------|
| `gitea` | Manage the Gitea instance (repos, descriptions, PRs, issues, CI runs and logs, raw API) through `gitea-api`, a wrapper that reads the token from git's credential helper, passes it to curl over stdin so it never appears in `ps`, and scrubs it from all output. The agent never sees the credential. |
| `github` | GitHub through `github`, which runs gh in a container with its login in a podman volume, so nothing is installed and the token never reaches the agent. Read-only gh passes through; fork and push to the user's own fork are allowed, the latter only for commits carrying the GitHub noreply address. Nothing is published under the user's name: `github draft` prints a GitHub page with the PR or issue filled in, and the user reviews and submits it. |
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
Those live in `rules/` and are installed as a marked block in the files each
tool reads globally:

```bash
./scripts/install-agent-rules.sh     # --dry-run to preview, --remove to undo
```

It writes `~/.claude/CLAUDE.md` (Claude Code), `~/.config/opencode/AGENTS.md`
(opencode) and `~/.codex/AGENTS.md` (Codex), touching only the text between its
own markers, and refuses to run inside a flatpak sandbox where the opencode path
is redirected.

A rule reaches the local model reliably; a skill's description alone does not.
It reached for `scratch` only once the rule was in place, and it still writes
commit messages without opening `commits-and-comments` unless the skill is
named in the prompt.

---

## Driving the local models: opencode

[opencode](https://opencode.ai) is the terminal client used to point an agent
at the models this stack serves.

```bash
./scripts/install-opencode.sh    # config + API key + a safety check
```

Two things have to hold:

1. **The provider config** points at the gateway, `http://127.0.0.1:4000/v1`,
   through opencode's built-in OpenAI-compatible package. Tracked as
   `opencode/opencode.json` and symlinked into your opencode config directory;
   its `apiKey` names a file the installer writes next to the config. Each
   model declares its context limit and whether it takes images: for a model
   missing from its catalog opencode otherwise assumes 200k tokens and image
   input, and would let a conversation outgrow what ollama loaded. `model`
   makes the 128k gpt-oss the default for new sessions and for the hidden
   agent that titles them, and `provider.use` policies deny every provider
   but `ai-stack`, so opencode's built-in free cloud models never sit in the
   picker next to the local ones. To let a cloud account in, add an `allow`
   for its provider ID after the deny.
2. **An `external_directory` rule that denies `*`** must be the last word in
   `permissions`. opencode allows paths outside the project by default, so
   without it a local model can read `~/.git-credentials` and print your token
   — see [SECURITY.md](SECURITY.md). The installer verifies this rather than
   assuming it, and refuses to finish if it is missing.

Claude Code needs the same protection from its own side, which is a separate
settings file and so a separate step:

```bash
./scripts/install-credential-guard.sh    # add --dry-run to preview
```

Ollama's own docs require **64k+ context** for opencode. Each model carries its
context in its own parameters — 131072 tokens for opencode's
`gpt-oss:20b-ggml-128k`, 65536 for gemma4 (see "Where `gpt-oss:20b-ggml` comes
from") — and `opencode.json` declares the same limit for each.

Run the installer **on the host**, not inside a flatpak sandbox: there
`$XDG_CONFIG_HOME` is redirected and the config would land where opencode never
looks. The script detects this and stops rather than installing into the void.
### Finding the binary

Homebrew installs `opencode` where only an *interactive* profile looks, so a
login shell — which is what `flatpak-spawn --host` gives you — reports it as
missing. Call it by its full path from a script:

```bash
/home/linuxbrew/.linuxbrew/bin/opencode run -m ai-stack/gpt-oss:20b-ggml-128k "…"
```

Run it in the background rather than under `timeout` in the foreground, which
hangs it until the timeout fires.

opencode takes its project directory from `$PWD`, not from the directory it
was started in. `flatpak-spawn --host` hands the host its own `$PWD`, which is
`$HOME`, so opencode started that way treats the whole home directory as the
project and the `external_directory` rule never applies. `host-exec` passes the
caller's `$PWD` along; started any other way from a sandbox, `cd` in a host
shell first (`flatpak-spawn --host sh -c 'cd … && opencode …'`).

## Files

| File | Committed? | Notes |
|------|-----------|-------|
| `services/*/*.container` | ✅ | Quadlet templates (paths are placeholders). Adding one adds a service. |
| `services/*/*.env.example` | ✅ | Templates for the per-machine `<name>.env`. |
| `services/nginx/conf/nginx.conf` | ✅ | The front door: the key check, the refused paths, and the proxy settings the audio and streaming endpoints need. |
| `services/nginx/keys/` | ❌ gitignored | One API key per client, written by `scripts/api-key.sh`. The whole of the stack's access control. |
| `services/nginx/js/gateway.js` | ✅ | Builds `/v1/models` from both upstreams, the health check that covers all three services, and the eviction that gives image generation the GPU to itself. |
| `scripts/*.sh`, `scripts/bench.py` | ✅ | setup / uninstall / status / logs / tts / stt / image / vision / decide / bench / api-key, plus install-skills / install-opencode / install-credential-guard / install-agent-rules (`--help` or `-h` on most). |
| `skills/*/` | ✅ | Agent skills, symlinked into `~/.claude/skills/` by `install-skills.sh`. |
| `rules/*.md` | ✅ | Machine-wide agent rules, installed globally by `install-agent-rules.sh`. |
| `opencode/opencode.json` | ✅ | opencode provider config + the sandboxing rule. Symlinked into place by `install-opencode.sh`. |
| `.github/workflows/ci.yml`, `.yamllint` | ✅ | Lint CI + its config. |
| `renovate.json` | ✅ | Renovate config. The built-in `quadlet` manager finds the pinned images in `services/*/*.container`, the `dockerfile` manager a Containerfile's base image; a regex manager covers a tool version in a Containerfile `ARG` under a `# renovate:` comment. |
| `LICENSE`, `SECURITY.md` | ✅ | MIT license, security notes. |
| `ai-stack.code-workspace` | ✅ | Portable VS Code workspace — open it after cloning. |
| `services/*/*.env` | ❌ gitignored | Per-machine tuning. Not secret. |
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
- **`setup.sh` warns that AI-network uses another subnet** → the network was
  created by hand. Move it as shown under "Prerequisites".
- **Commands not found from inside a sandboxed shell** (e.g. a Flatpak'd
  editor terminal) → run `podman` / `systemctl` on the host, prefixing with
  the sandbox's host escape (e.g. `flatpak-spawn --host`).

---

## License

[MIT](LICENSE).
