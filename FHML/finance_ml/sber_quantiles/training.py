import json
from pathlib import Path

from ..files import PACKAGE, REPORTS, digest, output_file, write_json
from ..sber import FOLDER, START
from ..sber_gru.sequences import sample
from ..sber_models.fit import CHUNK, INNER, PARAMS
from ..sber_models.panel import BLOCK, NAMES, SLICES
from ..sber_models.training import data

ROOT = FOLDER / "quantiles"
TRAIN_LOG = ROOT / "training.json"
ALPHAS = (0.025, 0.05, 0.1, 0.5, 0.9, 0.95, 0.975)
LEVELS = (80, 90, 95)
FITS = {"full": START, "split": INNER}
MODEL_PARAMS = {
    **PARAMS,
    "iterations": 160,
    "loss_function": "MultiQuantile:alpha=" + ",".join(map(str, ALPHAS)),
}
CONFIG = {
    "params": MODEL_PARAMS,
    "features": NAMES,
    "target": "log1p(Y/B)",
    "sampling_chunk": CHUNK,
    "dates_per_block_per_kind": SLICES,
    "block_days": BLOCK,
    "levels": LEVELS,
    "alphas": ALPHAS,
    "train_end_exclusive": FITS,
    "calibration": [INNER, START - 1],
    "correction": "split CQR on log1p scale by request kind and length band",
    "bands": [[1, 7], [8, 14], [15, 21], [22, 29], [30, 30]],
}


def source():
    daily, plan = data()
    for path in (
        Path(__file__),
        Path(__file__).with_name("__init__.py"),
        PACKAGE / "sber_gru" / "sequences.py",
    ):
        plan["source_sha256"][str(path.relative_to(PACKAGE))] = digest(path)
    plan.update(schema="sber-quantiles-v1", config=CONFIG)
    return daily, plan


def fit_one(daily, kind):
    from catboost import CatBoostRegressor

    stop = FITS[kind]
    rows = sample(daily[:, :stop], 0, stop)
    previous = REPORTS / "sber-gru.json"
    if previous.is_file():
        prior = json.loads(previous.read_text())
        ref = prior["refit" if kind == "full" else "selection"]
        if ref["training_keys_and_targets_sha256"] != rows.key_digest or rows.counts != ref["fit"]:
            raise ValueError("Training sample differs from the previous experiment")
    print("MultiQuantile", kind, "days 0 through", stop - 1, rows.counts, flush=True)
    x, y = rows.x, rows.labels
    record = {"fit": rows.counts, "training_keys_and_targets_sha256": rows.key_digest}
    del rows
    model = CatBoostRegressor(**MODEL_PARAMS)
    model.fit(x, y, verbose=20)
    path = ROOT / f"{kind}.cbm"
    with output_file(path) as tmp:
        model.save_model(str(tmp))
    record.update(file=str(path), sha256=digest(path), trace=model.get_evals_result())
    write_json(ROOT / f"{kind}.json", record)
    print("Saved", path, flush=True)
    return record


def load_model(record, kind):
    from catboost import CatBoostRegressor

    path = ROOT / f"{kind}.cbm"
    if record["sha256"] != digest(path):
        raise ValueError("Changed quantile model")
    model = CatBoostRegressor()
    model.load_model(str(path))
    if model.tree_count_ != MODEL_PARAMS["iterations"] or len(model.feature_names_) != len(NAMES):
        raise ValueError("Unexpected quantile model")
    return model


def train():
    daily, plan = source()
    write_json(ROOT / "plan.json", plan)
    fits = {k: fit_one(daily[:, :end], k) for k, end in FITS.items()}
    write_json(TRAIN_LOG, {**plan, "models": fits})
    return fits


if __name__ == "__main__":
    train()
