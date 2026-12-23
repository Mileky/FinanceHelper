import hashlib
from datetime import date, timedelta
from typing import Annotated, Literal, get_args

import numpy as np
from pydantic import BaseModel, ConfigDict, Field, model_validator

from ..sber_calendar.panel import FEATURES, features
from ..sber_calendar.training import ROOT, load
from ..sber_models.panel import _prefix
from ..sber_quantiles.intervals import amounts, bounds, order_quantiles

VERSION = "expense-calendar-v2.1"
SchemaVersion = Literal["expense-total-v1"]
SCHEMA = get_args(SchemaVersion)[0]
BUNDLE = "cd29cec47c75de714289335ca0db8811fcc7f514aad32759b67221f1581e6dd4"
DAY = timedelta(days=1)
Money = Annotated[str, Field(pattern=r"^(0|[1-9][0-9]{0,15})\.[0-9]{2}$")]
Identifier = Annotated[str, Field(pattern=r"^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$")]
ISODate = Annotated[str, Field(pattern=r"^[0-9]{4}-[0-9]{2}-[0-9]{2}$")]


def kopecks(value):
    return int(value.replace(".", ""))


def money(value):
    if not np.isfinite(value) or value < 0:
        raise ArithmeticError("Invalid prediction")
    result = int(np.floor(value + 0.5))
    if result >= 10**18:
        raise ArithmeticError("Amount exceeds contract")
    return f"{result // 100}.{result % 100:02d}"


class Wire(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)


class Day(Wire):
    date: ISODate
    observed: bool
    purchases: Money
    refunds: Money
    purchase_count: int = Field(ge=0, le=2**31 - 1)
    max_purchase: Money

    @model_validator(mode="after")
    def check(self):
        amount, largest, n = (
            kopecks(self.purchases),
            kopecks(self.max_purchase),
            self.purchase_count,
        )
        if not self.observed and (amount or kopecks(self.refunds) or n or largest):
            raise ValueError("Unknown day must be empty")
        if (n == 0 and (amount or largest)) or (n and not largest + n - 1 <= amount <= largest * n):
            raise ValueError("Inconsistent receipts")
        return self


class Period(Wire):
    type: Literal["CURRENT_REMAINDER", "NEXT_MONTH"]
    start: ISODate = Field(alias="from")
    to: ISODate


def month_after(d):
    return (d.replace(day=28) + timedelta(days=4)).replace(day=1)


def periods(d):
    nxt = month_after(d)
    result = []
    if d + DAY < nxt:
        result.append(Period(type="CURRENT_REMAINDER", **{"from": str(d + DAY)}, to=str(nxt - DAY)))
    result.append(Period(type="NEXT_MONTH", **{"from": str(nxt)}, to=str(month_after(nxt) - DAY)))
    return result


class Request(Wire):
    schema_version: SchemaVersion
    requested_model_version: str = Field(min_length=1, max_length=80)
    request_id: Identifier
    as_of: ISODate
    currency: Literal["RUB"]
    history: list[Day] = Field(min_length=1, max_length=365)
    periods: list[Period] = Field(min_length=1, max_length=2)

    @model_validator(mode="after")
    def check(self):
        d = date.fromisoformat(self.as_of)
        if not 1900 <= d.year <= 9998 or self.periods != periods(d):
            raise ValueError("Invalid calendar periods")
        for i, row in enumerate(reversed(self.history), 1):
            if row.date != str(d - DAY * i):
                raise ValueError("Expected contiguous history through yesterday")
        return self


class Interval(Wire):
    nominal_coverage: Literal[0.9] = 0.9
    lower: Money
    upper: Money


class Forecast(Period):
    predicted_total_consumption: Money
    interval: Interval


class Response(Wire):
    schema_version: str = SCHEMA
    model_version: str = VERSION
    artifact_sha256: str = BUNDLE
    request_id: Identifier
    as_of: ISODate
    currency: Literal["RUB"] = "RUB"
    status: Literal["SUCCESS", "INSUFFICIENT_DATA"]
    refund_floor_applied: bool
    forecasts: list[Forecast]


