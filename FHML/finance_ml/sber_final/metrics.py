import hashlib
from collections import defaultdict

import numpy as np

from ..sber_quantiles.intervals import bounds
from ..sber_quantiles.training import LEVELS
from .predict import UNIT
from .protocol import METHODS, RESAMPLES, SEED, VARIANTS


def row_weights(owner, ends):
    ids, cell, n = np.unique(owner * 1000 + ends, return_inverse=True, return_counts=True)
    by_owner = np.bincount(ids // 1000)
    return 1 / (n[cell] * by_owner[owner])


def quantile_errors(y, q):
    if not np.isfinite(q).all() or np.any(q < 0) or np.any(q[:, 1:] < q[:, :-1]):
        raise ValueError("Invalid prediction interval")
    for level in LEVELS:
        left, right = bounds(level)
        lo, hi = q[:, left], q[:, right]
        width = hi - lo
        outside = np.maximum(lo - y, 0) + np.maximum(y - hi, 0)
        yield (
            str(level),
            {
                "coverage_pct": 100.0 * ((y >= lo) & (y <= hi)),
                "above_pct": 100.0 * (y > hi),
                "below_pct": 100.0 * (y < lo),
                "mean_width": width,
                "interval_score": width + 2 * outside / (1 - level / 100),
            },
        )


class Collector:
    def __init__(self, n, possible):
        self.n = n
        self.possible = possible
        self.keys = hashlib.sha256()
        self.rows = 0
        self.counts = np.zeros(n, dtype=int)
        self.sums = defaultdict(float)
        self.per_owner = defaultdict(lambda: np.full(n, np.nan))
        self.groups = defaultdict(lambda: defaultdict(float))

    def add(self, offset, shift, p, raw, quantiles, *, cutoff=None):
        mask = slice(None) if cutoff is None else p.as_of + shift == cutoff
        u = p.owner[mask]
        if not len(u):
            return
        t = p.as_of[mask] + shift
        left = p.start[mask] + shift
        end = p.stop[mask] + shift
        y = p.y[mask] / UNIT
        if np.any(np.diff(u * 1000 + t) <= 0):
            raise ValueError("Duplicated or unordered requests")
        self.keys.update(
            np.column_stack((u + offset, t, left, end, p.y[mask])).astype("<i8").tobytes()
        )
        weights = row_weights(u, end)
        counts = np.bincount(u)
        active = np.flatnonzero(counts)
        owner = active + offset
        if self.counts[owner].any():
            raise ValueError("An owner was split across batches")
        self.counts[owner] = counts[active]
        self.rows += len(y)
        self.sums["actual"] += float(y.sum())
        self.sums["zero"] += int((y == 0).sum())
        groups = []
        for prefix, index in (("block", end - 1), ("length", end - left)):
            unique, inv, num = np.unique(index, return_inverse=True, return_counts=True)
            labels = [f"{prefix}_{v}" for v in unique]
            groups.append((labels, inv))
            for key, n in zip(labels, num, strict=True):
                self.groups[key]["rows"] += int(n)

        def collect(key, values, *, breakdown=False):
            user_avg = np.bincount(u, weights=values * weights)
            self.per_owner[key][owner] = user_avg[active]
            if breakdown:
                for labels, inv in groups:
                    sums = np.bincount(inv, weights=values)
                    for name, v in zip(labels, sums, strict=True):
                        self.groups[name][key] += float(v)

        collect("zero_pct", 100.0 * (y == 0), breakdown=True)
        for method in METHODS:
            forecast = raw[method][mask]
            missing = ~np.isfinite(forecast)
            if missing.any():
                if method not in ("lag_12", "last_month", "mean_3m", "by_horizon"):
                    raise ValueError(f"{method} returned invalid predictions")
                forecast = np.where(missing, raw["pace_30d"][mask], forecast)
            error = y - np.maximum(forecast / UNIT, 0.0)
            abs_error = np.abs(error)
            collect(method, abs_error, breakdown=True)
            self.sums[method + "_fallback"] += int(missing.sum())
            self.sums[method + "_abs"] += float(abs_error.sum())
            self.sums[method + "_bias"] += float(error.sum())
            self.sums[method + "_square"] += float((error**2).sum())
        for variant in VARIANTS:
            q = quantiles[variant][mask]
            for level, stats in quantile_errors(y, q):
                for metric, value in stats.items():
                    key = f"{variant}_{level}_{metric}"
                    collect(key, value, breakdown=level == "90")
                    self.sums[key] += float(value.sum())
            collect(
                variant + "_90_zero_miss_pct", 100.0 * ((y == 0) & (q[:, 1] > 0)), breakdown=True
            )

    def finish(self):
        if not 0 < self.rows <= self.possible or self.rows != int(self.counts.sum()):
            raise ValueError("Incomplete accounting of eligible rows")
        means = {k: float(np.nanmean(v)) for k, v in self.per_owner.items()}
        point = {}
        for method in METHODS:
            abs_sum = self.sums[method + "_abs"]
            point[method] = {
                "mae": means[method],
                "row_mae": abs_sum / self.rows,
                "bias": self.sums[method + "_bias"] / self.rows,
                "rmse": float(np.sqrt(self.sums[method + "_square"] / self.rows)),
                "wape_pct": 100 * abs_sum / self.sums["actual"] if self.sums["actual"] else None,
                "fallback_rows": int(self.sums[method + "_fallback"]),
            }
        groups = {}
        for k, values in self.groups.items():
            n = int(values["rows"])
            groups[k] = {"rows": n, **{key: v / n for key, v in values.items() if key != "rows"}}
        result = {
            "rows": self.rows,
            "possible": self.possible,
            "ineligible": self.possible - self.rows,
            "owners": int(np.count_nonzero(self.counts)),
            "zero_pct": means["zero_pct"],
            "keys_and_targets_sha256": self.keys.hexdigest(),
            "point": point,
            "intervals": interval_summary(means),
            "breakdown": groups,
        }
        for variant in VARIANTS:
            for level in LEVELS:
                key = f"{variant}_{level}_coverage_pct"
                result["intervals"][variant][str(level)]["pooled_coverage_pct"] = (
                    self.sums[key] / self.rows
                )
        return result


def interval_summary(means):
    result = {}
    for variant in VARIANTS:
        result[variant] = {}
        for level in LEVELS:
            row = {
                k: means[f"{variant}_{level}_{k}"]
                for k in ("coverage_pct", "above_pct", "below_pct", "mean_width", "interval_score")
            }
            if not np.isclose(sum(row[k] for k in ("coverage_pct", "below_pct", "above_pct")), 100):
                raise ValueError("Coverage and misses do not add to 100%")
            row["gap_pp"] = row["coverage_pct"] - level
            result[variant][str(level)] = row
    return result


def paired_bootstrap(metrics):
    names = list(metrics)
    matrix = np.column_stack(list(metrics.values()))
    matrix = matrix[np.isfinite(matrix).all(axis=1)]
    n = len(matrix)
    if n == 0:
        raise ValueError("No paired owners")
    rng = np.random.default_rng(SEED)
    draws = np.empty((RESAMPLES, len(names)))
    for i in range(RESAMPLES):
        weights = np.bincount(rng.integers(n, size=n), minlength=n)
        draws[i] = (weights @ matrix) / n
    bands = np.quantile(draws, [0.025, 0.975], axis=0)
    return {
        "owners": n,
        "resamples": RESAMPLES,
        "seed": SEED,
        "estimates": {
            k: {"mean": float(matrix[:, i].mean()), "ci95": bands[:, i].tolist()}
            for i, k in enumerate(names)
        },
    }


def summarize(collectors):
    parts = {name: c.finish() for name, c in collectors.items()}
    keys = next(iter(collectors.values())).per_owner.keys()
    mean = {
        k: sum(float(np.nanmean(c.per_owner[k])) for c in collectors.values()) / len(parts)
        for k in keys
    }
    owners = {k: sum(c.per_owner[k] for c in collectors.values()) / len(parts) for k in keys}
    tests = {
        k + "_minus_catboost_extended": owners[k] - owners["catboost_extended"]
        for k in METHODS
        if k != "catboost_extended"
    }
    for level in LEVELS:
        for variant in VARIANTS:
            key = f"{variant}_{level}_coverage_pct"
            tests[key] = owners[key]
        for metric in ("coverage_pct", "mean_width", "interval_score"):
            suffix = f"{level}_{metric}"
            tests["calibration_delta_" + suffix] = (
                owners["calibrated_" + suffix] - owners["split_" + suffix]
            )
    scores = {name: mean[name] for name in METHODS}
    return {
        "horizons": parts,
        "mae": scores,
        "best": min(scores, key=scores.get),
        "intervals": interval_summary(mean),
        "paired": paired_bootstrap(tests),
    }
