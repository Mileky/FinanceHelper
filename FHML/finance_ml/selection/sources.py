import hashlib
from collections import Counter
from datetime import date

import numpy as np
import polars as pl

from ..files import DAILY, IBM, RAW, reserved
from ..prepare import ibm_events
from ..serving.forecast import DAY, month_after
from ..transfer.sources import Series, category

SEED = 84291
PROFILES = 48
SCENARIOS = ("monthly", "rare", "bursts", "frequent", "increase", "decrease", "gap", "rent")


def included(owner):
    key = hashlib.sha256(f"selection|{owner}".encode()).digest()
    return not reserved(owner) and key[0] % 2 == 0


def independent_ibm():
    start = date(2017, 1, 1)
    daily = pl.read_parquet(DAILY / "ibm.parquet").filter(
        ~pl.col("reserved"), pl.col("truth"), pl.col("date") >= start
    )
    cases = {}
    for owner, lo, hi in (
        daily.group_by("owner").agg(pl.min("date"), pl.max("date").alias("end")).iter_rows()
    ):
        if included(owner) and (hi - lo).days >= 365:
            cases[owner] = Series("IBM", owner, lo, hi, max(date(2018, 1, 1), lo + 365 * DAY))
    ids = list(cases)
    for batch in ibm_events(RAW / IBM, Counter()):
        for owner, day, value, code in batch.filter(
            pl.col("owner").is_in(ids), pl.col("date") >= start
        ).iter_rows():
            s = cases[owner]
            if s.start <= day <= s.end:
                s.entries[day].append((category(code), value, 0))
    panels = daily.filter(pl.col("owner").is_in(ids)).partition_by("owner", as_dict=True)
    for owner, s in sorted(cases.items()):
        panel = panels[owner,]
        for day, gross, refunds, count in panel.select(
            "date", "gross", "refunds", "purchases"
        ).iter_rows():
            purchases = [n for _, n, _ in s.entries.get(day, ())]
            check = (
                sum(max(n, 0) for n in purchases),
                -sum(min(n, 0) for n in purchases),
                sum(n > 0 for n in purchases),
            )
            if check != (gross, refunds, count):
                raise ValueError("Signed receipts do not match frozen IBM panel")
        yield s


def rub_profile(scenario, owner):
    rng = np.random.default_rng([SEED, SCENARIOS.index(scenario), owner])
    s = Series(
        "RUB",
        SCENARIOS.index(scenario) * PROFILES + owner,
        date(2024, 1, 1),
        date(2026, 1, 31),
        date(2025, 1, 1),
        scenario,
    )
    monthly = int(rng.integers(1_200_000, 8_000_001))
    payday = int(rng.integers(1, 28))
    change = date(2025, int(rng.integers(3, 10)), 1)
    month = s.start
    while month <= s.end:
        next_month = month_after(month)
        length = (next_month - month).days
        kind = scenario
        if kind in ("increase", "decrease"):
            kind = "frequent" if (month >= change) == (kind == "increase") else "rare"
        if kind == "gap" and change <= month < change + 85 * DAY:
            month = next_month
            continue
        if kind == "monthly":
            day = month.replace(day=payday)
            s.entries[day].append(("HOUSEHOLD", int(monthly * rng.uniform(0.82, 1.18)), 0))
        else:
            if kind == "bursts":
                days = sorted(rng.choice(length, size=int(rng.integers(2, 7)), replace=False))
            else:
                rate = 0.145 if kind == "rare" else 0.65
                days = np.flatnonzero(rng.random(length) < rate)
            for i in days:
                d = month + int(i) * DAY
                receipts = int(rng.integers(2, 6)) if kind == "bursts" else 1
                for _ in range(receipts):
                    code = str(rng.choice(["CAFES", "GROCERIES", "TRANSPORT", "HEALTH"]))
                    divisor = {"rare": 4.4, "bursts": 14}.get(kind, 20)
                    amount = int(monthly / divisor * rng.lognormal(-0.25, 0.72))
                    s.entries[d].append((code, amount, 0))
            if kind == "rent":
                due = month.replace(day=payday)
                rent = ("HOUSING", monthly // 2, 0)
                s.scheduled[due] = rent
                s.entries[due].append(rent)
                s.entries[month.replace(day=5)].append(("CLOTHING", monthly // 5, 0))
                s.entries[month.replace(day=14)].append(("CLOTHING", -(monthly // 8), 0))
        month = next_month
    return s


def synthetic():
    for name in SCENARIOS:
        for i in range(PROFILES):
            yield rub_profile(name, i)
