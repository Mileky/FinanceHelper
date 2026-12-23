import io
import tarfile
from collections import Counter
from datetime import date

import polars as pl

from .files import DAILY, IBM, RAW, metadata, reserved, verify, write_frame, write_json

KEY = ["owner", "date"]
AMOUNTS = ["gross", "refunds", "purchases", "largest"]
EXCLUDE_MCC = ["4829", "6010", "6011", "6012", "6051", "6540"]
IBM_HEADER = "User,Card,Year,Month,Day,Time,Amount,Use Chip,Merchant Name,Merchant City,Merchant State,Zip,MCC,Errors?,Is Fraud?"


def batches(stream, size=32 * 1024**2):
    while block := stream.read(size):
        if not block.endswith(b"\n"):
            block += stream.readline()
        yield io.BytesIO(block)


def aggregate(events):
    v = pl.col("amount")
    return events.group_by(KEY).agg(
        v.clip(lower_bound=0).sum().alias("gross"),
        (-v.clip(upper_bound=0)).sum().alias("refunds"),
        (v > 0).sum().alias("purchases"),
        v.clip(lower_bound=0).max().alias("largest"),
    )


def ibm_chunk(part, counts):
    rows = pl.read_csv(
        part,
        has_header=False,
        columns=[0, 2, 3, 4, 6, 12, 13, 14],
        infer_schema=False,
        new_columns=["owner", "year", "month", "day", "money", "category", "error", "fraud"],
    )
    counts["all"] += rows.height
    for reason, keep in [
        ("outside", pl.col("year").cast(pl.Int32).is_between(2010, 2019)),
        ("error", pl.col("error").fill_null("").str.strip_chars() == ""),
        ("fraud", pl.col("fraud") == "No"),
        ("mcc", ~pl.col("category").is_in(EXCLUDE_MCC)),
    ]:
        n = rows.height
        rows = rows.filter(keep)
        counts[reason] += n - rows.height
    if not rows["money"].str.contains(r"^\$-?\d+\.\d{2}$").all():
        raise ValueError("Unexpected IBM amount precision")
    rows = rows.select(
        pl.col("owner").cast(pl.Int32),
        pl.date(*(pl.col(k).cast(pl.Int32) for k in ("year", "month", "day"))).alias("date"),
        pl.col("money")
        .str.slice(1)
        .str.replace(".", "", literal=True)
        .cast(pl.Int64)
        .alias("amount"),
        "category",
    )
    counts["zero"] += (rows["amount"] == 0).sum()
    counts["negative"] += (rows["amount"] < 0).sum()
    counts["positive"] += (rows["amount"] > 0).sum()
    return rows.filter(pl.col("amount") != 0)


def ibm_events(path, counts):
    with tarfile.open(path, mode="r|gz") as archive:
        for member in archive:
            if member.name != "card_transaction.v1.csv" or not member.isfile():
                continue
            with archive.extractfile(member) as f:
                if f.readline().decode().strip() != IBM_HEADER:
                    raise ValueError("IBM header changed")
                for i, chunk in enumerate(batches(f)):
                    yield ibm_chunk(chunk, counts)
                    if i % 10 == 0:
                        print("IBM", counts["all"], "rows", flush=True)
            return
    raise ValueError("IBM CSV missing from archive")


def complete_days(sparse, spans):
    grid = spans.with_columns(pl.date_ranges("start", "stop", interval="1d").alias("date")).explode(
        "date"
    )
    grid = grid.with_columns(
        pl.lit(True).alias("observed"), (pl.col("date") < pl.col("last_month")).alias("truth")
    )
    return (
        grid.drop("start", "stop", "last_month")
        .join(sparse, on=KEY, how="left", validate="1:1")
        .with_columns(pl.col(AMOUNTS).fill_null(0))
        .sort(KEY)
    )


