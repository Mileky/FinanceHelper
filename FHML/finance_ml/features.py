from dataclasses import dataclass

import numpy as np
import polars as pl
from numpy.lib.stride_tricks import sliding_window_view

from .files import EXTRA, FEATURES

METHODS = ("last_month", "mean_3m", "seasonal", "pace_30d")


def prefix(x):
    return np.concatenate(([0], np.cumsum(x, dtype=np.int64)))


def divide(a, b):
    return np.divide(a, b, out=np.full(np.broadcast(a, b).shape, np.nan), where=np.asarray(b) > 0)


def weekends_before(day):
    weeks, offset = np.divmod(day.astype("int64") + 3, 7)
    return 2 * weeks + np.maximum(0, offset - 5)


@dataclass(frozen=True)
class Period:
    remaining: bool
    start: np.ndarray
    stop: np.ndarray
    gap: np.ndarray
    length: np.ndarray
    weekend: np.ndarray


def period(dates, remaining):
    month = dates.astype("datetime64[M]")
    start = dates + 1 if remaining else (month + 1).astype("datetime64[D]")
    stop = (month + (1 if remaining else 2)).astype("datetime64[D]")
    return Period(
        remaining,
        start,
        stop,
        (start - dates).astype(int) - 1,
        (stop - start).astype(int),
        weekends_before(stop) - weekends_before(start),
    )


def planner_total(actual, prediction, scheduled, charges):
    return actual + max(0, prediction, scheduled) + charges


def daily_windows(values, width):
    return sliding_window_view(np.pad(values[:-1], (width, 0)), width)


def baselines(last, mean, seasonal, recent, mtd, length, remaining):
    used = np.maximum(mtd, 0) if remaining else 0
    return dict(
        last_month=last - used,
        mean_3m=mean - used,
        seasonal=seasonal - used,
        pace_30d=recent * length / 30,
    )


