from dataclasses import dataclass

import numpy as np

BLOCK = 30
SLICES = 6
WINDOWS = (7, 14, 30, 60, 90, 180)
NAMES = (
    "next_block",
    "gap",
    "length",
    "history_up_to_180",
    "median_scale",
    "spent_since_block_start",
    "block_1",
    "block_2",
    "block_3",
    *(f"total_{w}" for w in WINDOWS),
    *(f"active_share_{w}" for w in (7, 30, 90, 180)),
    "concentration_30",
    "concentration_90",
    "days_since_spending_90",
)


@dataclass
class Panel:
    owner: np.ndarray
    as_of: np.ndarray
    start: np.ndarray
    stop: np.ndarray
    x: np.ndarray
    scale: np.ndarray
    y: np.ndarray

    def labels(self):
        return np.log1p(self.y / self.scale).astype(np.float32)


def _queries(size, lo, hi, remaining, rng):
    blocks = np.arange(lo, hi if remaining else hi - BLOCK, BLOCK)
    width = BLOCK - int(remaining)
    if rng is None:
        days = (blocks[:, None] + np.arange(width)).ravel()
        return np.broadcast_to(days, (size, len(days)))
    offset = rng.integers(width, size=(size, len(blocks), 1))
    steps = np.arange(SLICES) * width // SLICES
    positions = np.sort((offset + steps) % width, axis=2)
    return (blocks[None, :, None] + positions).reshape(size, -1)


def _prefix(values):
    out = np.zeros((len(values), values.shape[1] + 1), dtype=values.dtype)
    np.cumsum(values, axis=1, out=out[:, 1:])
    return out


def examples(daily, lo, hi, remaining, *, rng=None):
    if daily.ndim != 2 or lo % BLOCK or hi % BLOCK or not 0 <= lo < hi <= daily.shape[1]:
        raise ValueError("A split must contain whole observed 30-day blocks")
    daily = daily[:, :hi]
    if not np.issubdtype(daily.dtype, np.integer) or (daily < 0).any():
        raise ValueError("Expected non-negative integer Sberbank daily amounts")
    active = daily > 0
    first = (active.argmax(axis=1) // BLOCK + 1) * BLOCK
    first[~active.any(axis=1)] = hi
    dates = _queries(len(daily), lo, hi, remaining, rng)
    u, k = np.nonzero(dates >= first[:, None] + BLOCK)
    t = dates[u, k]
    n = np.minimum(t - first[u], 365)
    a = t - t % BLOCK
    sums = _prefix(daily.astype(np.int64, copy=False))
    prior = np.stack(
        [sums[u, a - j * BLOCK] - sums[u, np.maximum(0, a - (j + 1) * BLOCK)] for j in range(3)]
    )
    prior = np.where(a - BLOCK * np.arange(1, 4)[:, None] >= t - n, prior, np.nan)
    median = np.median(prior, axis=0)
    width = np.minimum(n, 90)
    pace = (sums[u, t] - sums[u, t - width]) * BLOCK / width
    scale = np.where(median > 0, median, pace)
    ok = scale > 0
    u, t, a, n, scale, median = (v[ok] for v in (u, t, a, n, scale, median))
    start = t + 1 if remaining else a + BLOCK
    stop = a + (BLOCK if remaining else BLOCK * 2)

    counts = _prefix(active.astype(np.int32))
    squares = _prefix(daily.astype(np.float64) ** 2)
    last = np.maximum.accumulate(np.where(active, np.arange(hi), -1), axis=1)
    age = t - last[u, t - 1]
    cols = [
        np.full(len(t), int(not remaining)),
        start - t - 1,
        stop - start,
        np.minimum(n, 180),
        median > 0,
        np.log1p((sums[u, t] - sums[u, a]) / scale),
        *np.log1p(prior[:, ok] / scale),
    ]
    totals = {}
    for w in WINDOWS:
        total = sums[u, t] - sums[u, np.maximum(t - w, 0)]
        totals[w] = np.where(n >= w, total, np.nan)
        cols.append(np.log1p(totals[w] / scale))
    for w in (7, 30, 90, 180):
        days = counts[u, t] - counts[u, np.maximum(t - w, 0)]
        cols.append(np.where(n >= w, days / w, np.nan))
    for w in (30, 90):
        sq = squares[u, t] - squares[u, np.maximum(t - w, 0)]
        cols.append(np.divide(sq, totals[w] ** 2, out=np.full(len(t), np.nan), where=totals[w] > 0))
    cols.append(np.where(age <= np.minimum(n, 90), age, np.nan))
    x = np.column_stack(cols).astype(np.float32)
    if x.shape[1] != len(NAMES) or np.any(stop > hi) or np.any(start <= t):
        raise ValueError("Invalid feature or target range")
    return Panel(u, t, start, stop, x, scale, sums[u, stop] - sums[u, start])
