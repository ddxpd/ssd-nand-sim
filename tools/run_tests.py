"""Compile and run the self-checking AHB simulations with Icarus Verilog.

Run from any directory: python tools/run_tests.py
Requires iverilog and vvp on PATH (or the explicit command-line paths below).
"""
from __future__ import annotations

import argparse
import re
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "build" / "sim"
RTL = [
    "rtl/config_rom.sv",
    "rtl/ahb_lite_master.sv",
    "rtl/fw_init_controller.sv",
    "rtl/fw_ahb_init.sv",
    "rtl/ssd_config_regs.sv",
    "rtl/ssd_controller.sv",
    "rtl/nand_storage_model.sv",
    "rtl/ssd_trace_monitor.sv",
    "rtl/ssd_sim_top.sv",
]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--iverilog", default="iverilog")
    parser.add_argument("--vvp", default="vvp")
    parser.add_argument("--waves", action="store_true", help="Export one VCD waveform per scenario")
    parser.add_argument("--read-only-20", action="store_true", help="Run only the 20-word HEX read demo")
    args = parser.parse_args()
    for tool in (args.iverilog, args.vvp):
        if shutil.which(tool) is None:
            parser.error(f"Cannot find {tool}. Install Icarus Verilog or provide its path.")
    BUILD.mkdir(parents=True, exist_ok=True)
    runs = 0
    log_parts: list[str] = []

    def execute(command: list[str], label: str, simulation: bool = False,
                expected_failure: str | None = None) -> None:
        result = subprocess.run(
            command, cwd=ROOT, text=True, encoding="utf-8", errors="replace",
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60,
        )
        log_parts.append(f"[{label}]\n{result.stdout}")
        (BUILD / "results.log").write_text("\n".join(log_parts), encoding="utf-8")
        if expected_failure is not None:
            if result.returncode != 0 and expected_failure in result.stdout:
                print(f"PASS {label} (expected failure)")
                return
            raise RuntimeError(f"{label} did not fail with the expected diagnostic")
        if result.returncode or (simulation and "PASS " not in result.stdout):
            print(result.stdout, end="")
            raise RuntimeError(f"{label} failed (exit {result.returncode})")
        if simulation:
            print(f"PASS {label}")

    def compile_tb(name: str, top: str, params: dict[str, str] | None = None) -> Path:
        output = BUILD / f"{name}.vvp"
        command = [args.iverilog, "-g2012", "-Wall", "-s", top, "-o", str(output)]
        for key, value in (params or {}).items():
            command.append(f"-P{top}.{key}={value}")
        execute(command + RTL + ["tests/ahb_test_slave.sv", f"tests/{top}.sv"],
                f"compile {name}")
        return output

    def simulate(name: str, binary: Path, *plusargs: str) -> None:
        nonlocal runs
        wave_args = []
        if args.waves:
            wave_name = re.sub(r"[^A-Za-z0-9_-]+", "_", name)
            wave_args = [f"+vcd=build/sim/{wave_name}.vcd"]
        execute([args.vvp, str(binary), *plusargs, *wave_args], name, simulation=True)
        runs += 1

    if args.read_only_20:
        demo = compile_tb("nand_read20", "tb_nand_read20")
        simulate("NAND_read_only_20", demo)
        print(f"Read-only demo passed. Log: {BUILD / 'results.log'}")
        return 0

    master = compile_tb("master", "tb_ahb_lite_master")
    simulate("master protocol and read/write regression", master)
    fw = compile_tb("fw", "tb_fw_ahb_init")
    for waits in (0, 1, 5, 17):
        simulate(f"initialization with {waits} waits and restart", fw, f"+wait={waits}")
    simulate("held start does not repeat initialization", fw, "+hold_start=1", "+wait=3")
    for index in range(3):
        simulate(f"AHB error at write {index}, stop and recover", fw,
                 "+expect_error=3", f"+error_index={index}", "+wait=2", "+hold_start=1")

    fixtures = {
        "bad_version": "00000002\n00000004\n000003E8\n00000003\n",
        "zero_channels": "00000001\n00000000\n000003E8\n00000003\n",
        "too_many_channels": "00000001\n00000009\n000003E8\n00000003\n",
        "unsupported_feature": "00000001\n00000004\n000003E8\n00000004\n",
        "unknown_timeout": "00000001\n00000004\nxxxxxxxx\n00000003\n",
        "short_file": "00000001\n00000004\n000003E8\n",
    }
    for name, content in fixtures.items():
        fixture = BUILD / f"{name}.hex"
        fixture.write_text(content, encoding="ascii")
        binary = compile_tb(name, "tb_fw_ahb_init", {
            "INIT_FILE": f'"{fixture.relative_to(ROOT).as_posix()}"',
        })
        simulate(f"reject {name} before bus writes", binary, "+expect_error=1")

    unaligned = compile_tb("unaligned_map", "tb_fw_ahb_init", {
        "TIMEOUT_ADDR": "32'h40000005",
    })
    simulate("reject unaligned register map before bus writes", unaligned, "+expect_error=2")

    alternate = BUILD / "alternate.hex"
    alternate.write_text("00000001\n00000008\n000007D0\n00000001\n", encoding="ascii")
    remapped = compile_tb("remapped", "tb_fw_ahb_init", {
        "INIT_FILE": f'"{alternate.relative_to(ROOT).as_posix()}"',
        "CHANNEL_COUNT_ADDR": "32'h40000020",
        "TIMEOUT_ADDR": "32'h40000014",
        "FEATURE_MASK_ADDR": "32'h40000030",
    })
    simulate("alternate HEX and non-contiguous register addresses", remapped,
             "+channels=8", "+timeout=2000", "+features=1", "+wait=4")

    regs = compile_tb("ssd_regs", "tb_ssd_config_regs")
    simulate("SSD actual AHB registers and error responses", regs)
    ssd = compile_tb("ssd", "tb_ssd_sim_top")
    simulate("SSD full initialization write read reset and arbitration", ssd)
    simulate("SSD held init_start across host IO", ssd, "+hold_start=1")
    ssd_cases = [
        ("read_only", 4, 1000, 1),
        ("write_only", 4, 1000, 2),
        ("disabled", 4, 1000, 0),
        ("timeout_abort", 4, 1, 3),
        ("read_success_write_timeout", 4, 3, 3),
        ("write_deadline_abort", 4, 5, 3),
        ("write_deadline_success", 4, 6, 3),
        ("timeout_disabled", 4, 0, 3),
        ("one_channel", 1, 1000, 3),
        ("all_channels", 8, 1000, 3),
    ]
    for name, channels, timeout, features in ssd_cases:
        fixture = BUILD / f"ssd_{name}.hex"
        fixture.write_text(
            f"00000001\n{channels:08X}\n{timeout:08X}\n{features:08X}\n", encoding="ascii",
        )
        binary = compile_tb(f"ssd_{name}", "tb_ssd_sim_top", {
            "INIT_FILE": f'"{fixture.relative_to(ROOT).as_posix()}"',
        })
        simulate(f"SSD {name}", binary, f"+channels={channels}",
                 f"+timeout={timeout}", f"+features={features}")
    invalid_ssd = compile_tb("ssd_invalid", "tb_ssd_sim_top", {
        "INIT_FILE": '"build/sim/bad_version.hex"',
    })
    simulate("SSD invalid ROM blocks host IO", invalid_ssd, "+init_error=1")
    relocated_ssd = compile_tb("ssd_relocated", "tb_ssd_sim_top", {
        "BASE_ADDR": "32'h50001000",
        "READ_LATENCY": "1",
        "WRITE_LATENCY": "3",
    })
    simulate("SSD relocated AHB registers and custom NAND latency", relocated_ssd)
    preload = compile_tb("nand_preload", "tb_nand_preload")
    simulate("NAND preload read-only without host writes", preload)
    writable_preload = compile_tb("nand_preload_writable", "tb_nand_preload", {
        "CONFIG_FILE": '\"configs/customer_cfg.hex\"', "WRITABLE": "1",
    })
    simulate("NAND preload overwritten data survives reset", writable_preload)
    # Use a unique absent path to avoid relying on a stale local fixture.
    import uuid
    missing_path = f"build/sim/missing_{uuid.uuid4().hex}.hex"
    missing_preload = compile_tb("nand_preload_missing", "tb_nand_preload", {
        "NAND_INIT_FILE": f'"{missing_path}"',
    })
    execute([args.vvp, str(missing_preload)], "NAND missing preload file stops simulation",
            expected_failure="NAND_INIT_FILE cannot be opened:")
    runs += 1
    demo = compile_tb("nand_read20", "tb_nand_read20")
    simulate("NAND_read_only_20", demo)
    print(f"All {runs} simulation scenarios passed. Log: {BUILD / 'results.log'}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (RuntimeError, subprocess.TimeoutExpired) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        sys.exit(1)
