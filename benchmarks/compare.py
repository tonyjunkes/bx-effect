"""Compare two committed modules with the same local BoxLang benchmark."""

import argparse
import io
import json
import platform
import subprocess
import tempfile
import zipfile
from math import ceil
from pathlib import Path
from statistics import median

HERE = Path(__file__).resolve().parent
REFERENCE = "b8f9ded3404ca132b2c170b6c98bedba07e33aa4"


def git(*args):
    return subprocess.check_output(["git", *args], cwd=HERE.parent)


def stage(directory, sha, harness):
    archive = git("archive", "--format=zip", sha, "models", "ModuleConfig.bx", "box.json")
    with zipfile.ZipFile(io.BytesIO(archive)) as module:
        module.extractall(directory / "modules/bxeffect")
    (directory / "benchmarks").mkdir()
    for name, content in harness.items():
        (directory / "benchmarks" / name).write_bytes(content)
    config = {
        "codeProfilerEnabled": False,
        "modulesDirectory": ["${user-dir}/modules"],
        "modules": {"compat-cfml": {"enabled": False}, "bxEffect": {"enabled": True}},
    }
    (directory / "config.json").write_text(json.dumps(config), encoding="utf8")


def run(directory, jar, number):
    target = directory.parent / f"{directory.name}-{number}"
    print(f"Running {target.name}", flush=True)
    command = [
        "java", "-jar", str(jar), "--bx-home", f"home-{number}",
        "--bx-config", "config.json", "benchmarks/applicationBench.bxs",
    ]
    log = target.with_suffix(".log")
    with log.open("wb") as output:
        subprocess.run(command, cwd=directory, stdout=output, stderr=subprocess.STDOUT,
                       check=True, timeout=180)
    lines = log.read_text(encoding="utf8", errors="replace").splitlines()
    reports = [line[7:] for line in lines if line.startswith("REPORT ")]
    if len(reports) != 1:
        raise ValueError(f"Missing or duplicate report in {log}")
    data = json.loads(reports[0])
    if not (directory / "modules/bxeffect").samefile(data["module"]):
        raise ValueError(f"Wrong module loaded in {log}")
    target.with_suffix(".json").write_text(json.dumps(data, indent=2), encoding="utf8")
    return data


def contract(data):
    # Match environment and every batch's work counts across JVMs.
    samples = data["samples"]
    if not samples or any(len(rows) != 5 for rows in samples.values()):
        raise ValueError("Incomplete benchmark samples")
    counts = {name: [{k: v for k, v in row.items() if k not in ("ns", "bytes")}
                     for row in rows] for name, rows in samples.items()}
    return data["java"], data["boxlang"], data["executor"], counts


def comparison(reference, candidate):
    changes = [100 * (b - a) / a for a, b in zip(reference, candidate)]
    hits = sum(change > 10 for change in changes)
    flag = "REVIEW" if hits >= 3 and median(changes) > 10 else "REPEAT" if hits else ""
    return dict(reference=reference, candidate=candidate, changes=changes, flag=flag)


def summarize(runs):
    results = {}
    print("Scenario                  reference ns/op  candidate ns/op  ops/sec    time change    bytes change")
    for name in sorted(runs["reference"][0]["samples"]):
        metrics = {}
        for key in ("ns", "bytes"):
            values = {}
            distribution = {}
            for side, reports in runs.items():
                batches = [[row[key] / row["operations"] for row in data["samples"][name]]
                           for data in reports]
                values[side] = [median(batch) for batch in batches]
                if key == "ns":
                    pooled = sorted(value for batch in batches for value in batch)
                    distribution[side + "P50"] = median(pooled)
                    distribution[side + "P90"] = pooled[ceil(0.90 * len(pooled)) - 1]
                    distribution[side + "OpsPerSecond"] = 1e9 / median(values[side])
            metrics[key] = comparison(**values) | distribution
        results[name] = metrics
        timing = metrics["ns"]
        a, b = median(timing["reference"]), median(timing["candidate"])
        print(f"{name:<25} {a:15,.0f} {b:16,.0f} {1e9/b:8.1f}", end="")
        for metric in metrics.values():
            print(f" {median(metric['changes']):+7.1f}% {metric['flag']:<6}", end="")
        print()
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("jar", type=Path)
    parser.add_argument("--candidate", default="HEAD")
    parser.add_argument("--pairs", type=int, default=3)
    args = parser.parse_args()
    if args.pairs < 3:
        parser.error("At least three matched pairs are required")
    jar = args.jar.resolve(strict=True)
    scratch = HERE.parent / ".boxlang"
    scratch.mkdir(exist_ok=True)
    root = Path(tempfile.mkdtemp(dir=scratch, prefix="bench-"))
    print(root, flush=True)
    candidate = git("rev-parse", "--verify", "--end-of-options", args.candidate + "^{commit}").decode().strip()
    harness = {name: (HERE / name).read_bytes() for name in ("BenchmarkSupport.bx", "applicationBench.bxs")}
    stage(root / "reference", REFERENCE, harness)
    stage(root / "candidate", candidate, harness)
    runs = {"reference": [], "candidate": []}
    order = []
    expected = None
    for number in range(1, args.pairs + 1):
        for side in (runs if number % 2 else reversed(runs)):
            data = run(root / side, jar, number)
            if expected is None:
                expected = contract(data)
                print("Java, BoxLang, executor", *expected[:3], flush=True)
            if contract(data) != expected:
                raise ValueError(f"Environment or workload mismatch in {side}-{number}")
            order.append(side)
            runs[side].append(data)
    summary = dict(reference=REFERENCE, candidate=candidate, jar=str(jar), host=platform.platform(),
                   java=expected[0], boxlang=expected[1], executor=expected[2],
                   order=order, results=summarize(runs))
    (root / "summary.json").write_text(json.dumps(summary, indent=2), encoding="utf8")


if __name__ == "__main__":
    main()
