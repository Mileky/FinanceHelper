import hashlib
import json
from pathlib import Path

import numpy as np

from ..files import PACKAGE, REPORTS, digest, write_json
from ..metrics import evaluate, summary
from ..models import SEED
from ..sber import START, STOP, relative_rows
from .extended import EXTENDED, LOG, protocol
from .fit import CHUNK, PARAMS, load_models, predict
from .panel import BLOCK, examples
from .training import TRAIN_LOG, data

UNIT = 1000
RESAMPLES = 1000


def paired_deltas(errors):
    names = [k for k in errors if k != "mlp"]
    delta = np.column_stack([errors[name] - errors["mlp"] for name in names])
    rng = np.random.default_rng(SEED)
    draws = np.empty((RESAMPLES, len(names)))
    for i in range(RESAMPLES):
        idx = rng.integers(len(delta), size=len(delta))
        draws[i] = delta[idx].mean(axis=0)
    intervals = np.quantile(draws, [0.025, 0.975], axis=0)
    return {
        name: {
            "mae_minus_mlp": float(delta[:, j].mean()),
            "ci95": intervals[:, j].tolist(),
            "mlp_owner_win_pct": float(100 * (delta[:, j] > 0).mean()),
        }
        for j, name in enumerate(names)
    }


def load_extended(record):
    from catboost import CatBoostRegressor

    if record["protocol"] != protocol() or record["sha256"] != digest(EXTENDED):
        raise ValueError("Stale extended CatBoost model")
    model = CatBoostRegressor()
    model.load_model(str(EXTENDED))
    return model


def relative_predictions(daily, remaining, estimators, extended):
    period_count = (STOP - START) // BLOCK - int(not remaining)
    width = BLOCK - int(remaining)
    n = len(daily) * period_count * width
    raw = {}
    y = np.empty(n, np.int64)
    key_hash = hashlib.sha256()
    pos = 0
    for start in range(0, len(daily), CHUNK):
        batch = daily[start : start + CHUNK]
        p = examples(batch, START, STOP, remaining)
        u, end, actual, base, _ = relative_rows(batch, remaining)
        days = np.arange(START, START + period_count * BLOCK)
        if remaining:
            days = days[days % BLOCK != BLOCK - 1]
        if not (
            np.array_equal(p.owner, u)
            and np.array_equal(p.stop, end)
            and np.array_equal(p.y, actual)
            and np.array_equal(u, np.repeat(np.arange(len(batch)), len(days)))
            and np.array_equal(p.as_of, np.tile(days, len(batch)))
        ):
            raise ValueError("Sberbank baseline and model rows do not match")
        key_hash.update(
            np.column_stack([u + start, p.as_of, p.start, end, actual]).astype("<i8").tobytes()
        )
        base["by_horizon"] = base["pace_30d"] if remaining else base["mean_3m"]
        combined = {**base, **predict(estimators, p.x, p.scale)}
        ratio = extended.predict(p.x, thread_count=PARAMS["thread_count"])
        combined["catboost_extended"] = p.scale * np.expm1(ratio)
        if not np.isfinite(combined["catboost_extended"]).all():
            raise ValueError("Nonfinite extended CatBoost forecast")
        window = slice(pos, pos + len(actual))
        y[window] = actual
        for name, value in combined.items():
            if name not in raw:
                raw[name] = np.empty(n)
            raw[name][window] = value
        pos += len(actual)
    if pos != n:
        raise ValueError("Incomplete evaluation")
    return y, raw, key_hash.hexdigest()


def score_kind(daily, remaining, estimators, extended, control):
    y, raw, keys = relative_predictions(daily, remaining, estimators, extended)
    width = BLOCK - int(remaining)
    ends = np.arange(START + (1 if remaining else 2) * BLOCK, STOP + 1, BLOCK)
    owner = np.repeat(np.arange(len(daily)), width * len(ends))
    stop = np.tile(np.repeat(ends, width), len(daily))
    stats = evaluate(owner, stop, y, raw, UNIT)
    for field in ("rows", "owners", "owner_periods", "periods", "abs_target_sum"):
        if stats[field] != control[field]:
            raise ValueError(f"Different evaluation sample: {field}")
    for method, prior in control["scores"].items():
        if stats["scores"][method] != prior:
            raise ValueError(f"Baseline drift: {method}")
    by_owner = {}
    blocks = {}
    for name, pred in raw.items():
        filled = np.where(np.isfinite(pred), pred, raw["pace_30d"])
        diff = np.abs(y / UNIT - np.maximum(filled / UNIT, 0))
        cells = diff.reshape(len(daily), len(ends), width).mean(axis=2)
        by_owner[name] = cells.mean(axis=1)
        if not np.isclose(
            by_owner[name].mean(),
            stats["scores"][name]["plan"]["macro_mae"],
            rtol=1e-10,
            atol=1e-10,
        ):
            raise ValueError("Owner aggregation disagrees with macro MAE")
        for end, value in zip(ends, cells.mean(axis=0), strict=True):
            blocks.setdefault(f"{end - BLOCK}-{end - 1}", {})[name] = float(value)
    return {
        "all": stats,
        "block_mae": blocks,
        "keys_and_targets_sha256": keys,
        "paired": paired_deltas(by_owner),
    }, by_owner


def evaluate_saved():
    daily, plan = data()
    record = json.loads(TRAIN_LOG.read_text())
    for field, expected in json.loads(json.dumps(plan)).items():
        if record[field] != expected:
            raise ValueError(f"Training metadata mismatch ({field}). Retrain the Sberbank models.")
    estimators = load_models(record["refit"])
    extra = json.loads(LOG.read_text())
    extended = load_extended(extra)
    if extra["fit"] != record["refit"]["fit"]:
        raise ValueError("Training sample size changed")
    base_path = REPORTS / "sber.json"
    baseline = json.loads(base_path.read_text())
    results = {
        **record,
        "extended": extra,
        "baseline_sha256": digest(base_path),
        "scores": {},
        "unit": "transformed",
        "bootstrap": {"resamples": RESAMPLES, "unit": "owner", "seed": SEED},
    }
    for name in ("score", "report", "__main__"):
        path = Path(__file__).with_name(name + ".py")
        results["source_sha256"][str(path.relative_to(PACKAGE))] = digest(path)
    errors = {}
    for remaining, kind in ((True, "remaining"), (False, "next")):
        stats, per_user = score_kind(
            daily, remaining, estimators, extended, baseline["net"][kind]["all"]
        )
        results["scores"][kind] = stats
        for method, values in per_user.items():
            errors[method] = errors.get(method, 0) + values / 2
        print(kind, stats["all"]["rows"], "matched", flush=True)
    results["paired"] = paired_deltas(errors)
    results["summary"] = summary(list(results["scores"].values()))
    write_json(REPORTS / "sber-models.json", results)
    print(results["summary"], flush=True)
    return results