class History:
    def __init__(self, frame, *, positive_only=False):
        self.dates = frame["date"].to_numpy().astype("datetime64[D]")
        if (
            len(frame) == 0
            or frame["owner"].n_unique() != 1
            or np.isnat(self.dates).any()
            or np.any(np.diff(self.dates) != np.timedelta64(1, "D"))
        ):
            raise ValueError("Provide consecutive dates for exactly one owner")
        self.owner = frame["owner"][0]
        self.i = np.arange(len(frame))
        observed = frame["observed"].fill_null(False).to_numpy()
        columns = ["gross", "refunds", "purchases", "largest"]
        if (
            frame.schema["date"] != pl.Date
            or frame.schema["observed"] != pl.Boolean
            or frame["owner"].null_count()
            or any(not frame.schema[c].is_integer() for c in columns)
        ):
            raise ValueError("Expected local dates, an owner, boolean coverage and integer amounts")
        if (
            frame.select(columns).null_count().sum_horizontal().item()
            or min(frame.select(columns).min().row(0)) < 0
        ):
            raise ValueError("Mark unknown dates with observed=False and use explicit zero values")
        self.truth = (
            observed & frame["truth"].fill_null(False).to_numpy() if "truth" in frame else observed
        )
        self.n = np.minimum(365, self.i - prefix_last_index(~observed) - 1)
        self.gross = frame["gross"].to_numpy().astype("int64")
        self.refunds = np.zeros_like(self.gross) if positive_only else frame["refunds"].to_numpy()
        self.x = self.gross - self.refunds
        self.count = frame["purchases"].to_numpy()
        self.largest = frame["largest"].to_numpy()
        self.total = prefix(self.x)
        self.month = self.dates.astype("datetime64[M]")
        self.starts = [self.index((self.month - j).astype("datetime64[D]")) for j in range(4)]
        self.months = np.stack(
            [
                self.past_sum(self.total, a, b)
                for a, b in zip(self.starts[1:], self.starts[:-1], strict=True)
            ]
        )
        self.mtd = self.past_sum(self.total, self.starts[0], self.i)
        med = np.median(self.months, axis=0)
        self.use_median = med > 0
        width = np.minimum(90, self.n)
        recent = self.past_sum(prefix(self.gross), self.i - width, self.i)
        scale = np.where(self.use_median, med, 30 * divide(recent, width))
        self.scale = np.where((self.n >= 30) & (scale > 0), scale, np.nan)

    def index(self, days):
        return (days - self.dates[0]).astype(int)

    def past_sum(self, cumulative, lo, hi):
        ok = (lo >= self.i - self.n) & (hi <= self.i)
        return np.where(ok, cumulative[np.maximum(hi, 0)] - cumulative[np.maximum(lo, 0)], np.nan)

    def window(self, width):
        return self.past_sum(self.total, self.i - width, self.i)

    def simple(self, p):
        prior = p.start.astype("datetime64[M]") - 12
        a, b = [self.index(m.astype("datetime64[D]")) for m in (prior, prior + 1)]
        return baselines(
            self.months[0],
            self.months.mean(axis=0),
            self.past_sum(self.total, a, b),
            self.window(30),
            self.mtd,
            p.length,
            p.remaining,
        )

    def label(self, p):
        a, b = self.index(p.start), self.index(p.stop)
        stop = len(self.dates)
        left, right = np.minimum(a, stop), np.minimum(b, stop)
        missing = prefix(~self.truth)
        allowed = (p.length > 0) & (b <= stop) & (missing[right] == missing[left])
        return allowed, self.total[right] - self.total[left]

    def shared(self):
        f = {}
        i, n, base = self.i, self.n, self.scale
        for w in (7, 14, 30, 60, 90, 180, 365):
            f[f"net_sum_{w}d"] = self.window(w) / base
        for j, amount in enumerate(self.months, 1):
            f[f"net_month_{j}"] = amount / base
        f["net_mtd"] = self.mtd / base
        weekday = (self.dates.astype(int) + 3) % 7
        gross = prefix(self.gross)
        weekend = prefix(self.gross * (weekday >= 5))
        active = self.count > 0
        start = self.starts[0]
        first_half = prefix(self.gross * ((i - start) < 15))
        for w in (30, 90, 180):

            def roll(v, width=w):
                return self.past_sum(v, i - width, i)

            def full(x, width=w):
                return np.where(n >= width, x, np.nan)

            data = daily_windows(self.x, w)
            median, p90 = np.quantile(data, [0.5, 0.9], axis=1, method="linear")
            f[f"net_std_{w}d"] = full(data.std(axis=1)) / base
            f[f"net_median_{w}d"] = full(median) / base
            f[f"net_p90_{w}d"] = full(p90) / base
            f[f"net_max_{w}d"] = full(data.max(axis=1)) / base
            purchases = roll(prefix(self.count))
            amount = roll(gross)
            f[f"purchase_count_{w}d"] = purchases
            f[f"active_share_{w}d"] = roll(prefix(active)) / w
            f[f"mean_ticket_{w}d"] = divide(amount, purchases) / base
            f[f"largest_share_{w}d"] = divide(daily_windows(self.largest, w).max(axis=1), amount)
            f[f"weekend_share_{w}d"] = divide(roll(weekend), amount)
            f[f"refund_sum_{w}d"] = roll(prefix(self.refunds)) / base
            center = np.arange(w) - (w - 1) / 2
            f[f"net_slope_{w}d"] = full((data @ center) / (center @ center)) / base
        age = i - prefix_last_index(active)
        f["days_since_purchase"] = np.where(age <= n, age, np.nan)
        f["first_half_share_3m"] = divide(
            self.past_sum(first_half, self.starts[3], start),
            self.past_sum(gross, self.starts[3], start),
        )
        for w in (7, 30, 90):
            prev = self.past_sum(self.total, i - 2 * w, i - w)
            f[f"net_growth_{w}d"] = divide(self.window(w), prev) - 1
        f["pace_7_90"] = divide(self.window(7) / 7, self.window(90) / 90)
        next_start = self.index((self.month + 1).astype("datetime64[D]"))
        f["month_progress"] = (i - start + 1) / (next_start - start)
        f["asof_dow_sin"] = np.sin(2 * np.pi * weekday / 7)
        f["asof_dow_cos"] = np.cos(2 * np.pi * weekday / 7)
        f["history_days"] = n
        f["scale_from_median"] = self.use_median.astype(int)
        for w in (60, 90, 180, 365):
            f[f"has_history_{w}d"] = (n >= w).astype(int)
        return f

    def category_features(self, groups):
        if groups.height and (groups["owner"].n_unique() != 1 or groups["owner"][0] != self.owner):
            raise ValueError("Category ownership mismatch")
        if groups["category"].null_count() or (groups["amount"] <= 0).any():
            raise ValueError("Expected known categories and positive allocations")
        ids, labels = np.unique(groups["category"].to_numpy(), return_inverse=True)
        a = np.zeros((len(self.i), max(1, len(ids))), dtype=np.int64)
        day = self.index(groups["date"].to_numpy())
        if np.any((day < 0) | (day >= len(self.i))):
            raise ValueError("Category outside history")
        np.add.at(a, (day, labels), groups["amount"].to_numpy())
        missing = prefix(a.sum(axis=1) != self.gross)
        left = np.maximum(self.i - 90, 0)
        ok = (self.n >= 90) & (missing[self.i] == missing[left])
        cum = np.vstack([np.zeros((1, a.shape[1]), dtype=np.int64), a.cumsum(axis=0)])
        amounts = cum[self.i] - cum[left]
        total = amounts.sum(axis=1, keepdims=True)
        prop = amounts / np.maximum(total, 1)
        entropy = -np.sum(prop * np.log(np.where(prop > 0, prop, 1)), axis=1)
        positive = ok & (total[:, 0] > 0)
        return dict(
            zip(
                EXTRA,
                [
                    np.where(ok, (amounts > 0).sum(axis=1), np.nan),
                    np.where(positive, prop.max(axis=1), np.nan),
                    np.where(positive, entropy, np.nan),
                ],
                strict=True,
            )
        )

    def features(self, p, shared):
        angle = 2 * np.pi * (p.start.astype("datetime64[M]").astype(int) % 12) / 12
        values = {
            **shared,
            "target_month_sin": np.sin(angle),
            "target_month_cos": np.cos(angle),
            "forecast_weekend_days": p.weekend,
            "forecast_gap_days": p.gap,
            "forecast_horizon_days": p.length,
            "is_full_month": np.full(len(self.i), int(not p.remaining)),
        }
        names = FEATURES + EXTRA if EXTRA[0] in shared else FEATURES
        return {name: values[name] for name in names}


