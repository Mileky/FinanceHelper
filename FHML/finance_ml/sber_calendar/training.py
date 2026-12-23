import hashlib
import json
from importlib.metadata import version
from pathlib import Path

import numpy as np

from ..files import PACKAGE, REPORTS, digest, output_file, write_json
from ..models import SEED
from ..sber import FOLDER, START, STOP
from ..sber_models.extended import LIMIT
from ..sber_models.fit import CHUNK, INNER, PARAMS
from ..sber_models.panel import SLICES
from ..sber_models.training import data
from ..sber_quantiles.training import LEVELS, MODEL_PARAMS
from .panel import FEATURES, LENGTHS, SHIFTS, examples, phases

ROOT = FOLDER / "calendar"
PLAN = ROOT / "plan.json"
REPORT = REPORTS / "sber-calendar.json"
SPLITS = {"validation": (START, STOP), "replay": (STOP, 730)}
FITS = {"point": START, "full": START, "split": INNER}
POINT = {**PARAMS, "iterations": LIMIT}
KINDS = ("remaining", "next")
DAYS = (28, 29, 30, 31)


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def protocol(origin):
    plan = {
        "schema": "sber-calendar-v2",
        "seed": SEED,
        "catboost": version("catboost"),
        "numpy": np.__version__,
        "input": origin["input"],
        "development_sha256": origin["daily_sha256"],
        "sources": {
            str(p.relative_to(PACKAGE)): digest(p)
            for p in (
                Path(__file__),
                Path(__file__).with_name("panel.py"),
                PACKAGE / "sber_models/panel.py",
                PACKAGE / "sber_models/fit.py",
                PACKAGE / "sber_quantiles/training.py",
            )
        },
        "features": FEATURES,
        "calendar": LENGTHS.tolist(),
        "train_shifts": SHIFTS,
        "eval_shift": 0,
        "sample_per_month_per_grid_per_kind": SLICES // len(SHIFTS),
        "chunk": CHUNK,
        "target": "log1p(Y/B), B in 30-day equivalents",
        "fit_end_exclusive": FITS,
        "point": POINT,
        "quantiles": MODEL_PARAMS,
        "calibration": [INNER, START - 1],
        "levels": LEVELS,
        "bands": ["1-7", "8-14", "15-21", "22-30", "next"],
        "evaluation_half_open": SPLITS,
        "controls": ["v1", "v1_scaled", "v2"],
        "legacy_adapter": "round remaining fraction to 30 days, clip positive to 1..29; next 30; scale by real/adapter horizon",
        "metrics": "matched queries; dates within target then targets within owner then owners then equal horizons; pooled WAPE",
        "primary": "CatBoost MAE; full and split MultiQuantile 80/90/95 coverage, width and interval score; split CQR",
        "uncertainty": "1000 paired owner resamples; 95% percentile interval",
    }
    return json.loads(json.dumps(plan))


def dataset(daily, hi):
    phase = phases(len(daily))
    rng = np.random.default_rng(SEED)
    keys = hashlib.sha256()
    counts = {k: {str(d): 0 for d in DAYS} for k in KINDS}
    xs, ys = [], []
    for offset in range(0, len(daily), CHUNK):
        batch = slice(offset, offset + CHUNK)
        for shift in SHIFTS:
            for name in KINDS:
                p = examples(
                    daily[batch, :hi], phase[batch] + shift, 0, hi, name == "remaining", rng=rng
                )
                xs.append(p.x)
                ys.append(np.log1p(p.y / p.scale).astype(np.float32))
                keys.update(
                    np.column_stack((p.owner + offset, p.as_of, p.start, p.stop, p.y))
                    .astype("<i8")
                    .tobytes()
                )
                for d in DAYS:
                    counts[name][str(d)] += int((p.month_days == d).sum())
    x, y = np.concatenate(xs), np.concatenate(ys)
    if not len(y) or not np.isfinite(y).all() or x.shape != (len(y), len(FEATURES)):
        raise ValueError("Invalid training matrix")
    return x, y, {"rows": len(y), "counts": counts, "keys_targets_sha256": keys.hexdigest()}


def load(name):
    from catboost import CatBoostRegressor

    info = read(ROOT / f"{name}.json")
    path = ROOT / f"{name}.cbm"
    if (
        info["plan_sha256"] != digest(PLAN)
        or info["sha256"] != digest(path)
        or info["file"] != str(path)
    ):
        raise ValueError(f"Stale calendar model: {name}")
    model = CatBoostRegressor()
    model.load_model(str(path))
    params = POINT if name == "point" else MODEL_PARAMS
    if model.tree_count_ != params["iterations"] or len(model.feature_names_) != len(FEATURES):
        raise ValueError("Unexpected calendar model shape")
    return model, info


def train():
    from catboost import CatBoostRegressor

    daily, origin = data()
    plan = protocol(origin)
    if PLAN.exists() and read(PLAN) != plan:
        raise ValueError("Calendar plan changed. Archive data/sber/calendar before training again.")
    if not PLAN.exists():
        write_json(PLAN, plan)
    for end in (START, INNER):
        sample = None
        for name, stop in FITS.items():
            if end != stop:
                continue
            if (ROOT / f"{name}.json").exists():
                load(name)
                print("Verified", name, flush=True)
                continue
            if sample is None:
                sample = dataset(daily[:, :end], end)
            x, y, stats = sample
            print(name, "training days", 0, end - 1, stats, flush=True)
            model = CatBoostRegressor(**(POINT if name == "point" else MODEL_PARAMS))
            model.fit(x, y, verbose=40)
            path = ROOT / f"{name}.cbm"
            with output_file(path) as tmp:
                model.save_model(str(tmp))
            write_json(
                ROOT / f"{name}.json",
                {
                    "plan_sha256": digest(PLAN),
                    "file": str(path),
                    "sha256": digest(path),
                    "fit": stats,
                    "trace": model.get_evals_result(),
                },
            )
            print("Saved", path, flush=True)
            del x, y, model
        del sample


if __name__ == "__main__":
    train()
