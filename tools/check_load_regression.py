"""Compare independent, complete High-preset large_scene_checks logs."""
import argparse
import hashlib
import json
from math import ceil, isfinite
from pathlib import Path
import re
from statistics import mean, median


def one(pattern, text):
    matches = re.findall(pattern, text, flags=re.MULTILINE)
    if len(matches) != 1:
        raise ValueError(f"Expected exactly one match for {pattern}")
    return matches[0]


def trial(path):
    raw = path.read_bytes()
    text = raw.decode("utf-8-sig")
    if re.search(r"^(?:FAIL |ERROR:|SCRIPT ERROR:|LARGE SCENE COMPLETE: [1-9])", text, re.M):
        raise ValueError("A scene check failed")
    for marker in ("PASS High atlas initializes", "PASS both complete files loaded without downsampling",
                   "PASS exactly the two requested models own the full atlas population",
                   "LARGE SCENE COMPLETE: 0 failures"):
        one("^" + re.escape(marker) + "$", text.replace("\r", ""))
    count, duration = map(int, one(r"^LARGE LOAD COMPLETE (\d+) splats in (\d+) ms", text))
    stats = one(r"^LARGE SCENE STATS (.*)", text)
    if not count or not duration or int(one(r'"resident_splats": (\d+)', stats)) != count:
        raise ValueError("Missing or incomplete resident population")
    if '"sort_overflow": false' not in stats:
        raise ValueError("Tile capacity was exceeded or unknown")
    if '"effective_scale":' in stats and float(one(r'"effective_scale": ([0-9.]+)', stats)) != 1.0:
        raise ValueError("Dynamic resolution changed the requested quality")
    profile = None
    if "LARGE FRAME PROFILE " in text:
        profile = json.loads(one(r"^LARGE FRAME PROFILE (.*)", text))
        if (profile["frames"] != 120 or len(profile["pixels"]) != 9 or
                not all(re.fullmatch("[0-9a-f]{6}", p) for p in profile["pixels"]) or
                not 0 < profile["median_ms"] <= profile["p95_ms"] <= profile["max_ms"] or
                type(profile["prepared_cache_enabled"]) is not bool):
            raise ValueError("Invalid fixed-path frame profile")
    identity = (one(r"^Godot Engine ([^\r\n]+)", text), one(r"^Vulkan ([^\r\n]+)", text),
                one(r'"texture_size": \((\d+, \d+)\)', stats), count)
    return identity, duration, hashlib.sha256(raw).hexdigest(), profile


def summary(rows):
    times = [r[1] for r in rows]
    return {"runs": len(times), "mean_ms": round(mean(times), 2), "median_ms": median(times),
            "p95_ms": sorted(times)[ceil(0.95 * len(times)) - 1], "max_ms": max(times),
            "samples_ms": times, "log_sha256": [r[2] for r in rows]}


def compare(before, after, population, tolerance):
    if not isfinite(tolerance) or tolerance < 0:
        raise ValueError("Expected a finite nonnegative regression limit")
    if len(before) != len(after) or len(before) < 3:
        raise ValueError("Use equal groups of at least three independent runs")
    first = [trial(p) for p in before]
    second = [trial(p) for p in after]
    all_rows = first + second
    if len({r[2] for r in all_rows}) != len(all_rows):
        raise ValueError("Do not reuse the same log")
    if len({r[0] for r in all_rows}) != 1 or first[0][0][-1] != population:
        raise ValueError("Different engine, device, resolution or expected population")
    old, new = summary(first), summary(second)
    failed = [key for key in ("median_ms", "p95_ms") if new[key] > old[key] * (1 + tolerance / 100)]
    profiles = [row[3] for row in all_rows]
    if any(profiles):
        if not all(profiles) or len({p["prepared_cache_enabled"] for p in profiles}) != 1:
            raise ValueError("Use the same profiling and prepared-cache mode throughout")
        for group, result in ((first, old), (second, new)):
            for key in ("median_ms", "p95_ms", "max_ms"):
                result["frame_" + key] = median(row[3][key] for row in group)
            result["peak_tracked_gpu_bytes"] = max(row[3]["peak_tracked_gpu_bytes"] for row in group)
        for key in ("frame_median_ms", "frame_p95_ms"):
            if new[key] > old[key] * (1 + tolerance / 100):
                failed.append(key)
        # Compare median channel samples after restoring the same camera pose.
        def reference(group):
            samples = [bytes.fromhex("".join(row[3]["pixels"])) for row in group]
            return [median(column) for column in zip(*samples)]
        if any(abs(a - b) > 8 for a, b in zip(reference(first), reference(second))):
            failed.append("reference_pixels")
    engine, gpu, resolution, count = first[0][0]
    return {"passed": not failed, "regressed": failed, "maximum_regression_percent": tolerance,
            "engine": engine, "device": gpu, "resolution": resolution, "population": count,
            "before": old, "after": new, "mean_speedup": round(old["mean_ms"] / new["mean_ms"], 3)}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--before", type=Path, nargs="+", required=True)
    parser.add_argument("--after", type=Path, nargs="+", required=True)
    parser.add_argument("--population", type=int, required=True)
    parser.add_argument("--max-regression-percent", type=float, default=10)
    args = parser.parse_args()
    try:
        result = compare(args.before, args.after, args.population, args.max_regression_percent)
    except (OSError, ValueError) as error:
        parser.error(str(error))
    print(json.dumps(result, indent=2))
    raise SystemExit(0 if result["passed"] else 1)
