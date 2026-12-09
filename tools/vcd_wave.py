"""Small VCD reader for scalar/vector waveform rendering and comparison."""
from pathlib import Path
import re


def read_vcd(path: Path):
    scopes, names, widths, changes = [], {}, {}, {}
    timestamp = 0
    header = True
    scale_ps = None
    scale_text = ""
    in_scale = False
    with path.open(encoding="utf-8") as source:
        for raw in source:
            line = raw.strip()
            if not line:
                continue
            if header:
                if "$timescale" in line:
                    in_scale = True
                if in_scale:
                    scale_text += " " + line
                    if "$end" in line:
                        in_scale = False
                        number, unit = re.search(r"(\d+)\s*(fs|ps|ns|us|ms|s)", scale_text).groups()
                        scale_ps = int(number) * dict(fs=.001, ps=1, ns=1000, us=1e6, ms=1e9, s=1e12)[unit]
                if line.startswith("$scope"):
                    scopes.append(line.split()[2])
                elif line.startswith("$upscope"):
                    scopes.pop()
                elif line.startswith("$var"):
                    parts = line.split()
                    name = ".".join([*scopes, parts[4]])
                    names[name] = parts[3]
                    widths[parts[3]] = int(parts[2])
                    changes.setdefault(parts[3], [])
                elif line.startswith("$enddefinitions"):
                    header = False
                continue
            if line.startswith("#"):
                timestamp = int(line[1:])
            elif line[0] in "01xXzZbB":
                if line[0] in "bB":
                    parts = line[1:].split()
                    if len(parts) == 1 and widths.get(parts[0]) == 0:
                        continue  # Empty string parameter, not a signal.
                    bits, code = parts
                else:
                    bits, code = line[0], line[1:]
                if code not in changes:
                    continue
                bits = bits.lower()
                bits = bits.rjust(widths[code], bits[0] if bits[0] in "xz" else "0")
                events = changes[code]
                if events and events[-1][0] == timestamp:
                    events[-1] = (timestamp, bits)
                elif not events or events[-1][1] != bits:
                    events.append((timestamp, bits))
    if scale_ps is None:
        raise ValueError("VCD timescale is missing")
    return {name: (widths[code], [(t * scale_ps / 1000, bits) for t, bits in changes[code]])
            for name, code in names.items()}, timestamp * scale_ps / 1000
