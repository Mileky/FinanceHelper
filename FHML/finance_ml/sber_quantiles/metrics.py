import numpy as np

from ..models import SEED
from ..sber import START, STOP
from ..sber_models.panel import BLOCK
from .intervals import BANDS, CENTER, bounds
from .training import ALPHAS, LEVELS

RESAMPLES = 1000


def interval_stats(y, lower, upper, level):
    if len(y) == 0 or not 0 < level < 100 or np.any(lower > upper):
        raise ValueError("Invalid prediction interval")
    below = y < lower
    above = y > upper
    width = upper - lower
    distance = (lower[below] - y[below]).sum() + (y[above] - upper[above]).sum()
    under = int(below.sum())
    over = int(above.sum())
    covered = y.size - under - over
    pct = 100 * covered / y.size
    return {
        "rows": y.size,
        "inside": covered,
        "coverage_pct": pct,
        "gap_pp": pct - level,
        "below_pct": 100 * under / y.size,
        "above_pct": 100 * over / y.size,
        "mean_width": float(width.mean()),
        "median_width": float(np.median(width)),
        "interval_score": float(width.mean() + 2 * distance / (y.size * (1 - level / 100))),
    }


def pinball(y, estimate, tau):
    delta = y - estimate
    return float(np.mean(np.maximum(tau * delta, (tau - 1) * delta)))


def diagnostics(y, q, remaining, owners, *, calibrated=False):
    if (
        q.shape != (len(y), len(ALPHAS))
        or not np.isfinite(q).all()
        or not np.isfinite(y).all()
        or np.any(q < 0)
        or np.any(q[:, 1:] < q[:, :-1])
    ):
        raise ValueError("Invalid or crossed quantiles")
    first = START if remaining else START + BLOCK
    blocks = list(range(first, STOP, BLOCK))
    width = BLOCK - int(remaining)
    if len(y) != owners * len(blocks) * width:
        raise ValueError("Incomplete owner/block grid")
    shape = (owners, len(blocks), width)
    result = {
        "median_mae": float(np.abs(y - q[:, CENTER]).mean()),
        "median_bias": float((y - q[:, CENTER]).mean()),
        "intervals": {},
        "blocks": {},
        "lengths": {},
    }
    if not calibrated:
        result["quantiles"] = {
            str(a): {
                "pinball": pinball(y, q[:, i], a),
                "strict_below_pct": float(100 * (y < q[:, i]).mean()),
                "at_or_below_pct": float(100 * (y <= q[:, i]).mean()),
            }
            for i, a in enumerate(ALPHAS)
        }
    coverage = {}
    for level in LEVELS:
        key = str(level)
        lo, hi = bounds(level)
        lower, upper = q[:, lo], q[:, hi]
        result["intervals"][key] = interval_stats(y, lower, upper, level)
        observed = ((y >= lower) & (y <= upper)).reshape(shape)
        coverage[key] = 100 * observed.mean(axis=(1, 2))
        arrays = [a.reshape(shape) for a in (y, lower, upper)]
        for idx, start in enumerate(blocks):
            group = result["blocks"].setdefault(f"{start}-{start + BLOCK - 1}", {})
            group[key] = interval_stats(*(a[:, idx, :] for a in arrays), level)
        if remaining:
            for length in range(1, BLOCK):
                facts, lows, highs = (a[:, :, -length] for a in arrays)
                by_day = result.setdefault("by_day", {}).setdefault(str(length), {})
                by_day[key] = {
                    **interval_stats(facts, lows, highs, level),
                    "zero_pct": float(100 * (facts == 0).mean()),
                    "zero_below_pct": float(100 * ((facts == 0) & (lows > 0)).mean()),
                }
            for left, right, name in BANDS[:-1]:
                part = slice(BLOCK - right - 1, BLOCK - left)
                group = result["lengths"].setdefault(name, {})
                group[key] = interval_stats(*(a[:, :, part] for a in arrays), level)
    return result, coverage


def bootstrap(owner_coverages):
    keys = list(owner_coverages)
    matrix = np.column_stack(list(owner_coverages.values()))
    rng = np.random.default_rng(SEED)
    n = len(matrix)
    draws = np.empty((RESAMPLES, len(keys)))
    for i in range(RESAMPLES):
        freq = np.bincount(rng.integers(n, size=n), minlength=n)
        draws[i] = (freq @ matrix) / n
    bounds95 = np.quantile(draws, [0.025, 0.975], axis=0)
    return {key: bounds95[:, i].tolist() for i, key in enumerate(keys)}


def summarize(scores, coverage):
    combined = {}
    for variant in scores["remaining"]["variants"]:
        combined[variant] = {}
        for level in map(str, LEVELS):
            parts = [scores[kind]["variants"][variant]["intervals"][level] for kind in scores]
            fields = (
                "coverage_pct",
                "gap_pp",
                "below_pct",
                "above_pct",
                "mean_width",
                "interval_score",
            )
            totals = {field: sum(part[field] for part in parts) / 2 for field in fields}
            totals["pooled_coverage_pct"] = (
                100 * sum(p["inside"] for p in parts) / sum(p["rows"] for p in parts)
            )
            combined[variant][level] = totals
            by_owner = sum(coverage[(k, variant, level)] for k in scores) / 2
            if not np.isclose(by_owner.mean(), totals["coverage_pct"], rtol=1e-10):
                raise ValueError("Owner weights disagree with horizon means")
            coverage[("combined", variant, level)] = by_owner
    for (kind, variant, level), ci in bootstrap(coverage).items():
        target = (
            combined[variant]
            if kind == "combined"
            else scores[kind]["variants"][variant]["intervals"]
        )
        target[level]["coverage_ci95_pct"] = ci
    return combined
