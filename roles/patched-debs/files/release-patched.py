#!/usr/bin/python3
"""release-patched SOURCE [PPA-URI]

Puts the archive's build back for every installed binary package of SOURCE,
on all architectures: releases the hold and installs each package's newest
archive version, a downgrade where the patched build was newer. The PPA's
builds at PPA-URI are patched ones, so they do not count."""
import os
import subprocess
import sys

source = sys.argv[1]
ppa = sys.argv[2] if len(sys.argv) > 2 else None


def run(*args: str) -> str:
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


run("apt-get", "update", "-q")

packages: list[str] = []
for line in run("dpkg-query", "-W", "-f=${db:Status-Abbrev}|${binary:Package}|${source:Package}\n").splitlines():
    status, package, package_source = line.split("|")
    if status[1] == "i" and package_source == source:
        packages.append(package)

run("apt-mark", "unhold", *packages)

wanted: list[str] = []
for package in packages:
    lines = [line for line in run("apt-cache", "madison", package).splitlines()
             if not ppa or ppa not in line]
    if lines:
        wanted.append(f"{package}={lines[0].split('|')[1].strip()}")

subprocess.run(
    ["apt-get", "install", "-y", "-q", "--reinstall", "--allow-downgrades", *wanted],
    check=True,
    env=dict(os.environ, DEBIAN_FRONTEND="noninteractive"),
)
print("\n".join(wanted))
