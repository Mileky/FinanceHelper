from collections import Counter, defaultdict
from dataclasses import dataclass, field
from datetime import date
from decimal import Decimal

import numpy as np
import polars as pl

from ..files import DAILY, IBM, RAW
from ..prepare import ibm_events
from ..serving.forecast import DAY, Day

SEED = 42
SCENARIOS = ("stable", "irregular", "large", "change", "calendar", "refunds", "pause", "sparse")
REQUIRED = {"GROCERIES", "TRANSPORT", "HEALTH", "HOUSING", "UTILITIES", "HOUSEHOLD"}


def amount(n):
    return f"{'-' if n < 0 else ''}{abs(n) // 100}.{abs(n) % 100:02d}"


@dataclass
class Series:
    source: str
    owner: int
    start: date
    end: date
    first_query: date
    scenario: str = "all"
    entries: dict = field(default_factory=lambda: defaultdict(list))
    scheduled: dict = field(default_factory=dict)

    def history(self):
        rows = []
        for i in range((self.end - self.start).days + 1):
            day = self.start + DAY * i
            values = [n for _, n, _ in self.entries.get(day, ())]
            positive = [n for n in values if n > 0]
            rows.append(
                Day(
                    date=str(day),
                    observed=True,
                    purchases=amount(sum(positive)),
                    refunds=amount(-sum(n for n in values if n < 0)),
                    max_purchase=amount(max(positive, default=0)),
                    purchase_count=len(positive),
                )
            )
        return rows

    def total(self, start, stop):
        return sum(
            n + charge
            for i in range((stop - start).days)
            for _, n, charge in self.entries.get(start + i * DAY, ())
        )


def category(mcc):
    if mcc in {"5411", "5422", "5441", "5451", "5462", "5499"}:
        return "GROCERIES"
    if mcc in {"5812", "5813", "5814"}:
        return "CAFES"
    if mcc.startswith(("80", "81")) or mcc == "5912":
        return "HEALTH"
    if mcc.startswith(("41", "42", "55")):
        return "TRANSPORT"
    if mcc.startswith(("56", "57")):
        return "HOUSEHOLD" if mcc.startswith("57") else "CLOTHING"
    if mcc.startswith(("30", "35", "45", "70")):
        return "TRAVEL"
    if mcc.startswith("79"):
        return "ENTERTAINMENT"
    return "OTHER_OPTIONAL"


def ibm():
    first = date(2017, 1, 1)
    daily = pl.read_parquet(DAILY / "ibm.parquet").filter(
        pl.col("reserved"), pl.col("date") >= first, pl.col("truth")
    )
    cases = {}
    for owner, lo, hi in (
        daily.group_by("owner").agg(pl.min("date"), pl.max("date").alias("end")).iter_rows()
    ):
        if (hi - lo).days >= 365:
            cases[owner] = Series("IBM", owner, lo, hi, max(date(2018, 1, 1), lo + 365 * DAY))
    for batch in ibm_events(RAW / IBM, Counter()):
        rows = batch.filter(pl.col("owner").is_in(list(cases)), pl.col("date") >= first)
        for owner, day, n, mcc in rows.iter_rows():
            s = cases[owner]
            if s.start <= day <= s.end:
                s.entries[day].append((category(mcc), n, 0))
    for owner, s in sorted(cases.items()):
        panel = daily.filter(pl.col("owner") == owner).sort("date")
        for day, gross, refunds in panel.select("date", "gross", "refunds").iter_rows():
            values = [n for _, n, _ in s.entries.get(day, ())]
            if (
                sum(max(n, 0) for n in values) != gross
                or -sum(min(n, 0) for n in values) != refunds
            ):
                raise ValueError("IBM signed receipts differ from the frozen panel")
        yield s


def external(name, meta):
    panel = pl.read_parquet(DAILY / f"{name}.parquet")
    s = Series(
        name, 0, panel["date"].min(), panel["date"].max(), date.fromisoformat(meta["first_as_of"])
    )
    key, drop = (
        ("date", "business_expenses")
        if name == "personal-budget-v4"
        else ("date_time", "Loan given")
    )
    labels = {}
    for day, category_name, raw in (
        pl.read_csv(RAW / f"{name}.csv", infer_schema=False)
        .select(key, "category", "amount")
        .iter_rows()
    ):
        d = date.fromisoformat(day[:10])
        n = int(Decimal(raw) * meta["unit_scale"])
        if s.start <= d <= s.end and n > 0 and category_name != drop:
            code = labels.setdefault(category_name, f"C{len(labels)}")
            s.entries[d].append((code, n, 0))
    if [s.total(day, day + DAY) for day in panel["date"]] != panel["gross"].to_list():
        raise ValueError("External budget differs from frozen daily aggregates")
    return s


def synthetic():
    for index, name in enumerate(SCENARIOS):
        for owner in range(24):
            rng = np.random.default_rng([SEED, owner])
            s = Series(
                "RUB",
                index * 24 + owner,
                date(2023, 1, 1),
                date(2025, 1, 31),
                date(2024, 1, 1),
                name,
            )
            unit = int(rng.integers(35000, 210001))
            for i in range((s.end - s.start).days + 1):
                day = s.start + i * DAY
                u, ratio, code = (
                    rng.random(),
                    rng.lognormal(-0.15, 0.5),
                    rng.choice(["GROCERIES", "CAFES", "TRANSPORT"]),
                )
                if name == "pause" and date(2024, 3, 1) <= day < date(2024, 7, 1):
                    continue
                if name == "sparse":
                    if day.day == 3:
                        s.entries[day].append(("GROCERIES", 25 * unit, 0))
                    continue
                if name == "irregular":
                    if u < 0.15:
                        s.entries[day].append((str(code), int(5 * unit * ratio**2), 0))
                    continue
                if u < 0.77:
                    factor = 1.85 if name == "change" and day >= date(2024, 6, 1) else 1
                    s.entries[day].append((str(code), int(unit * ratio * factor), 0))
                if name == "large" and day == date(2024, 6, 19):
                    s.entries[day].append(("ELECTRONICS", 95 * unit, 0))
                if name == "calendar" and day.day in (5, 20):
                    event = (
                        ("HOUSING", 16 * unit, 0)
                        if day.day == 5
                        else ("MANDATORY_PAYMENTS", 4 * unit, unit)
                    )
                    s.scheduled[day] = event
                    kind, n, charge = event
                    s.entries[day].append((kind, 0 if charge else n, charge))
                if name == "refunds" and day.day in (9, 23):
                    s.entries[day].append(("CLOTHING", (10 if day.day == 9 else -8) * unit, 0))
            yield s
