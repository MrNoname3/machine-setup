#!/usr/bin/env python3
"""Write an .srt subtitle for a video or audio file with the speech service.

Long media goes to Whisper in chunks of a minute or two, cut at silences, so a
request never runs into the server's timeout and a mistake stays local. A
chunk that falls into Whisper's repetition loop (one line over and over, or a
long stretch swallowed by a few segments) is split at its middle silence and
transcribed again. Sound-effect tags, music notes, back-to-back repeats and
the filler Whisper invents over end credits are dropped.

Needs ffmpeg and ffprobe.
"""

import argparse
import collections
import itertools
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from typing import Any

Segment = dict[str, Any]
CREDITS_FILLER = {"you", "Thank you.", "Thanks for watching!"}


def api_key() -> str | None:
    """AI_STACK_API_KEY, else the 'cli' key from ai-key next to this command."""
    if os.environ.get("AI_STACK_API_KEY"):
        return os.environ["AI_STACK_API_KEY"]
    key_cmd = os.path.join(os.path.dirname(os.path.realpath(__file__)), "ai-key")
    if not os.access(key_cmd, os.X_OK):
        key_cmd = shutil.which("ai-key") or ""
    if not key_cmd:
        return None
    r = subprocess.run([key_cmd, "cli"], capture_output=True, text=True)
    return r.stdout.strip() or None


def silences(wav: str) -> list[tuple[float, float]]:
    """The silences ffmpeg finds, as (start, end) in seconds."""
    err = subprocess.run(["ffmpeg", "-nostdin", "-i", wav, "-af", "silencedetect=n=-35dB:d=0.4",
                          "-f", "null", "-"], capture_output=True, text=True).stderr
    starts = re.findall(r"silence_start: ([\d.]+)", err)
    ends = re.findall(r"silence_end: ([\d.]+)", err)
    return [(float(a), float(b)) for a, b in zip(starts, ends, strict=False)]


def chunk_edges(mids: list[float], duration: float) -> list[float]:
    """Cut at the first silence a minute past the last cut; hard-cut a two-minute stretch without one."""
    cuts = [0.0]
    for m in [*mids, duration]:
        while m - cuts[-1] > 120:
            cuts.append(cuts[-1] + 90)
        if m - cuts[-1] >= 60 and m < duration:
            cuts.append(m)
    return [*cuts, duration]


class Transcriber:
    def __init__(self, args: argparse.Namespace, wav: str, quiet: list[tuple[float, float]], tmp: str,
                 key: str | None):
        self.args, self.wav, self.quiet, self.tmp, self.key = args, wav, quiet, tmp, key
        self.mids = [(a + b) / 2 for a, b in quiet]

    def silent(self, a: float, b: float) -> bool:
        """Whether ffmpeg heard silence over most of a..b."""
        return sum(max(0.0, min(b, e) - max(a, s)) for s, e in self.quiet) > 0.6 * (b - a)

    def whisper(self, a: float, b: float) -> list[Segment]:
        clip = os.path.join(self.tmp, "chunk.ogg")
        subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-ss", str(a), "-to", str(b), "-i", self.wav,
                        "-c:a", "libopus", "-b:a", "32k", clip], check=True)
        cmd = ["curl", "-sS", "--fail-with-body", "--max-time", "1200", "-F", f"file=@{clip}",
               "-F", f"model={self.args.model}", "-F", "response_format=verbose_json"]
        if self.args.lang:
            cmd += ["-F", f"language={self.args.lang}"]
        if self.key:
            cmd += ["-H", f"Authorization: Bearer {self.key}"]
        r = subprocess.run([*cmd, self.args.url.rstrip("/") + "/audio/transcriptions"],
                           capture_output=True, text=True)
        if r.returncode != 0:
            sys.exit(f"ai-subtitle: {a:.0f}-{b:.0f}s: {r.stderr.strip()} {r.stdout[:200]}"
                     " (is the service running? ai-status)")
        # Whisper fills a chunk's trailing silence with invented text ("Thank you."); a segment
        # that lies mostly in a measured silence, or starts at the very end, is that
        segs = [{"start": round(s["start"] + a, 2), "end": round(min(s["end"] + a, b), 2), "text": s["text"].strip()}
                for s in json.loads(r.stdout).get("segments", []) if s["start"] + a < b - 0.05]
        return [s for s in segs if not self.silent(s["start"], s["end"])]

    @staticmethod
    def looped(segs: list[Segment], a: float, b: float) -> bool:
        top = collections.Counter(s["text"] for s in segs if len(s["text"]) > 3).most_common(1)
        return bool(top and top[0][1] >= 3) or (b - a > 30 and len(segs) < (b - a) / 15)

    def run(self, a: float, b: float) -> list[Segment]:
        segs = self.whisper(a, b)
        if b - a < 16 or not self.looped(segs, a, b):
            return segs
        mid = min((m for m in self.mids if a + 6 < m < b - 6), key=lambda m: abs(m - (a + b) / 2),
                  default=(a + b) / 2)
        return [*self.run(a, mid), *self.run(mid, b)]


