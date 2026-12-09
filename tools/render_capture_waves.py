"""Render selected real VCD intervals to PNG (requires matplotlib)."""
from __future__ import annotations

import argparse
import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import Polygon

from vcd_wave import read_vcd

ROOT = Path(__file__).resolve().parents[1]


def plot(vcd: Path, output: Path, signals: list[str], start: float, end: float,
         title: str, subtitle: str):
    data, _ = read_vcd(vcd)
    fig, ax = plt.subplots(figsize=(18, .49 * len(signals) + 1.65), dpi=150)
    fig.patch.set_facecolor("#101724")
    ax.set_facecolor("#101724")
    green, cyan, gray = "#65dda0", "#65c9f5", "#63748c"
    for row, name in enumerate(signals):
        width, events = data[f"tb_ssd_capture.dut.{name}"]
        base = len(signals) - row - 1
        visible = [(start, "x" * width)]
        for t, value in events:
            if t <= start:
                visible[0] = (start, value)
            elif t < end:
                visible.append((t, value))
        visible.append((end, visible[-1][1]))
        ax.axhline(base - .15, color="#263246", linewidth=.6)
        if width == 1:
            xs = [t for t, _ in visible]
            ys = [base + (.65 if v == "1" else .12) if v in "01" else float("nan")
                  for _, v in visible]
            ax.step(xs, ys, where="post", color=green, linewidth=1.25)
            for (left, value), (right, _) in zip(visible, visible[1:]):
                if value in "xz":
                    ax.plot([left, right], [base + .38, base + .38],
                            color="#ffba68", linestyle="--", linewidth=1.5)
                    if (right - left) / (end - start) > .02:
                        ax.text((left + right) / 2, base + .6, value.upper(),
                                color="#ffba68", ha="center", fontsize=8)
        else:
            for (left, value), (right, _) in zip(visible, visible[1:]):
                if right <= left:
                    continue
                wedge = min((end - start) / 350, (right - left) / 3)
                poly = Polygon([(left, base + .38), (left + wedge, base + .1),
                                (right - wedge, base + .1), (right, base + .38),
                                (right - wedge, base + .66), (left + wedge, base + .66)],
                               closed=True, edgecolor=cyan, facecolor="#152e40", linewidth=.8)
                ax.add_patch(poly)
                label = (f"{int(value, 2):0{(width + 3)//4}X}"
                         if set(value) <= {"0", "1"} else "X" if "x" in value else "Z")
                if (right - left) / (end - start) > max(.017, len(label) * .006):
                    ax.text((left + right) / 2, base + .37, label, ha="center", va="center",
                            color="#c4ebff", fontsize=8, family="monospace", clip_on=True)
        ax.text(-.012, base + .38, name, transform=ax.get_yaxis_transform(),
                ha="right", va="center", color="#edf1fa", fontsize=10, family="monospace")
    ax.set_xlim(start, end)
    ax.set_ylim(-.3, len(signals) + .05)
    ax.set_yticks([])
    ax.tick_params(axis="x", colors="#c2ccdb", labelsize=10)
    ax.set_xlabel("Simulation time (ns)  |  bus values in hexadecimal", color="#c2ccdb", labelpad=10)
    ax.grid(axis="x", color=gray, alpha=.25, linewidth=.6)
    for spine in ax.spines.values():
        spine.set_visible(False)
    fig.suptitle(title, color="white", fontsize=17, x=.02, ha="left", y=.98)
    fig.text(.02, .925, subtitle, color="#b5c2d5", fontsize=10)
    fig.subplots_adjust(left=.17, right=.985, top=.87, bottom=.1)
    fig.savefig(output, facecolor=fig.get_facecolor())
    plt.close(fig)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", nargs="?", type=Path)
    args = parser.parse_args()
    build = args.directory or ROOT / (ROOT / "build/capture/latest.txt").read_text().strip()
    plots = build / "images"
    plots.mkdir(exist_ok=True)
    for mode in ("blank", "preloaded"):
        source = build / mode / "capture.vcd"
        plot(source, plots / f"{mode}_init.png",
             ["clk", "rst_n", "init_start", "init_busy", "htrans", "haddr", "hwdata",
              "hready", "cfg_channel_count", "cfg_timeout_cycles", "cfg_feature_mask", "init_done"],
             0, 280, f"{mode.upper()} NAND | FW initialization over internal AHB",
             "Actual simulation VCD. Three configuration writes; init_done releases the host interface.")
        transactions = json.loads((build / mode / "package/transactions.json").read_text())
        if mode == "blank":
            first_write = next(t["time_ps"] / 1000 for t in transactions if t["type"] == "WRITE")
            start, end = first_write - 30, first_write + 430
            signals = ["clk", "init_done", "wr_valid", "wr_ready", "wr_addr", "wr_data",
                       "nand_cmd_valid", "nand_cmd_write", "wr_rsp_valid", "wr_rsp_ready", "io_busy"]
            subtitle = "No preload. First 20 reads returned FFFFFFFF; these host writes populate NAND. Backpressure is recorded."
        else:
            start, end = 230, 700
            signals = ["clk", "init_done", "wr_valid", "nand_cmd_write", "rd_valid", "rd_ready",
                       "rd_addr", "rd_rsp_valid", "rd_rsp_ready", "rd_data", "io_busy"]
            subtitle = "HEX preload: 12345678, 89ABCDEF, 00000000, FFFFFFFF ... No host/media writes; response is held until ready."
        plot(source, plots / f"{mode}_io.png", signals, start, end,
             f"{mode.upper()} NAND | host IO and response backpressure", subtitle)
        _, end_time = read_vcd(source)
        plot(source, plots / f"{mode}_overview.png",
             ["rst_n", "init_start", "init_done", "wr_valid", "wr_rsp_valid", "rd_valid",
              "rd_rsp_valid", "nand_cmd_write", "io_busy"], 0, end_time,
             f"{mode.upper()} NAND | complete capture",
             "Includes initialization, 20-word workload, asynchronous reset, reinitialization and persistent-data readback.")
    print(f"Saved 6 waveform PNGs from actual VCD: {plots}")


if __name__ == "__main__":
    main()