def prefix_last_index(mask):
    return np.maximum.accumulate(np.r_[-1, np.where(mask, np.arange(len(mask)), -1)])[:-1]


def snapshot(closed_days: pl.DataFrame, as_of, remaining: bool, groups=None):
    t = np.datetime64(as_of, "D")
    p = period(np.array([t]), remaining)
    if p.length[0] == 0:
        return {"status": "EMPTY_PERIOD", "result": 0}
    if closed_days.is_empty():
        return {"status": "INSUFFICIENT_DATA"}
    past = closed_days.filter(pl.col("date") < t.item())
    if not past["date"].is_sorted() or past["owner"].n_unique() > 1:
        raise ValueError("Expected ordered dates for one owner")
    history = past.tail(365)
    if history.is_empty() or history["date"][-1] != (t - 1).item():
        return {"status": "INSUFFICIENT_DATA"}
    history = history.select(
        "date", "owner", "gross", "refunds", "purchases", "largest", "observed"
    )
    anchor = history.tail(1).with_columns(pl.lit(t.item()).alias("date"))
    obj = History(history.vstack(anchor))
    if not np.isfinite(obj.scale[-1]):
        return {"status": "INSUFFICIENT_DATA"}
    shared = obj.shared()
    if groups is not None:
        shared.update(
            obj.category_features(
                groups.filter(
                    pl.col("date").is_between(history["date"][0], t.item(), closed="left")
                )
            )
        )
    request = period(obj.dates, remaining)

    def last(values):
        return {k: (float(v[-1]) if np.isfinite(v[-1]) else None) for k, v in values.items()}

    raw = last(obj.simple(request))
    plans = {k: max(0.0, v if v is not None else raw["pace_30d"]) for k, v in raw.items()}
    return {
        "status": "OK",
        "scale": float(obj.scale[-1]),
        "features": last(obj.features(request, shared)),
        "baselines_raw": raw,
        "baselines": plans,
        "fallback": [k for k, v in raw.items() if v is None],
    }