def clean(segs: list[Segment]) -> list[tuple[float, float, str]]:
    out: list[tuple[float, float, str]] = []
    for s in segs:
        text = re.sub(r"\*[^*]*\*|\[[^\]]*\]|♪", "", s["text"]).strip()
        if not any(ch.isalpha() for ch in text) or (out and text == out[-1][2]):
            continue
        out.append((s["start"], s["end"], text))
    while out and out[-1][2] in CREDITS_FILLER:
        out.pop()
    return out


def srt_time(x: float) -> str:
    ms = round(x * 1000)
    return f"{ms // 3600000:02d}:{ms // 60000 % 60:02d}:{ms // 1000 % 60:02d},{ms % 1000:03d}"


def subtitle(args: argparse.Namespace, media: str, key: str | None) -> None:
    stem = os.path.splitext(media)[0]
    out = args.output or (f"{stem}.{args.lang}.srt" if args.lang else f"{stem}.srt")
    if os.path.exists(out) and not args.force:
        print(f"ai-subtitle: {out} exists, skipped (-f overwrites)", file=sys.stderr)
        return
    with tempfile.TemporaryDirectory(prefix="ai-subtitle-") as tmp:
        wav = os.path.join(tmp, "audio.wav")
        subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", media, "-vn", "-ac", "1", "-ar", "16000", wav],
                       check=True)
        duration = float(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration",
                                         "-of", "csv=p=0", wav], capture_output=True, text=True, check=True).stdout)
        tx = Transcriber(args, wav, silences(wav), tmp, key)
        segs: list[Segment] = []
        edges = chunk_edges(tx.mids, duration)
        for a, b in itertools.pairwise(edges):
            segs += tx.run(a, b)
            print(f"{os.path.basename(media)}: {b:7.1f}/{duration:.1f}s, {len(segs)} segments",
                  file=sys.stderr, flush=True)
    if args.json:
        with open(stem + ".whisper.json", "w", encoding="utf-8") as f:
            json.dump({"segments": segs}, f, ensure_ascii=False)
    lines = clean(segs)
    with open(out + ".tmp", "w", encoding="utf-8") as f:
        for i, (a, b, text) in enumerate(lines, 1):
            f.write(f"{i}\n{srt_time(a)} --> {srt_time(b)}\n{text}\n\n")
    os.replace(out + ".tmp", out)
    print(f"{out}: {len(lines)} lines", file=sys.stderr)


def main() -> None:
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="examples:\n  ai-subtitle -g en 'Episode 01.mkv'      # writes 'Episode 01.en.srt'\n"
               "  ai-subtitle -g en season1/*.mkv         # skips the ones already done")
    ap.add_argument("media", nargs="+", help="video or audio files")
    ap.add_argument("-g", dest="lang", help="language, e.g. 'en'; also names the output FILE.LANG.srt "
                    "(default: the model detects it, output FILE.srt)")
    ap.add_argument("-o", dest="output", help="output path (only with a single input)")
    ap.add_argument("-m", dest="model", default=os.environ.get("STT_MODEL", "whisper-large-q5_0"),
                    help="model (default: $STT_MODEL, else %(default)s)")
    ap.add_argument("-u", dest="url", default=os.environ.get("STT_URL", "http://127.0.0.1:4000/v1"),
                    help="API base URL (default: $STT_URL, else %(default)s)")
    ap.add_argument("-f", dest="force", action="store_true", help="overwrite an existing .srt")
    ap.add_argument("-j", dest="json", action="store_true",
                    help="also keep Whisper's raw segments as FILE.whisper.json")
    args = ap.parse_args()
    if args.output and len(args.media) > 1:
        ap.error("-o takes a single input")
    for tool in ("ffmpeg", "ffprobe", "curl"):
        if not shutil.which(tool):
            sys.exit(f"ai-subtitle: '{tool}' not found in PATH")
    key = api_key()
    for media in args.media:
        subtitle(args, media, key)


if __name__ == "__main__":
    main()
