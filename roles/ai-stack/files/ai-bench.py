#!/usr/bin/env python3
"""Measure an OpenAI-compatible chat endpoint.

Reports cold start, generation throughput, time to first token, prompt
processing and how large a prompt the server actually accepts — the numbers
that decide whether a settings change was worth anything.

Works against anything speaking /v1/chat/completions, so the same run can be
pointed at either server in this stack, or at a container started by hand with
different settings.
"""

import argparse
import json
import statistics
import sys
import time
import urllib.error
import urllib.request
from typing import Any

GEN_PROMPT = "Explain what a container image layer is, in about 120 words."
FILLER = "The quick brown fox jumps over the lazy dog. "


def call(base: str, model: str, prompt: str, max_tokens: int, stream: bool = False,
         timeout: int = 1800, key: str | None = None) -> tuple[float, dict[str, Any], float | None]:
    """One chat completion. Returns (elapsed, usage, time-to-first-token)."""
    body: dict[str, Any] = {"model": model, "messages": [{"role": "user", "content": prompt}],
            "max_tokens": max_tokens, "stream": stream, "temperature": 0}
    headers = {"Content-Type": "application/json"}
    if key:
        headers["Authorization"] = f"Bearer {key}"
    req = urllib.request.Request(base.rstrip("/") + "/v1/chat/completions",
                                 data=json.dumps(body).encode(), headers=headers)
    start = time.time()
    resp = urllib.request.urlopen(req, timeout=timeout)

    if not stream:
        return time.time() - start, json.loads(resp.read()).get("usage", {}), None

    ttft: float | None = None
    for raw in resp:
        line = raw.decode().strip()
        if not line.startswith("data:") or line.endswith("[DONE]"):
            continue
        try:
            delta: dict[str, Any] = json.loads(line[5:])["choices"][0].get("delta", {})
        except (ValueError, KeyError, IndexError):
            continue
        # A reasoning model emits its thinking first; that token still counts
        # as the moment the user stops waiting.
        if ttft is None and (delta.get("content") or delta.get("reasoning")):
            ttft = time.time() - start
    return time.time() - start, {}, ttft


def generation(args: argparse.Namespace) -> None:
    rates: list[float] = []
    for _ in range(args.runs):
        elapsed, usage, _ = call(args.url, args.model, GEN_PROMPT, 250, key=args.key)
        rates.append(usage.get("completion_tokens", 0) / elapsed)
    rates.sort()
    print(f"  generation      {statistics.median(rates):6.1f} tok/s"
          f"   (min {rates[0]:.1f}, max {rates[-1]:.1f}, {args.runs} runs)")


def first_token(args: argparse.Namespace) -> None:
    times = [t for t in (call(args.url, args.model, "Count from one to twenty.",
                              200, stream=True, key=args.key)[2]
                         for _ in range(args.runs)) if t]
    if times:
        print(f"  first token     {statistics.median(times):6.2f} s")


def prompt_processing(args: argparse.Namespace) -> None:
    # Roughly 13k tokens: long enough to measure prefill, short enough that a
    # small default context still accepts it.
    prompt = FILLER * 1200 + "\n\nReply with one word."
    elapsed, usage, _ = call(args.url, args.model, prompt, 8, key=args.key)
    tokens: int = usage.get("prompt_tokens", 0)
    print(f"  prompt intake   {tokens/elapsed:6.0f} tok/s   ({tokens} tokens in {elapsed:.2f} s)")


def long_context(args: argparse.Namespace) -> None:
    prompt = FILLER * (args.context // 11) + "\n\nReply with one word."
    try:
        elapsed, usage, _ = call(args.url, args.model, prompt, 8, key=args.key)
    except urllib.error.HTTPError as exc:
        body = exc.read()[:200].decode(errors="replace")
        print(f"  long context    REFUSED HTTP {exc.code}: {body}")
        return
    print(f"  long context    {usage.get('prompt_tokens')} tokens accepted in {elapsed:.1f} s")


def main() -> None:
    ap = argparse.ArgumentParser(
        description="Measure an OpenAI-compatible chat endpoint.",
        epilog="Examples:\n"
               "  ai-bench --key \"$KEY\" http://127.0.0.1:4000 gpt-oss:20b-ggml\n"
               "  ai-bench -g -n 10 http://127.0.0.1:4000 gpt-oss:20b-ggml\n"
               "  ai-bench -l --context 46000 http://127.0.0.1:4000 gpt-oss:20b-ggml",
        formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("url", help="base URL, e.g. http://127.0.0.1:4000")
    ap.add_argument("model", help="model name as the server lists it")
    ap.add_argument("-n", "--runs", type=int, default=5, help="runs per measurement (default 5)")
    ap.add_argument("--context", type=int, default=46000,
                    help="prompt size for the long-context check (default 46000)")
    ap.add_argument("-g", "--generation", action="store_true", help="generation throughput only")
    ap.add_argument("-l", "--long", action="store_true", help="long-context check only")
    ap.add_argument("--key", help="bearer token, if the server wants one")
    args = ap.parse_args()

    only = args.generation or args.long
    print(f"=== {args.model} @ {args.url} ===")

    try:
        if args.generation or not only:
            if not only:
                # The first call pays for loading the model; report it, then
                # let the later measurements run warm.
                elapsed, _, _ = call(args.url, args.model, "Say OK", 16, key=args.key)
                print(f"  cold start      {elapsed:6.2f} s   (first request after startup)")
            generation(args)
        if not only:
            first_token(args)
            prompt_processing(args)
        if args.long or not only:
            long_context(args)
    except urllib.error.URLError as exc:
        sys.exit(f"cannot reach {args.url}: {exc}")


if __name__ == "__main__":
    main()
