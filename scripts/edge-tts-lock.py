#!/usr/bin/env python3
"""Write voice/lib/edge-tts.lock: edge-tts and everything it needs, each at one
version, each file pinned by hash. pip refuses anything else.

Raise the pin when Microsoft's voice service refuses the current edge-tts:

    python3 scripts/edge-tts-lock.py edge-tts==7.4.2 > voice/lib/edge-tts.lock

(needs uv: https://docs.astral.sh/uv/) then bump the plugin version. Boxes take it with the next plugin upgrade.
Covers Python 3.10 to 3.14 on x86_64 and aarch64 Linux.
"""
import json
import re
import subprocess
import sys
import urllib.request
from concurrent.futures import ThreadPoolExecutor

PYS = ["3.10", "3.11", "3.12", "3.13", "3.14"]


def resolve(py):
    """What a real Python `py` needs. uv reads the "only below 3.11" conditions for
    `py`; pip --python-version reads them for the Python that runs it, and so left
    out async-timeout, which 3.10 (Ubuntu 22.04) needs (DIVE-11348)."""
    out = subprocess.run(
        ["uv", "pip", "compile", "--quiet", "--no-header", "--no-annotate", "--no-config",
         "--only-binary", ":all:", "--python-platform", "linux", "--python-version", py, "-"],
        input=sys.argv[1], text=True, check=True, stdout=subprocess.PIPE).stdout
    pins = dict(line.split("==") for line in out.split())
    assert pins, f"nothing resolved for Python {py}"
    return pins


def ours(name):
    """A wheel a 5dive box can install."""
    return name.endswith("-none-any.whl") or bool(
        re.search(r"-cp31[0-4]-(cp31[0-4]|abi3)-.*manylinux.*(x86_64|aarch64)\.whl$", name))


def hashes(pin):
    url = "https://pypi.org/pypi/{}/{}/json".format(*pin)
    with urllib.request.urlopen(url, timeout=30) as r:
        files = json.load(r)["urls"]
    got = sorted({f["digests"]["sha256"] for f in files if not f["yanked"] and ours(f["filename"])})
    assert got, f"no wheel for {pin}"
    return pin, got


def main():
    pins = {}
    with ThreadPoolExecutor(5) as ex:
        for py, found in zip(PYS, ex.map(resolve, PYS)):
            for pin in found.items():
                pins.setdefault(pin, []).append(py)
        locked = dict(ex.map(hashes, pins))
    print("# edge-tts and what it needs, by version and hash. Written by scripts/edge-tts-lock.py.")
    for pin, pys in sorted(pins.items()):
        i = PYS.index(pys[0])
        assert pys == PYS[i:i + len(pys)], (pin, pys)
        marks = []
        if pys[0] != PYS[0]:
            marks.append(f'python_version >= "{pys[0]}"')
        if pys[-1] != PYS[-1]:
            marks.append(f'python_version <= "{pys[-1]}"')
        print("{}=={}".format(*pin) + (" ; " + " and ".join(marks) if marks else "") + " \\")
        print(" \\\n".join(f"    --hash=sha256:{h}" for h in locked[pin]))


if __name__ == "__main__":
    main()
