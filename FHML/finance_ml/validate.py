import json
from datetime import date

import polars as pl

from .examples import VALIDATION, development_data, train_mask, validation_mask
from .features import METHODS
from .files import DAILY, EXAMPLES, REPORTS, digest, metadata, write_json
from .metrics import compare, evaluate, summary
from .report import render


def score(frame, *, positive_only=False):
    users = frame["owner"].to_numpy()
    months = frame["target_end"].to_numpy()
    actual = frame["y_gross" if positive_only else "y"].to_numpy()
    raw = {name: frame[("gross_" if positive_only else "") + name].to_numpy() for name in METHODS}
    groups = compare(users, months, actual, raw, 100)
    if not positive_only:
        for field, bins in [
            ("history_days", [(30, 59), (60, 89), (90, 179), (180, 364), (365, 365)]),
            ("forecast_horizon_days", [(1, 7), (8, 14), (15, 21), (22, 31)]),
        ]:
            days = frame[field].to_numpy()
            groups[field] = {}
            for low, high in bins:
                mask = (days >= low) & (days <= high)
                if mask.any():
                    groups[field][f"{low}-{high}"] = evaluate(
                        users[mask],
                        months[mask],
                        actual[mask],
                        {k: v[mask] for k, v in raw.items()},
                        100,
                    )
    return groups


def validate():
    panel = development_data()
    daily = json.loads((DAILY / "manifest.json").read_text())
    source = json.loads((EXAMPLES / "manifest.json").read_text())
    result = {
        **metadata(),
        "dataset": "IBM TabFormer",
        "unit": "USD",
        "unit_scale": 100,
        "input": daily["input"],
        "filters": daily["sources"]["ibm"],
        "counters": source["counters"],
        "owners": source["owners"],
        "split": "int(sha256(fh-v1|User),16) % 10 != 0",
        "examples_manifest": digest(EXAMPLES / "manifest.json"),
        "config": {
            "fallback": "pace_30d",
            "history": [30, 365],
            "methods": METHODS,
            "start_year": 2010,
            "as_of_in_history": False,
        },
        "folds": {},
        "net": {},
        "positive_only": {},
    }
    for year in VALIDATION:
        start = date(year, 1, 1)
        result["folds"][year] = (
            panel.select(
                train_mask(year).sum().alias("train"),
                validation_mask(year).sum().alias("validation"),
                ((pl.col("as_of") < start) & ~train_mask(year)).sum().alias("crossing_start"),
            )
            .collect()
            .row(0, named=True)
        )
        frame = (
            panel.filter(validation_mask(year))
            .select(
                "owner",
                "as_of",
                "target_start",
                "target_end",
                "history_days",
                "is_full_month",
                "forecast_horizon_days",
                "y",
                "y_gross",
                *METHODS,
                *("gross_" + m for m in METHODS),
            )
            .collect()
        )
        if (
            frame.select(
                pl.struct("owner", "as_of", "target_start", "target_end").is_duplicated().any()
            ).item()
            or (frame["target_start"] <= frame["as_of"]).any()
        ):
            raise ValueError("Duplicate or invalid validation keys")
        for full, kind in enumerate(("remaining", "next")):
            group = frame.filter(pl.col("is_full_month") == full)
            for section in ("net", "positive_only"):
                result[section][f"{year}_{kind}"] = score(
                    group, positive_only=section == "positive_only"
                )
        print(year, result["folds"][year], flush=True)
    for section in ("net", "positive_only"):
        result[section + "_summary"] = summary(list(result[section].values()))
    write_json(REPORTS / "validation.json", result)
    render(result, sber=False)
    print(result["net_summary"])
    return result