def prepare_ibm():
    counts = Counter()
    ds, cs = [], []
    for rows in ibm_events(RAW / IBM, counts):
        if not len(rows):
            continue
        ds.append(aggregate(rows))
        cs.append(
            rows.filter(pl.col("amount") > 0).group_by(*KEY, "category").agg(pl.sum("amount"))
        )
    expected = {
        "all": 24386900,
        "outside": 7811827,
        "error": 262404,
        "fraud": 19138,
        "mcc": 711306,
        "zero": 25,
        "positive": 14782496,
        "negative": 799704,
    }
    if counts != expected:
        raise ValueError(f"Unexpected IBM counts: {counts}")
    sparse = (
        pl.concat(ds).group_by(KEY).agg(pl.sum("gross", "refunds", "purchases"), pl.max("largest"))
    )
    del ds
    spans = sparse.group_by("owner").agg(
        pl.col("date").min().dt.month_start().dt.offset_by("1mo").alias("start"),
        pl.col("date").max().dt.month_start().alias("last_month"),
        pl.lit(date(2019, 12, 31)).alias("stop"),
    )
    spans = spans.with_columns(pl.Series("reserved", [reserved(u) for u in spans["owner"]]))
    if spans.height != 1642 or spans["reserved"].sum() != 182:
        raise ValueError("Unexpected IBM user split")
    daily = complete_days(sparse, spans.filter(pl.col("start") <= pl.col("stop")))
    counts.update(
        {
            "owners": len(spans),
            "reserved": spans["reserved"].sum(),
            "no_history": len(spans) - daily["owner"].n_unique(),
            "unit_scale": 100,
        }
    )
    files = [write_frame(DAILY / "ibm.parquet", daily)]
    del daily, sparse
    cats = (
        pl.concat(cs)
        .group_by(*KEY, "category")
        .agg(pl.sum("amount"))
        .join(spans.select("owner", "start"), on="owner")
        .filter(pl.col("date") >= pl.col("start"))
        .drop("start")
        .sort(*KEY, "category")
    )
    files.append(write_frame(DAILY / "ibm_categories.parquet", cats))
    return counts, files


def prepare_external():
    for name, field, lo, hi, omit, scale, n, n_days, first, expected in [
        (
            "personal-budget-v4",
            "date",
            date(2022, 8, 1),
            date(2025, 2, 28),
            "business_expenses",
            1000,
            4464,
            924,
            date(2023, 8, 1),
            (559, 550),
        ),
        (
            "expenses-byn-v4",
            "date_time",
            date(2025, 2, 1),
            date(2025, 10, 31),
            "Loan given",
            100,
            778,
            232,
            date(2025, 6, 1),
            (148, 122),
        ),
    ]:
        raw = pl.read_csv(RAW / f"{name}.csv", infer_schema=False)
        if "currency" in raw and raw["currency"].unique().to_list() != ["BYN"]:
            raise ValueError("Mixed currencies")
        money = pl.col("amount").cast(pl.Decimal(20, 3)) * scale
        items = raw.select(
            pl.lit(0).alias("owner"),
            pl.col(field).str.slice(0, 10).str.to_date("%Y-%m-%d").alias("date"),
            money.cast(pl.Int64).alias("amount"),
            "category",
        ).filter(
            pl.col("date").is_between(lo, hi), pl.col("category") != omit, pl.col("amount") > 0
        )
        sparse = aggregate(items)
        if len(items) != n or len(sparse) != n_days:
            raise ValueError(f"Unexpected row counts for {name}")
        span = pl.DataFrame(
            {
                "start": [lo],
                "stop": [hi],
                "last_month": [date.max],
                "owner": [0],
                "reserved": [True],
            },
            schema_overrides={"owner": pl.Int32},
        )
        daily = complete_days(sparse, span)
        dates = daily.filter(pl.col("date") >= first)["date"]
        ends = dates.dt.month_end()
        counts = ((dates < ends).sum(), (ends < hi).sum())
        if counts != expected:
            raise ValueError(f"Unexpected target ranges for {name}")
        details = {
            "unit_scale": scale,
            "positive": len(items),
            "active_days": len(sparse),
            "first_as_of": str(first),
            "remaining": counts[0],
            "next": counts[1],
        }
        yield name, details, write_frame(DAILY / f"{name}.parquet", daily)


def prepare():
    hashes = verify()
    print("All checksums OK", flush=True)
    external = list(prepare_external())
    counts, files = prepare_ibm()
    write_json(
        DAILY / "manifest.json",
        {
            **metadata(),
            "input": hashes,
            "sources": {"ibm": dict(counts), **{src: s for src, s, _ in external}},
            "files": files + [obj for _, _, obj in external],
        },
    )
    print("Daily series:", counts, flush=True)
