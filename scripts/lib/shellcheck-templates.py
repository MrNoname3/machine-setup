#!/usr/bin/env python3
"""Shellcheck the shell scripts the roles render from templates (*.sh.j2).

    scripts/lib/shellcheck-templates.py SHELLCHECK TEMPLATE...

Each template is rendered as Ansible renders it (trim_blocks, `quote`,
`ansible_managed`), with 1 for every variable (a word and a number alike): a loop runs once
over one placeholder item, and `is defined` is false. The rendered scripts are
then checked as they would be installed; gate_shellcheck in gate.sh runs this.
Managed by repo-template: changes here are overwritten by its next update.
"""
from __future__ import annotations

import os
import shlex
import subprocess
import sys
import tempfile
from collections.abc import Iterator
from typing import override

import jinja2


class Placeholder(jinja2.ChainableUndefined):
    """Any variable: reads as 1 (a word and a number), is true, and holds one item to loop over."""

    @override
    def __str__(self) -> str:
        return "1"

    @override
    def __bool__(self) -> bool:
        return True

    @override
    def __iter__(self) -> Iterator[jinja2.Undefined]:
        yield Placeholder()


def render(env: jinja2.Environment, path: str) -> str:
    with open(path, encoding="utf-8") as f:
        return env.from_string(f.read()).render(ansible_managed="Ansible managed")


def main() -> int:
    shellcheck, templates = os.path.abspath(sys.argv[1]), sys.argv[2:]
    env = jinja2.Environment(undefined=Placeholder, trim_blocks=True, keep_trailing_newline=True)
    env.filters["quote"] = lambda v: shlex.quote(str(v))
    with tempfile.TemporaryDirectory() as tmp:
        rendered: list[str] = []
        for path in templates:
            out = os.path.join(tmp, path.removesuffix(".j2"))
            os.makedirs(os.path.dirname(out), exist_ok=True)
            with open(out, "w", encoding="utf-8") as f:
                f.write(render(env, path))
            rendered.append(os.path.relpath(out, tmp))
        # Relative to the copy, shellcheck names each script by its template's path.
        status = subprocess.run([shellcheck, *rendered], cwd=tmp, check=False).returncode
    if status == 0:
        print(f"OK ({len(templates)} templates)")
    return status


if __name__ == "__main__":
    sys.exit(main())
