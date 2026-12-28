#!/usr/bin/env python3
"""Build and compare ordinary and cached frame benchmark binaries."""

import argparse
import csv
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "examples" / "frame_bench" / "main.odin"
FIELDS = ("frame_index", "cpu_ns", "graphics_ns", "quad_count", "digest")
EXPECTED_QUADS = 20002


def compiler():
    odin = os.environ.get("ODIN")
    if odin:
        return odin
    found = shutil.which("odin")
    if not found:
        raise RuntimeError("set ODIN or put odin on PATH")
    return found


def build(odin, source_dir, output, cache, present):
    command = [
        odin,
        "build",
        str(source_dir),
        f"-out:{output}",
        "-o:speed",
        "-vet",
        "-strict-style",
        f"-define:BIFROST_BENCH_CACHE={'true' if cache else 'false'}",
        f"-define:BIFROST_BENCH_PRESENT={'true' if present else 'false'}",
    ]
    result = subprocess.run(command, text=True, capture_output=True)
    if result.returncode:
        raise RuntimeError(f"build failed ({' '.join(command)}):\n{result.stdout}{result.stderr}")


def sample(binary):
    result = subprocess.run([str(binary)], text=True, capture_output=True)
    if result.returncode:
        raise RuntimeError(f"{binary} failed ({result.returncode}):\n{result.stdout}{result.stderr}")
    rows = list(csv.reader(result.stdout.splitlines()))
    if len(rows) != 31 or any(len(row) != 5 for row in rows):
        raise RuntimeError(f"{binary}: expected 31 five-field CSV rows, got {len(rows)}\n{result.stderr}")
    parsed = []
    for i, row in enumerate(rows):
        values = (*map(int, row[:4]), row[4])
        if values[0] != i:
            raise RuntimeError(f"{binary}: expected frame {i}, got {values[0]}\n{result.stderr}")
        if values[3] != EXPECTED_QUADS:
            raise RuntimeError(f"{binary}: frame {i} has {values[3]} quads, expected {EXPECTED_QUADS}\n{result.stderr}")
        parsed.append(values)
    return parsed


def process_median(rows, column, frames):
    return statistics.median(row[column] for row in rows if row[0] in frames) / 1_000_000


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pairs", type=int, default=9)
    parser.add_argument("--present", choices=("CPU", "DESKTOP"), default="CPU")
    parser.add_argument("--baseline", type=Path, help="disposable exported Bifröst source tree")
    parser.add_argument("--out", type=Path, help="write all raw samples as CSV")
    args = parser.parse_args()
    if args.pairs < 1:
        parser.error("--pairs must be at least 1")
    if not SOURCE.is_file():
        raise RuntimeError(f"benchmark source missing: {SOURCE}")

    odin = compiler()
    present = args.present == "DESKTOP"
    ordinary_source = SOURCE.parent
    if args.baseline:
        base = args.baseline.expanduser().resolve()
        if not (base / "bifrost.odin").is_file():
            raise RuntimeError(f"baseline must contain bifrost.odin: {base}")
        ordinary_source = base / "examples" / "frame_bench"
        target = ordinary_source / SOURCE.name
        if target.exists() and target.read_bytes() != SOURCE.read_bytes():
            raise RuntimeError(f"baseline benchmark source differs from current: {target}")

    build_root = ROOT / "build"
    build_root.mkdir(exist_ok=True)
    temp_root = Path(tempfile.mkdtemp(prefix="frame-bench-", dir=build_root))
    try:
        ordinary = temp_root / "ordinary"
        cached = temp_root / "cached"
        if args.baseline and not target.exists():
            # Older releases predate this benchmark. Preserve its relative imports
            # without touching an existing example or leaving source behind.
            with tempfile.TemporaryDirectory(dir=base / "examples", prefix="frame-bench-") as directory:
                shutil.copy2(SOURCE, directory)
                build(odin, directory, ordinary, False, present)
        else:
            build(odin, ordinary_source, ordinary, False, present)
        build(odin, SOURCE.parent, cached, True, present)

        all_samples = {"ordinary": [], "cached": []}
        raw = []
        for pair in range(args.pairs):
            order = ("ordinary", "cached") if pair % 2 == 0 else ("cached", "ordinary")
            pair_rows = {}
            for variant in order:
                rows = sample(ordinary if variant == "ordinary" else cached)
                pair_rows[variant] = rows
                all_samples[variant].append(rows)
                raw.extend((variant, pair + 1, order[0], *row) for row in rows)
            for frame, (left, right) in enumerate(zip(pair_rows["ordinary"], pair_rows["cached"])):
                if left[3:] != right[3:]:
                    raise RuntimeError(f"pair {pair + 1}, frame {frame}: quad count/digest mismatch")

        if args.out:
            out = args.out.expanduser().resolve()
            out.parent.mkdir(parents=True, exist_ok=True)
            with out.open("w", newline="") as stream:
                writer = csv.writer(stream)
                writer.writerow(("variant", "pair", "first_run", *FIELDS))
                writer.writerows(raw)

        groups = (("first frame", {0}), ("first changed frame", {1}), ("later updates", set(range(2, 31))))
        print(f"Median milliseconds (median of {args.pairs} per-process medians, present={args.present})")
        print("variant,frame_group,cpu_finish_or_desktop_return_median,through_fence_median")
        for variant in ("ordinary", "cached"):
            for name, frames in groups:
                cpu = statistics.median(process_median(rows, 1, frames) for rows in all_samples[variant])
                fence = statistics.median(process_median(rows, 2, frames) for rows in all_samples[variant])
                print(f"{variant},{name},{cpu:.6f},{fence:.6f}")

        print("frame_group,cpu_savings_median,cpu_savings_min,cpu_savings_max,fence_savings_median,fence_savings_min,fence_savings_max")
        for name, frames in groups:
            cpu = [process_median(left, 1, frames) - process_median(right, 1, frames)
                   for left, right in zip(all_samples["ordinary"], all_samples["cached"])]
            fence = [process_median(left, 2, frames) - process_median(right, 2, frames)
                     for left, right in zip(all_samples["ordinary"], all_samples["cached"])]
            print(f"{name},{statistics.median(cpu):.6f},{min(cpu):.6f},{max(cpu):.6f},"
                  f"{statistics.median(fence):.6f},{min(fence):.6f},{max(fence):.6f}")
        if args.out:
            print(f"Raw samples: {out}")
    finally:
        shutil.rmtree(temp_root, ignore_errors=True)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError) as error:
        print(f"frame benchmark failed: {error}", file=sys.stderr)
        sys.exit(1)