def build(request):
    d = date.fromisoformat(request.as_of)
    days = request.history
    begin = max((i + 1 for i, row in enumerate(days) if not row.observed), default=0)
    net = [kopecks(row.purchases) - kopecks(row.refunds) for row in days[begin:]]
    floored = any(x < 0 for x in net)
    values = [max(0, x) for x in net]
    if sum(values) > np.iinfo(np.int64).max:
        raise ArithmeticError("History too large")
    first = next((i for i, x in enumerate(values) if x), None)
    if first is None:
        return None, None, floored
    origin = d - DAY * len(values)
    covered = month_after(origin + DAY * first)
    n = (d - covered).days
    if n < 30:
        return None, None, floored

    current, nxt = d.replace(day=1), month_after(d)
    elapsed = d.day - 1
    cur = (nxt - current).days
    widths, prior = [], []
    right = current
    for _ in range(3):
        left = (right - DAY).replace(day=1)
        w = (right - left).days
        widths.append(w)
        prior.append(
            sum(values[(left - origin).days : (right - origin).days]) * (30 / w)
            if left >= covered
            else np.nan
        )
        right = left

    daily = np.asarray([values], dtype=np.int64)
    active = daily > 0
    last = np.maximum.accumulate(np.where(active, np.arange(len(values)), -1), axis=1)
    remaining = np.array([p.type == "CURRENT_REMAINDER" for p in request.periods])
    following = (month_after(nxt) - nxt).days
    sums, counts, squares = (
        _prefix(daily),
        _prefix(active.astype(np.int32)),
        _prefix(daily.astype(float) ** 2),
    )
    rows, scales = [], []
    for rem in remaining:
        valid, scale, cols = features(
            sums,
            counts,
            squares,
            last,
            np.array([0]),
            np.array([len(values)]),
            np.array([len(values) - elapsed]),
            np.array([n]),
            np.array(prior)[:, None],
            np.array([0 if rem else cur - d.day]),
            np.array([cur - d.day if rem else following]),
            bool(rem),
        )
        if not valid[0]:
            return None, None, floored
        rows.append([c[0] for c in cols] + [cur, following, d.day, elapsed / cur, *widths])
        scales.append(scale[0])
    x = np.asarray(rows, dtype=np.float32)
    if x.shape[1] != len(FEATURES):
        raise ValueError("Calendar feature mismatch")
    return x, np.array(scales), floored


class Forecaster:
    def __init__(self):
        if (
            hashlib.sha256(
                b"".join((ROOT / f"{key}.cbm").read_bytes() for key in ("point", "split"))
            ).hexdigest()
            != BUNDLE
        ):
            raise ValueError("Unexpected weights for pinned model version")
        self.point, _ = load("point")
        self.split, _ = load("split")

    def __call__(self, request):
        if request.requested_model_version != VERSION:
            raise ValueError("Unsupported version")
        x, scale, floored = build(request)
        common = dict(
            request_id=request.request_id, as_of=request.as_of, refund_floor_applied=floored
        )
        if x is None:
            return Response(**common, status="INSUFFICIENT_DATA", forecasts=[])
        point = np.maximum(0, np.expm1(self.point.predict(x, thread_count=1)) * scale)
        log_q, _ = order_quantiles(self.split.predict(x, thread_count=1))
        limits = amounts(log_q, scale)[:, bounds(90)]
        forecasts = [
            Forecast(
                **p.model_dump(by_alias=True),
                predicted_total_consumption=money(v),
                interval=Interval(lower=money(lo), upper=money(hi)),
            )
            for p, v, (lo, hi) in zip(request.periods, point, limits, strict=True)
        ]
        return Response(**common, status="SUCCESS", forecasts=forecasts)
