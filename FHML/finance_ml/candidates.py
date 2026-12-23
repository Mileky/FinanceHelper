from datetime import date
from pathlib import Path

import numpy as np
import polars as pl

from . import models
from .examples import VALIDATION, development_data, train_mask, validation_mask
from .files import EXAMPLES, FEATURES, REPORTS, digest, metadata, write_json
from .metrics import evaluate, summary
from .report import render_models

MODELS = Path("data/models")
CONFIG = {
    "seed": models.SEED,
    "features": FEATURES,
    "target": "y_ratio",
    "ridge": {"loss": "mse", "l2": models.L2, "penalize_intercept": False},
    "mlp": {
        "hidden": models.HIDDEN,
        "activation": "tanh",
        "loss": "mae",
        "epochs": models.MAX_EPOCHS,
        "optimizer": "adam",
        "lr": models.LEARNING_RATE,
        "batch": models.BATCH,
        "early_stopping": "lowest MAE in final six months of training",
    },
    "missing": "training median, standardization, binary masks",
    "comparators": ["pace_30d", "by_horizon"],
    "unit": "USD",
}


def training_matrix(panel, mask):
    rows = panel.filter(mask)
    count = rows.select(pl.len()).collect().item()
    if not count:
        raise ValueError("Empty training fold")
    x = np.empty((count, len(FEATURES)), dtype=np.float32)
    y = np.empty(count, dtype=np.float32)
    pos = 0
    data = rows.select(pl.col((*FEATURES, "y_ratio")).cast(pl.Float32))
    for block in data.collect_batches(chunk_size=65536, maintain_order=True, engine="streaming"):
        end = pos + len(block)
        x[pos:end] = block.select(FEATURES).to_numpy()
        y[pos:end] = block["y_ratio"].to_numpy()
        pos = end
    if pos != count:
        raise ValueError("Inconsistent row count")
    return models.Transform.fit(x), x, y


def validation_matrix(panel, mask, transform, *, evaluation=False):
    keys = ["owner", "as_of", "target_end", "is_full_month", "scale", "y", "mean_3m", "pace_30d"]
    frame = (
        panel.filter(mask)
        .select(
            pl.col(FEATURES).cast(pl.Float32),
            pl.col("y_ratio").cast(pl.Float32),
            *[k for k in keys if k not in FEATURES and evaluation],
        )
        .collect(engine="streaming")
    )
    if frame.is_empty():
        raise ValueError("Empty validation fold")
    x = frame.select(FEATURES).to_numpy()
    return (
        transform.apply(x),
        frame["y_ratio"].to_numpy(),
        frame.select(keys) if evaluation else None,
    )


def choose_epoch(panel, year):
    cutoff = date(year - 1, 7, 1)
    t, x, y = training_matrix(panel, pl.col("target_end") < cutoff)
    vx, vy, _ = validation_matrix(panel, (pl.col("as_of") >= cutoff) & train_mask(year), t)
    _, log = models.fit_mlp(x, y, models.MAX_EPOCHS, t, (vx, vy))
    best = min(log, key=lambda row: row["inner_mae"])
    return {
        "start": str(cutoff),
        "fit": len(y),
        "stop": len(vy),
        "trace": log,
        "selected": best["epoch"],
    }


def train(panel, year, epochs):
    t, x, y = training_matrix(panel, train_mask(year))
    ridge = models.fit_ridge(x, y, transform=t)
    mlp, log = models.fit_mlp(x, y, epochs, t)
    path = MODELS / f"development-{year}.npz"
    models.save(path, t, ridge, mlp)
    return {"rows": len(y), "trace": log, "file": str(path), "sha256": digest(path)}


def score_models(panel, year, artifact):
    path = Path(artifact["file"])
    if digest(path) != artifact["sha256"]:
        raise ValueError("Changed weights")
    t, ridge, mlp = models.load(path)
    x, _, frame = validation_matrix(panel, validation_mask(year), t, evaluation=True)
    by_name = {}
    for name, p in (("ridge", ridge), ("mlp", mlp)):
        ratio = np.concatenate(
            [models.predict(p, x[i : i + 65536]) for i in range(0, len(x), 65536)]
        )
        if not np.isfinite(ratio).all():
            raise ValueError("Model produced a non-finite forecast")
        by_name[name] = ratio * frame["scale"].to_numpy()
    frame = frame.with_columns(**by_name)
    results = {}
    for full, kind in enumerate(("remaining", "next")):
        part = frame.filter(pl.col("is_full_month") == full)
        pace = part["pace_30d"].to_numpy()
        mean = part["mean_3m"].to_numpy()
        raw = {
            "pace_30d": pace,
            "by_horizon": mean if full else pace,
            "ridge": part["ridge"].to_numpy(),
            "mlp": part["mlp"].to_numpy(),
        }
        results[f"{year}_{kind}"] = {
            "all": evaluate(
                part["owner"].to_numpy(),
                part["target_end"].to_numpy(),
                part["y"].to_numpy(),
                raw,
                100,
            )
        }
    return results


def run_models():
    panel = development_data()
    plan = {
        **metadata(),
        "config": CONFIG,
        "examples_manifest": digest(EXAMPLES / "manifest.json"),
        "folds": VALIDATION,
    }
    write_json(MODELS / "plan.json", plan)
    report = {**plan, "training": {}, "scores": {}}
    for year in VALIDATION:
        print("Inner fold", year, flush=True)
        inner = choose_epoch(panel, year)
        print("Refit", year, flush=True)
        fitted = train(panel, year, inner["selected"])
        report["training"][year] = {"inner": inner, "refit": fitted}
        report["scores"].update(score_models(panel, year, fitted))
    report["summary"] = summary(list(report["scores"].values()))
    write_json(REPORTS / "models.json", report)
    render_models(report)
    print(report["summary"])
    return report
