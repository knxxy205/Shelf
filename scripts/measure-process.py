#!/usr/bin/env python3
"""Sample one known QA process; never launches or changes app preferences.

Run with python3 -I scripts/measure-process.py PID --output /tmp/metrics.json.
RSS and physical footprint measure different things. CPU uses cumulative CPU
seconds over wall time rather than averaging ps's rolling %cpu estimate.
"""
import argparse
import json
import statistics
import subprocess
import time


def cpu_seconds(value):
    days, _, clock = value.rpartition("-")
    fields = [float(part) for part in clock.split(":")]
    result = 0.0
    for part in fields:
        result = result * 60 + part
    return result + (int(days) * 86400 if days else 0)


def sample(pid):
    result = subprocess.run(
        ["ps", "-p", str(pid), "-o", "rss=,time=,lstart="],
        check=True, text=True, capture_output=True,
    ).stdout.strip().split(maxsplit=2)
    if len(result) != 3:
        raise RuntimeError("QA process exited or ps output was incomplete")
    return {"rssKiB": int(result[0]), "cpuSeconds": cpu_seconds(result[1]), "started": result[2]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pid", type=int)
    parser.add_argument("--seconds", type=int, default=120)
    parser.add_argument("--interval", type=int, default=5)
    parser.add_argument("--output", required=True)
    args = parser.parse_args()
    if args.pid <= 0 or not 1 <= args.seconds <= 3600 or not 1 <= args.interval <= args.seconds:
        parser.error("Use a positive PID, 1–3600 seconds and an interval within that duration")
    start = time.monotonic()
    samples = []
    while True:
        row = sample(args.pid)
        if samples and row["started"] != samples[0]["started"]:
            raise RuntimeError("PID was reused; measurement stopped")
        row["elapsed"] = round(time.monotonic() - start, 3)
        samples.append(row)
        if row["elapsed"] >= args.seconds:
            break
        time.sleep(min(args.interval, args.seconds - row["elapsed"]))
    vmmap = subprocess.run(["vmmap", "-summary", str(args.pid)], text=True, capture_output=True)
    duration = samples[-1]["elapsed"] - samples[0]["elapsed"]
    summary = {
        "pid": args.pid,
        "elapsedSeconds": duration,
        "averageCPUPercentOneCore": round(100 * (samples[-1]["cpuSeconds"] - samples[0]["cpuSeconds"]) / duration, 4),
        "medianRSSKiB": statistics.median(row["rssKiB"] for row in samples),
        "peakSampledRSSKiB": max(row["rssKiB"] for row in samples),
        "physicalFootprint": [line.strip() for line in vmmap.stdout.splitlines() if "footprint" in line.lower()],
        "vmmapExit": vmmap.returncode,
    }
    report = {"summary": summary, "samples": samples}
    # Refuse overwriting a prior report so comparisons remain reviewable.
    with open(args.output, "x", encoding="utf-8") as output:
        json.dump(report, output, indent=2)
        output.write("\n")
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
