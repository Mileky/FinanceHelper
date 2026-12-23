from dataclasses import dataclass

import numpy as np

from ..models import SEED
from ..sber_models.panel import BLOCK, NAMES, SLICES, WINDOWS, _prefix

YEAR = (31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31)
LENGTHS = np.array(YEAR * 3 + (31, 29, *YEAR[2:]))
CYCLE = int(LENGTHS.sum())
MONTH = np.repeat(np.arange(len(LENGTHS)), LENGTHS)
ELAPSED = np.arange(CYCLE) - np.repeat(LENGTHS.cumsum() - LENGTHS, LENGTHS)
SHIFTS = (0, 197)
FEATURES = (
    *NAMES,
    "current_days",
    "next_days",
    "day_of_month",
    "elapsed_fraction",
    "previous_days_1",
    "previous_days_2",
    "previous_days_3",
)


def phases(n):
    return np.random.default_rng(SEED).permutation(np.arange(n) % CYCLE)


@dataclass
class Panel:
    owner: np.ndarray
    as_of: np.ndarray
    start: np.ndarray
    stop: np.ndarray
    month_days: np.ndarray
    y: np.ndarray
    scale: np.ndarray
    x: np.ndarray
    legacy_scale: np.ndarray | None = None
    legacy_x: np.ndarray | None = None
    ratio: np.ndarray | None = None


def queries(phase, lo, hi, remaining, rng=None):
    if not 0 <= lo < hi:
        raise ValueError("Invalid split")
    d = (phase + lo) % CYCLE
    first = lo - ELAPSED[d]
    j = np.arange((hi - lo) // 28 + 2)
    m = (MONTH[d, None] + j) % len(LENGTHS)
    end = first[:, None] + LENGTHS[m].cumsum(axis=1)
    target_end = end if remaining else end + LENGTHS[(m + 1) % len(LENGTHS)]
    u, i = np.nonzero(target_end <= hi)
    month = m[u, i]
    a = end[u, i] - LENGTHS[month]
    begin = np.maximum(a, lo)
    width = end[u, i] - int(remaining) - begin
    usable = width > 0
    u, month, begin, width = (v[usable] for v in (u, month, begin, width))
    if rng is None:
        sel, day = np.nonzero(np.arange(31) < width[:, None])
    else:
        n = SLICES // len(SHIFTS)
        sel, k = np.nonzero(np.arange(n) < width[:, None])
        day = (rng.integers(width)[sel] + k * width[sel] // np.minimum(n, width[sel])) % width[sel]
    return u[sel], begin[sel] + day, month[sel]


def features(sums, counts, squares, last, u, t, a, n, prior, gap, h, remaining):
    median = np.median(prior, axis=0)
    width = np.clip(n, 1, 90)
    pace = (sums[u, t] - sums[u, np.maximum(t - width, 0)]) * BLOCK / width
    scale = np.where(median > 0, median, pace)
    valid = (scale > 0) & (n >= BLOCK)
    safe = np.where(valid, scale, 1)
    cols = [
        np.full(len(u), int(not remaining)),
        gap,
        h,
        np.minimum(n, 180),
        median > 0,
        np.log1p((sums[u, t] - sums[u, a]) / safe),
        *np.log1p(prior / safe),
    ]
    totals = {}
    for w in WINDOWS:
        total = sums[u, t] - sums[u, np.maximum(t - w, 0)]
        totals[w] = np.where(n >= w, total, np.nan)
        cols.append(np.log1p(totals[w] / safe))
    for w in (7, 30, 90, 180):
        days = counts[u, t] - counts[u, np.maximum(t - w, 0)]
        cols.append(np.where(n >= w, days / w, np.nan))
    for w in (30, 90):
        sq = squares[u, t] - squares[u, np.maximum(t - w, 0)]
        cols.append(np.divide(sq, totals[w] ** 2, out=np.full(len(u), np.nan), where=totals[w] > 0))
    age = t - last[u, np.maximum(t - 1, 0)]
    cols.append(np.where(age <= np.minimum(n, 90), age, np.nan))
    return valid, scale, cols


def examples(daily, phase, lo, hi, remaining, *, rng=None, legacy=False):
    if (
        daily.ndim != 2
        or daily.shape[1] < hi
        or phase.shape != (len(daily),)
        or not np.issubdtype(daily.dtype, np.integer)
        or (daily[:, :hi] < 0).any()
    ):
        raise ValueError("Expected integer daily amounts and one phase per owner")
    daily = daily[:, :hi]
    u, t, m = queries(phase, lo, hi, remaining, rng)
    cur, nxt = LENGTHS[m], LENGTHS[(m + 1) % len(LENGTHS)]
    elapsed = ELAPSED[(phase[u] + t) % CYCLE]
    a = t - elapsed
    end = a + cur
    start = t + 1 if remaining else end
    stop = end if remaining else end + nxt
    if np.any((t < lo) | (start <= t) | (stop <= start) | (stop > hi)):
        raise ValueError("Invalid query or label")
    active = daily > 0
    first = np.where(active.any(axis=1), active.argmax(axis=1), hi)
    pos = (phase + first) % CYCLE
    covered = first - ELAPSED[pos] + LENGTHS[MONTH[pos]]
    sums = _prefix(daily.astype(np.int64, copy=False))
    counts = _prefix(active.astype(np.int32))
    squares = _prefix(daily.astype(float) ** 2)
    last = np.maximum.accumulate(np.where(active, np.arange(hi), -1), axis=1)
    widths = LENGTHS[(m - np.arange(1, 4)[:, None]) % len(LENGTHS)]

    def history(lengths, first_day, gap, h):
        n = np.clip(t - first_day, 0, 365)
        left = a - np.cumsum(lengths, axis=0)
        right = left + lengths
        prior = sums[u, np.maximum(0, right)] - sums[u, np.maximum(0, left)]
        prior = np.where(left >= t - n, prior * (BLOCK / lengths), np.nan)
        return features(
            sums, counts, squares, last, u, t, np.maximum(0, a), n, prior, gap, h, remaining
        )

    ok, scale, cols = history(widths, covered[u], start - t - 1, stop - start)
    cols.extend([cur, nxt, elapsed + 1, elapsed / cur, *widths])
    old_scale = old_x = ratio = None
    if legacy:
        r = end - t - 1
        approx = np.where(r == 0, 0, np.clip((2 * BLOCK * r + cur) // (2 * cur), 1, 29))
        old_h = approx if remaining else np.full(len(t), BLOCK)
        old_gap = np.zeros_like(t) if remaining else approx
        old_first = a + ((first[u] - a) // BLOCK + 1) * BLOCK
        eligible, old_scale, old_cols = history(
            np.full_like(widths, BLOCK), old_first, old_gap, old_h
        )
        ok &= eligible
        old_x = np.column_stack([c[ok] for c in old_cols]).astype(np.float32)
        old_scale = old_scale[ok]
        ratio = (stop[ok] - start[ok]) / old_h[ok]
    x = np.column_stack([c[ok] for c in cols]).astype(np.float32)
    y = sums[u[ok], stop[ok]] - sums[u[ok], start[ok]]
    return Panel(
        u[ok],
        t[ok],
        start[ok],
        stop[ok],
        (cur if remaining else nxt)[ok],
        y,
        scale[ok],
        x,
        old_scale,
        old_x,
        ratio,
    )
