from pathlib import Path

import numpy as np

from ..files import PACKAGE, REPORTS, digest, write_json
from ..sber import FOLDER
from ..sber_models.fit import CHUNK
from ..sber_models.training import data
from ..sber_quantiles.intervals import CALIBRATION
from .metrics import BANDS, BUCKETS, POINTS, Bucket, summarize
from .panel import examples, phases, queries
from .predict import CORRECTION, Frozen
from .training import KINDS, PLAN, REPORT, ROOT, SPLITS, protocol, read

REFERENCE = REPORTS / "sber-final.json"
FULL = FOLDER / "final" / "daily.npy"


def verified_data():
    prefix, origin = data()
    if read(PLAN) != protocol(origin):
        raise ValueError("Stale training plan")
    previous = read(REFERENCE)
    old = previous["protocol"]
    for path in (REPORTS / "sber-models.json", REPORTS / "sber-quantiles.json", CALIBRATION):
        if digest(path) != old["artifacts"][str(path)]:
            raise ValueError(f"Stale v1 input {path}")
    if (
        origin["input"] != old["raw"]
        or origin["daily_sha256"] != old["prefix_sha256"]
        or digest(FULL) != previous["data"]["daily_sha256"]
        or previous["data"]["unit_scale"] != 1000
    ):
        raise ValueError("Source data mismatch")
    daily = np.load(FULL, mmap_mode="r", allow_pickle=False)
    if daily.shape != (30000, 730) or not np.array_equal(prefix, daily[:, : prefix.shape[1]]):
        raise ValueError("Day matrix or client order changed")
    return daily


def evaluate(daily, lo, hi, models):
    phase = phases(len(daily))
    buckets = {k: {d: Bucket(len(daily)) for d in BUCKETS} for k in KINDS}
    possible = dict.fromkeys(KINDS, 0)
    for offset in range(0, len(daily), CHUNK):
        batch = slice(offset, offset + CHUNK)
        for k in KINDS:
            rem = k == "remaining"
            possible[k] += len(queries(phase[batch], lo, hi, rem)[0])
            p = examples(daily[batch, :hi], phase[batch], lo, hi, rem, legacy=True)
            if not len(p.owner):
                continue
            points, intervals = models.predict(p)
            if set(points) != set(POINTS) or set(intervals) != set(BANDS):
                raise ValueError("Missing or unexpected forecasts")
            for pred in (*points.values(), *intervals.values()):
                if (
                    not np.isfinite(pred).all()
                    or np.any(pred < 0)
                    or (pred.ndim == 2 and np.any(np.diff(pred, axis=1) < 0))
                ):
                    raise ValueError("Invalid prediction")
            for d, group in buckets[k].items():
                mask = slice(None) if d == "all" else p.month_days == int(d)
                group.add(offset, p, mask, points, intervals)
        if (offset + CHUNK) % 5000 == 0:
            print("Scored", [lo, hi - 1], offset + CHUNK, flush=True)
    stats = summarize(buckets)
    for k in KINDS:
        n = stats["all"][k]["rows"]
        if not 0 < n <= possible[k] or sum(stats[d][k]["rows"] for d in BUCKETS[1:]) != n:
            raise ValueError("Invalid partition by target month length")
        stats["all"][k].update(possible=possible[k], excluded=possible[k] - n)
    return stats


def sources():
    files = [
        *Path(__file__).parent.glob("*.py"),
        PACKAGE / "sber_quantiles/intervals.py",
        PACKAGE / "sber_models/score.py",
    ]
    return {
        str(p.relative_to(PACKAGE)): digest(p)
        for p in sorted(files)
        if p.name not in ("report.py", "__main__.py")
    }


def run():
    daily = verified_data()
    models = Frozen(daily)
    metadata = {
        "protocol": read(PLAN),
        "plan_sha256": digest(PLAN),
        "sources": sources(),
        "reference_sha256": digest(REFERENCE),
        "daily_sha256": digest(FULL),
        "unit": "transformed Sberbank amount",
        "models": models.files,
        "calibration": models.calibration,
        "calibration_sha256": digest(CORRECTION),
    }
    result = metadata.copy()
    for name, (lo, hi) in SPLITS.items():
        stats = evaluate(daily[:, :hi], lo, hi, models)
        result[name] = stats
        write_json(ROOT / (name + ".json"), {**metadata, name: stats})
        print(name, stats["all"]["combined"]["point"]["v2"], flush=True)
    if metadata["sources"] != sources():
        raise ValueError("Scoring sources changed")
    write_json(REPORT, result)
    return result


if __name__ == "__main__":
    run()
