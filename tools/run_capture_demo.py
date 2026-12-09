"""Run both NAND modes, automatically package captures, and verify ZIP replay."""
from __future__ import annotations

from datetime import datetime
import json
from pathlib import Path
import subprocess
import sys
import zipfile

import repro
from run_tests import RTL, ROOT
from vcd_wave import read_vcd


def execute(command, cwd, log):
    result = subprocess.run(command, cwd=cwd, text=True, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, timeout=120)
    log.write_text(result.stdout, encoding="utf-8")
    if result.returncode:
        raise RuntimeError(f"Command failed: {command}\n{result.stdout}")
    return result.stdout


def main():
    build = ROOT / "build/capture" / datetime.now().strftime("%Y%m%d_%H%M%S_%f")
    build.mkdir(parents=True)
    identity = repro.source_id()
    summary = {"source_sha256": identity, "scenarios": {}}
    for mode in ("blank", "preloaded", "monitor_off"):
        work = build / mode
        work.mkdir()
        trace = work / "capture.trace"
        wave = work / "capture.vcd"
        flags = [f'-Ptb_ssd_capture.TRACE_FILE="{trace.relative_to(ROOT).as_posix()}"',
                 f'-Ptb_ssd_capture.TRACE_MODEL_ID="{identity}"']
        if mode == "preloaded":
            flags += ['-Ptb_ssd_capture.NAND_INIT_FILE="configs/nand_read20.hex"',
                      '-Ptb_ssd_capture.CONFIG_FILE="configs/customer_readonly.hex"']
        if mode == "monitor_off":
            flags += ["-Ptb_ssd_capture.TRACE_ENABLE=0"]
        execute(["iverilog", "-g2012", "-Wall", "-s", "tb_ssd_capture", "-o",
                 str(work / "capture.vvp"), *flags, *RTL, "tests/tb_ssd_capture.sv"],
                ROOT, work / "compile.log")
        output = execute(["vvp", str(work / "capture.vvp"), f"+vcd={wave.relative_to(ROOT).as_posix()}"],
                         ROOT, work / "simulation.log")
        if "PASS capture:" not in output:
            raise RuntimeError(output)
        print(mode + ": " + output.split("PASS capture:")[-1].strip(), flush=True)
        if mode == "monitor_off":
            if trace.exists():
                raise RuntimeError("Monitor disabled but created a trace")
            enabled, _ = read_vcd(build / "blank/capture.vcd")
            disabled, _ = read_vcd(wave)
            for signal, _ in repro.INPUTS + repro.OUTPUTS:
                name = "tb_ssd_capture.dut." + signal
                if enabled[name] != disabled[name]:
                    raise RuntimeError(f"Monitor changed interface behavior: {signal}")
            summary["monitor_off"] = "PASS: no trace; all interface VCD signals identical"
            continue
        archive = repro.export(trace, work / "package")
        # Replay in a fresh directory, with all input paths relative to package.
        standalone = work / "extracted_replay"
        with zipfile.ZipFile(archive) as source:
            source.extractall(standalone)
        result = execute([sys.executable, "replay.py"], standalone, work / "replay_check.log")
        if "PASS replay:" not in result:
            raise RuntimeError(result)
        print(mode + ": " + result.strip(), flush=True)
        # Truncation must never be advertised as a complete reproduction.
        truncated = work / "truncated.trace"
        truncated.write_text(trace.read_text().rsplit("END ", 1)[0])
        try:
            repro.read_trace(truncated)
        except ValueError as exc:
            if "END missing" not in str(exc):
                raise
        else:
            raise RuntimeError("Truncated capture incorrectly accepted")
        # Alter a sampled output: exercise the RTL mismatch detector directly.
        stimulus = standalone / "stimulus.txt"
        original = stimulus.read_text()
        lines = original.splitlines()
        for index, line in enumerate(lines):
            parts = line.split()
            if parts[2] == "1" and set(parts[3]) <= {"0", "1"}:
                parts[3] = ("1" if parts[3][0] == "0" else "0") + parts[3][1:]
                lines[index] = " ".join(parts)
                break
        stimulus.write_text("\n".join(lines) + "\n")
        tampered = subprocess.run([sys.executable, "replay.py"], cwd=standalone,
                                  capture_output=True, text=True, timeout=120)
        if tampered.returncode == 0 or "Checksum mismatch" not in tampered.stderr:
            raise RuntimeError("Checksum negative test failed")
        negative = subprocess.run(["vvp", "replay.vvp"], cwd=standalone,
                                  capture_output=True, text=True, timeout=120)
        (work / "mismatch_check.log").write_text(negative.stdout + negative.stderr)
        if negative.returncode == 0 or "REPLAY mismatch" not in negative.stdout:
            raise RuntimeError("Replay mismatch negative test failed")
        stimulus.write_text(original)
        # Restore successful replay waveform/log after the deliberate corruption.
        execute([sys.executable, "replay.py"], standalone, work / "replay_check.log")
        manifest = json.loads((work / "package/manifest.json").read_text())
        summary["scenarios"][mode] = {
            "cycles": manifest["cycles"], "archive": str(archive.relative_to(ROOT)),
            "wave": str(wave.relative_to(ROOT)), "replay": "PASS",
            "negative_checks": ["truncated capture rejected", "checksum mismatch rejected",
                                "output mismatch detected"],
        }
    # Reuse the broader interface TB to test arbitration, held requests,
    # errors, restart during IO and reset of pending writes under recording.
    stress = build / "stress"
    stress.mkdir()
    for case, extra in (("arbitration", []), ("held_init", ["+hold_start=1"]),
                        ("timeout", ["+timeout=1"])):
        work = stress / case
        work.mkdir()
        trace = work / "capture.trace"
        flags = ["-Ptb_ssd_sim_top.TRACE_ENABLE=1",
                 f'-Ptb_ssd_sim_top.TRACE_FILE="{trace.relative_to(ROOT).as_posix()}"',
                 f'-Ptb_ssd_sim_top.TRACE_MODEL_ID="{identity}"']
        if case == "timeout":
            config = work / "timeout.hex"
            config.write_text("00000001\n00000004\n00000001\n00000003\n")
            flags += [f'-Ptb_ssd_sim_top.INIT_FILE="{config.relative_to(ROOT).as_posix()}"']
        execute(["iverilog", "-g2012", "-s", "tb_ssd_sim_top", "-o", str(work / "capture.vvp"),
                 *flags, *RTL, "tests/tb_ssd_sim_top.sv"], ROOT, work / "compile.log")
        result = execute(["vvp", str(work / "capture.vvp"), *extra], ROOT, work / "simulation.log")
        if "PASS " not in result:
            raise RuntimeError(result)
        repro.export(trace, work / "package")
        result = execute([sys.executable, "replay.py"], work / "package", work / "replay_check.log")
        if "PASS replay:" not in result:
            raise RuntimeError(result)
        print(f"PASS monitor stress + replay: {case}", flush=True)
    summary["stress"] = ["arbitration", "held_init", "timeout"]
    (build / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    (ROOT / "build/capture/latest.txt").write_text(str(build.relative_to(ROOT)) + "\n")
    print(f"PASS both modes, standalone replay, negative checks, monitor off: {build}")


if __name__ == "__main__":
    main()
