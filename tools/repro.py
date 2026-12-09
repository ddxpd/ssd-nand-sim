"""Export a self-contained replay ZIP from a completed SSD capture.

Customer simulator integration only needs the optional SV monitor. Invoke this
standard-library-only exporter in a post-simulation hook, using the SAME model
source release that was compiled for capture. No customer source is included.
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import json
from pathlib import Path
import shutil
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]
INPUTS = [("clk", 1), ("rst_n", 1), ("init_start", 1), ("wr_valid", 1),
          ("wr_addr", 32), ("wr_data", 32), ("wr_rsp_ready", 1),
          ("rd_valid", 1), ("rd_addr", 32), ("rd_rsp_ready", 1)]
OUTPUTS = [("init_ready", 1), ("init_busy", 1), ("init_done", 1), ("init_error", 1),
           ("init_error_code", 3), ("init_error_addr", 32), ("device_ready", 1),
           ("io_busy", 1), ("cfg_channel_count", 32), ("cfg_timeout_cycles", 32),
           ("cfg_feature_mask", 32), ("wr_ready", 1), ("wr_rsp_valid", 1),
           ("wr_error", 3), ("rd_ready", 1), ("rd_rsp_valid", 1),
           ("rd_data", 32), ("rd_error", 3)]


def source_files(root: Path) -> list[Path]:
    return sorted((root / "rtl").glob("*.sv")) + [root / "tests/tb_ssd_replay.sv"]


def source_id(root: Path = ROOT) -> str:
    digest = hashlib.sha256()
    for path in source_files(root):
        digest.update(path.relative_to(root).as_posix().encode() + b"\0")
        # Normalize line endings so Windows/Linux checkouts have the same ID.
        digest.update(path.read_text(encoding="utf-8").replace("\r\n", "\n").encode())
    return digest.hexdigest()


def decode(bits: str, fields: list[tuple[str, int]]) -> dict[str, str]:
    result = {}
    offset = 0
    for name, width in fields:
        value = bits[offset:offset + width]
        result[name] = (f"{int(value, 2):0{(width + 3)//4}x}"
                        if set(value) <= {"0", "1"} else value)
        offset += width
    return result


def read_trace(path: Path) -> dict:
    events: dict[int, dict] = {}
    config, nand = {}, {}
    params = model = end = None
    cycle = 0
    lines = path.read_text(encoding="ascii").splitlines()
    if not lines or lines[0] != "SSD_TRACE 1":
        raise ValueError("Unsupported trace header")
    for line in lines[1:]:
        parts = line.split()
        kind = parts[0]
        if end is not None:
            raise ValueError("Unexpected data after END")
        if kind == "MODEL":
            model = parts[1]
        elif kind == "PARAM":
            params = dict(zip(("max_channels", "words_per_channel", "read_latency",
                               "write_latency", "base_addr", "preloaded"),
                              [int(x, 16 if i == 4 else 10)
                               for i, x in enumerate(parts[1:])]))
        elif kind in ("CFG", "NAND"):
            (config if kind == "CFG" else nand)[int(parts[1])] = parts[2]
        elif kind in ("E", "O"):
            timestamp = int(parts[1])
            event = events.setdefault(timestamp, {})
            bits = parts[-1].lower()
            if len(bits) != (103 if kind == "E" else 179) or not set(bits) <= set("01xz"):
                raise ValueError("Invalid trace vector")
            if kind == "O":
                cycle += 1
                if int(parts[2]) != cycle or "O" in event:
                    raise ValueError("Non-contiguous cycles / multiple rising edges in one ps")
            event[kind] = bits
        elif kind == "END":
            end = int(parts[1])
            if int(parts[2]) != cycle:
                raise ValueError("END cycle count mismatch")
        else:
            raise ValueError(f"Unknown trace record: {kind}")
    if end is None:
        raise ValueError("Incomplete capture: END missing (simulation killed or file truncated)")
    if not params or not model or not cycle or 0 not in events or "E" not in events[0]:
        raise ValueError("Missing trace metadata / time-zero stimulus / output checks")
    if set(config) != set(range(4)) or set(nand) != set(range(params["max_channels"] * params["words_per_channel"])):
        raise ValueError("Incomplete initial memory snapshot")
    if end < max(events):
        raise ValueError("END precedes trace events")
    # Reject stimulus scheduling races instead of silently producing a replay
    # that depends on simulator active-region ordering.
    previous = None
    reset_seen = False
    for timestamp, event in sorted(events.items()):
        current = event.get("E", previous)
        if "O" in event:
            if current[0] != "1" or (previous is not None and previous[0] != "0"):
                raise ValueError("Clock must have distinct 0->1 edges at 1 ps resolution")
            if previous is not None and previous[1:] != current[1:]:
                raise ValueError(f"Host input changes on rising clock edge at {timestamp} ps; "
                                 "drive inputs away from sampling edges for deterministic replay")
            reset_seen |= current[1] == "0"
        previous = current
    if not reset_seen:
        raise ValueError("Capture requires reset low at a rising clock edge")
    return dict(events=events, config=config, nand=nand, params=params,
                model=model, end=end, cycles=cycle)


def export(trace: Path, dest: Path, root: Path = ROOT,
           allow_unversioned: bool = False) -> Path:
    capture = read_trace(trace)
    identity = source_id(root)
    verified = capture["model"] == identity
    if not verified and not (allow_unversioned and capture["model"] == "unversioned"):
        raise ValueError("Capture MODEL differs from source SHA256; use the captured model release. "
                         "Unversioned captures require --allow-unversioned.")
    archive = dest.with_suffix(".zip")
    if dest.exists() or archive.exists():
        raise ValueError(f"Refusing to overwrite existing package directory: {dest}")
    dest.mkdir(parents=True)
    shutil.copy2(trace, dest / "capture.trace")
    for name, key in (("config.hex", "config"), ("nand_initial.hex", "nand")):
        (dest / name).write_text("\n".join(capture[key][i] for i in sorted(capture[key])) + "\n", encoding="ascii")
    for path in source_files(root):
        target = dest / path.relative_to(root)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, target)
    shutil.copy2(root / "tools/replay_package.py", dest / "replay.py")
    current = None
    previous = 0
    rows = []
    with (dest / "stimulus.txt").open("w", encoding="ascii") as output:
        for timestamp, event in sorted(capture["events"].items()):
            current = event.get("E", current)
            expected = event.get("O", "0" * 179)
            output.write(f"{timestamp - previous} {current} {int('O' in event)} {expected}\n")
            previous = timestamp
            if "O" in event:
                rows.append(dict(time_ps=timestamp, cycle=len(rows) + 1,
                                 **decode(current, INPUTS), **decode(expected, OUTPUTS)))
        if capture["end"] > previous:
            output.write(f"{capture['end'] - previous} {current} 0 {'0' * 179}\n")
    with (dest / "cycles.csv").open("w", newline="", encoding="ascii") as output:
        writer = csv.DictWriter(output, fieldnames=list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)
    transactions = []
    for row in rows:
        if row["rst_n"] != "1":
            continue
        for valid, ready, kind, fields in (
            ("init_start", "init_ready", "INIT", []),
            ("wr_valid", "wr_ready", "WRITE", ["wr_addr", "wr_data"]),
            ("rd_valid", "rd_ready", "READ", ["rd_addr"]),
            ("wr_rsp_valid", "wr_rsp_ready", "WRITE_RSP", ["wr_error"]),
            ("rd_rsp_valid", "rd_rsp_ready", "READ_RSP", ["rd_data", "rd_error"]),
        ):
            if row[valid] == row[ready] == "1":
                transactions.append({"cycle": row["cycle"], "time_ps": row["time_ps"],
                                     "type": kind, **{f: row[f] for f in fields}})
    (dest / "transactions.json").write_text(json.dumps(transactions, indent=2) + "\n")
    params = capture["params"]
    flags = [f"-Ptb_ssd_replay.{name}={params[key]}" for name, key in (
        ("MAX_CHANNELS", "max_channels"), ("WORDS_PER_CHANNEL", "words_per_channel"),
        ("READ_LATENCY", "read_latency"), ("WRITE_LATENCY", "write_latency"),
        ("BASE_ADDR", "base_addr"))]
    flags.append('-Ptb_ssd_replay.NAND_FILE="' + ("nand_initial.hex" if params["preloaded"] else "") + '"')
    (dest / "replay_options.json").write_text(json.dumps(flags, indent=2) + "\n")
    (dest / "files.f").write_text("\n".join(p.relative_to(root).as_posix() for p in source_files(root)) + "\n")
    (dest / "README.txt").write_text(
        "SSD standalone reproduction package\n\n"
        "Run: python replay.py (requires Icarus Verilog iverilog/vvp on PATH).\n"
        "The runner verifies SHA256 checksums, compiles, compares every sampled\n"
        "output bit after the first sampled reset, including X/Z, and writes\n"
        "replay.log / replay.vcd. Time-zero reset scheduling is not compared.\n"
        "For other simulators: compile files.f as SystemVerilog, use\n"
        "tb_ssd_replay as top, translate parameters from manifest.json,\n"
        "and run in this directory with 1 ps precision. No customer RTL needed.\n"
        "Input bits and output bits are documented in manifest.json.\n"
        "cycles.csv includes backpressure; transactions.json lists handshakes.\n"
        "END means the capture closed, not that the customer test passed.\n"
        "A timestamp groups simultaneous changes; drive inputs away from rising\n"
        "edges and avoid zero-time pulses. Monitor must start at time zero.\n",
        encoding="utf-8")
    manifest = dict(format_version=1, source_sha256=identity,
                    source_identity_verified=verified, time_unit="ps",
                    capture_closed=True, cycles=capture["cycles"], end_ps=capture["end"],
                    parameters=params, input_bits_msb_first=INPUTS,
                    output_bits_msb_first=OUTPUTS)
    manifest["files_sha256"] = {
        p.relative_to(dest).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
        for p in sorted(dest.rglob("*")) if p.is_file()
    }
    (dest / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as output:
        for path in sorted(dest.rglob("*")):
            if path.is_file():
                output.write(path, path.relative_to(dest).as_posix())
    return archive


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace", nargs="?", type=Path)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--source-id", action="store_true")
    parser.add_argument("--allow-unversioned", action="store_true")
    args = parser.parse_args()
    if args.source_id:
        print(source_id())
    elif args.trace and args.out:
        print(export(args.trace.resolve(), args.out.resolve(), allow_unversioned=args.allow_unversioned))
    else:
        parser.error("Specify trace --out directory, or --source-id")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError) as exc:
        sys.exit(f"ERROR: {exc}")
