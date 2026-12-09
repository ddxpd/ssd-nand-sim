"""Standalone package replay entry point. Python standard library only."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys


def main():
    root = Path(__file__).resolve().parent
    manifest = json.loads((root / "manifest.json").read_text())
    for name, expected in manifest["files_sha256"].items():
        path = (root / name).resolve()
        if not path.is_relative_to(root) or hashlib.sha256(path.read_bytes()).hexdigest() != expected:
            raise RuntimeError(f"Checksum mismatch: {name}")
    flags = json.loads((root / "replay_options.json").read_text())
    commands = [
        ["iverilog", "-g2012", "-Wall", "-s", "tb_ssd_replay", "-o", "replay.vvp",
         *flags, "-f", "files.f"],
        ["vvp", "replay.vvp"],
    ]
    with (root / "replay.log").open("w", encoding="utf-8") as log:
        for command in commands:
            result = subprocess.run(command, cwd=root, capture_output=True, text=True, timeout=120)
            log.write(result.stdout + result.stderr)
            print(result.stdout + result.stderr, end="")
            if result.returncode:
                raise RuntimeError(f"Replay failed (exit {result.returncode}); see replay.log")


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, subprocess.TimeoutExpired) as exc:
        sys.exit(f"ERROR: {exc}")
