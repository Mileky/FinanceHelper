from collections import Counter
from datetime import date

import numpy as np
import polars as pl

from .features import History, period
from .files import (
    DAILY,
    EXAMPLES,
    EXTRA,
    FEATURES,
    digest,
    load_manifest,
    metadata,
    write_frame,
    write_json,
)

LAST_DEV_DAY = date(2016, 12, 31)
VALIDATION = (2015, 2016)


def train_mask(year):
    if year not in VALIDATION:
        raise ValueError("Only development folds may be requested")
    return pl.col("target_end") < date(year, 1, 1)


def validation_mask(year):
    if year not in VALIDATION:
        raise ValueError("Only development folds may be requested")
    return (pl.col("as_of") >= date(year, 1, 1)) & (pl.col("target_end") <= date(year, 12, 31))


def make_rows(daily, counters, groups=None):
    if "reserved" in daily and daily["reserved"].any():
        raise ValueError("Reserved owners are not development data")
    hist = History(daily)
    gross = History(daily, positive_only=True)
    shared = hist.shared()
    if groups is not None:
        shared.update(hist.category_features(groups))
    rows = []
    for remaining in (True, False):
        kind = "remaining" if remaining else "next"
        p = period(hist.dates, remaining)
        known, y = hist.label(p)
        _, yg = gross.label(p)
        why = np.select(
            [
                p.length == 0,
                p.stop > hist.dates[-1] + 1,
                ~known,
                hist.n < 30,
                ~np.isfinite(hist.scale),
            ],
            [1, 2, 3, 4, 5],
            default=0,
        )
        reasons = ("accepted", "empty", "outside", "censored", "short", "no_scale")
        for idx, n in enumerate(np.bincount(why, minlength=len(reasons))):
            counters[kind + "_" + reasons[idx]] += int(n)
        mask = why == 0
        if not mask.any():
            continue
        feats = hist.features(p, shared)
        raw = hist.simple(p)
        gross_raw = gross.simple(p)
        cols = {
            "owner": np.full(mask.sum(), hist.owner, np.int32),
            "as_of": hist.dates[mask],
            "target_start": p.start[mask],
            "target_end": p.stop[mask] - 1,
            "scale": hist.scale[mask],
            "y": y[mask],
            "y_ratio": y[mask] / hist.scale[mask],
            "y_gross": yg[mask],
        }
        for k, values in raw.items():
            cols[k] = values[mask]
            cols["gross_" + k] = gross_raw[k][mask]
        for k, v in feats.items():
            cols[k] = v[mask].astype(np.float64, copy=False)
        rows.append(pl.DataFrame(cols, nan_to_null=True))
    return pl.concat(rows) if rows else None


def build_examples(*, categories=True):
    load_manifest(DAILY)
    source = pl.scan_parquet(DAILY / "ibm.parquet")
    panel = source.filter(~pl.col("reserved"), pl.col("date") <= LAST_DEV_DAY).collect()
    groups = {}
    if categories:
        cats = (
            pl.scan_parquet(DAILY / "ibm_categories.parquet")
            .filter(pl.col("date") <= LAST_DEV_DAY)
            .join(panel.lazy().select("owner").unique(), on="owner", how="semi")
            .collect()
        )
        groups = cats.partition_by("owner", maintain_order=True, as_dict=True)
        empty = cats.clear()
    totals = Counter()
    files = []
    batch = []

    def flush():
        if batch:
            frame = pl.concat(batch)
            files.append(write_frame(EXAMPLES / f"part-{len(files):03d}.parquet", frame))
            batch.clear()

    for i, chunk in enumerate(panel.partition_by("owner", maintain_order=True), 1):
        category = groups.get((chunk["owner"][0],), empty) if categories else None
        rows = make_rows(chunk, totals, category)
        if rows is not None:
            batch.append(rows)
        if i % 32 == 0:
            flush()
        if i % 160 == 0:
            print("Feature panels:", i, flush=True)
    flush()
    if sum(totals.values()) != 2 * len(panel) or not files:
        raise ValueError("Example coverage did not reconcile")
    manifest = {
        **metadata(),
        "daily_manifest": digest(DAILY / "manifest.json"),
        "last_dev_day": str(LAST_DEV_DAY),
        "owners": panel["owner"].n_unique(),
        "features": FEATURES,
        "optional_features": EXTRA if categories else (),
        "counters": dict(totals),
        "files": files,
    }
    write_json(EXAMPLES / "manifest.json", manifest)
    print("Examples:", sum(f["rows"] for f in files), totals)
    return manifest


def development_data():
    m = load_manifest(EXAMPLES)
    if m["daily_manifest"] != digest(DAILY / "manifest.json") or tuple(m["features"]) != FEATURES:
        raise ValueError("Stale daily data or schema")
    return pl.scan_parquet([EXAMPLES / file["file"] for file in m["files"]])
