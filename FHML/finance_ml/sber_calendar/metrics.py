import hashlib
from collections import defaultdict

import numpy as np

from ..models import SEED
from ..sber_quantiles.intervals import bounds
from ..sber_quantiles.training import LEVELS
from .predict import UNIT
from .training import DAYS, KINDS

BUCKETS = ("all", *map(str, DAYS))
METHODS = ("v1", "v1_scaled", "v2")
POINTS = tuple(k + s for k in METHODS for s in ("", "_q50_full", "_q50_split"))
BANDS = tuple(k + s for k in METHODS for s in ("_full", "_split", "_calibrated"))
STATS = ("coverage_pct", "mean_width", "interval_score", "above_pct", "below_pct")
DELTA = {
    "mae_vs_v1": ("v2", "v1"),
    "mae_vs_scaled": ("v2", "v1_scaled"),
    "full_90_vs_scaled_pp": ("v2_full_90_coverage_pct", "v1_scaled_full_90_coverage_pct"),
    "cqr_90_vs_split_pp": ("v2_calibrated_90_coverage_pct", "v2_split_90_coverage_pct"),
}


def interval_stats(y, q, level):
    left, right = bounds(level)
    lo, hi = q[:, left], q[:, right]
    width = hi - lo
    outside = np.maximum(lo - y, 0) + np.maximum(y - hi, 0)
    return (
        100.0 * ((y >= lo) & (y <= hi)),
        width,
        width + 2 * outside / (1 - level / 100),
        100.0 * (y > hi),
        100.0 * (y < lo),
    )


def reductions(owner, stop):
    ids, inv, counts = np.unique(owner * 1000 + stop, return_inverse=True, return_counts=True)
    by_owner = np.bincount(ids // 1000)
    return np.flatnonzero(by_owner), 1.0 / (counts[inv] * by_owner[owner]), len(ids)


class Bucket:
    def __init__(self, size):
        self.rows = self.months = 0
        self.keys = hashlib.sha256()
        self.sums = defaultdict(float)
        self.active = np.zeros(size, dtype=bool)
        self.pairs = np.zeros((size, len(DELTA)))

    def add(self, offset, p, mask, points, intervals):
        u, t, left, end, y_raw = (v[mask] for v in (p.owner, p.as_of, p.start, p.stop, p.y))
        if not len(u):
            return
        if np.any(np.diff(u * 1000 + t) <= 0):
            raise ValueError("Queries must be unique and sorted")
        self.keys.update(np.column_stack((u + offset, t, left, end, y_raw)).astype("<i8").tobytes())
        active, weights, months = reductions(u, end)
        ids = active + offset
        if self.active[ids].any():
            raise ValueError("Client repeated across batches")
        self.active[ids] = True
        self.months += months
        self.rows += len(u)
        y = y_raw / UNIT
        self.sums["actual"] += float(y.sum())
        paired = {}

        def collect(key, values, keep=False):
            weighted = values * weights
            self.sums[key] += float(weighted.sum())
            if keep:
                paired[key] = np.bincount(u, weights=weighted)[active]

        for key in POINTS:
            error = y - points[key][mask]
            absolute = np.abs(error)
            collect(key, absolute, key in METHODS)
            self.sums[key + "_sum"] += float(absolute.sum())
            self.sums[key + "_square"] += float((error**2).sum())
            self.sums[key + "_bias"] += float(error.sum())
        for key in BANDS:
            q = intervals[key][mask]
            for level in LEVELS:
                for metric, values in zip(STATS, interval_stats(y, q, level), strict=True):
                    collect(
                        f"{key}_{level}_{metric}", values, level == 90 and metric == "coverage_pct"
                    )
        self.pairs[ids] = np.column_stack([paired[a] - paired[b] for a, b in DELTA.values()])

    def summary(self):
        n = int(self.active.sum())
        if not n:
            raise ValueError("No matching observations")
        point = {}
        for key in POINTS:
            point[key] = {
                "mae": self.sums[key] / n,
                "wape_pct": 100 * self.sums[key + "_sum"] / self.sums["actual"]
                if self.sums["actual"]
                else None,
                "rmse": float(np.sqrt(self.sums[key + "_square"] / self.rows)),
                "bias": self.sums[key + "_bias"] / self.rows,
            }
        intervals = {
            key: {
                str(level): {m: self.sums[f"{key}_{level}_{m}"] / n for m in STATS}
                for level in LEVELS
            }
            for key in BANDS
        }
        return {
            "rows": self.rows,
            "owners": n,
            "owner_months": self.months,
            "keys_targets_sha256": self.keys.hexdigest(),
            "actual_sum": self.sums["actual"],
            "point": point,
            "intervals": intervals,
        }


def average(a, b):
    if isinstance(a, dict):
        return {key: average(a[key], b[key]) for key in a}
    return (a + b) / 2 if a is not None and b is not None else None


def paired(a, b):
    used = a.active | b.active
    n = int(used.sum())
    rng = np.random.default_rng(SEED)
    values = np.column_stack((a.active, a.pairs, b.active, b.pairs))[used]

    def delta(sums):
        one, two = np.split(sums, 2, axis=-1)
        return (one[..., 1:] / one[..., :1] + two[..., 1:] / two[..., :1]) / 2

    means = delta(values.sum(axis=0))
    draws = []
    for _ in range(40):
        ids = rng.integers(n, size=(25, n))
        weights = np.stack([np.bincount(row, minlength=n) for row in ids])
        draws.append(delta(np.einsum("ij,jk->ik", weights, values)))
    ci = np.quantile(np.concatenate(draws), [0.025, 0.975], axis=0)
    return {
        key: {"delta": float(means[i]), "ci95": ci[:, i].tolist()} for i, key in enumerate(DELTA)
    }


def summarize(buckets):
    result = {}
    for key in BUCKETS:
        left, right = (buckets[k][key] for k in KINDS)
        a, b = left.summary(), right.summary()
        combined = {k: average(a[k], b[k]) for k in ("point", "intervals")}
        combined["rows"] = a["rows"] + b["rows"]
        combined["owners"] = int((left.active | right.active).sum())
        combined["paired"] = paired(left, right)
        for label, (first, second) in list(DELTA.items())[:2]:
            if not np.isclose(
                combined["point"][first]["mae"] - combined["point"][second]["mae"],
                combined["paired"][label]["delta"],
            ):
                raise ValueError("Paired and aggregate differences disagree")
        result[key] = {"remaining": a, "next": b, "combined": combined}
    return result
