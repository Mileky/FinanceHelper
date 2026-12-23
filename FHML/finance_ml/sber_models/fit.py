import numpy as np

from .. import models
from ..files import digest, output_file
from ..sber import FOLDER, START
from .panel import NAMES, SLICES, examples

INNER = 270
CHUNK = 500
MAX_TREES = 80
OUT = FOLDER / "models"
PARAMS = dict(
    loss_function="MAE",
    depth=6,
    learning_rate=0.1,
    thread_count=4,
    random_seed=models.SEED,
    allow_writing_files=False,
    verbose=False,
)
CONFIG = {
    "schema": "sber-30d-v1",
    "features": NAMES,
    "target": "log1p(Y/B)",
    "sample_per_block_kind": SLICES,
    "owners_per_batch": CHUNK,
    "early_stop": "minimum MAE on transformed targets",
    "inner": [INNER, START - 1],
    "ridge": {"l2": models.L2, "loss": "MSE"},
    "catboost": {**PARAMS, "max_trees": MAX_TREES},
    "mlp": {
        "hidden": models.HIDDEN,
        "activation": "tanh",
        "loss": "MAE",
        "optimizer": "Adam",
        "lr": models.LEARNING_RATE,
        "batch": models.BATCH,
        "max_epochs": models.MAX_EPOCHS,
    },
}


def dataset(daily, lo, hi):
    batches = []
    targets = []
    counts = {"remaining": 0, "next": 0}
    rng = np.random.default_rng(models.SEED)
    for start in range(0, len(daily), CHUNK):
        for remaining, kind in ((True, "remaining"), (False, "next")):
            panel = examples(daily[start : start + CHUNK], lo, hi, remaining, rng=rng)
            batches.append(panel.x)
            targets.append(panel.labels())
            counts[kind] += len(panel.y)
    x, y = np.concatenate(batches), np.concatenate(targets)
    if not len(x) or not np.isfinite(y).all():
        raise ValueError("Invalid training rows")
    print("Sberbank days", lo, hi - 1, counts, flush=True)
    return x, y, counts


def choose_steps(daily):
    from catboost import CatBoostRegressor

    x, y, counts = dataset(daily, 0, INNER)
    vx, vy, validation = dataset(daily, INNER, START)
    tr = models.Transform.fit(x)
    _, trace = models.fit_mlp(x, y, models.MAX_EPOCHS, tr, (tr.apply(vx), vy))
    epochs = min(trace, key=lambda row: row["inner_mae"])["epoch"]
    print("Fitting CatBoost on inner fold", flush=True)
    trees = CatBoostRegressor(**PARAMS, iterations=MAX_TREES)
    trees.fit(x, y, eval_set=(vx, vy), use_best_model=True)
    log = trees.get_evals_result()
    best = int(np.argmin(log["validation"]["MAE"])) + 1
    print("Selected", epochs, "epochs and", best, "trees", flush=True)
    return {
        "fit": counts,
        "validation": validation,
        "epochs": epochs,
        "iterations": best,
        "mlp_trace": trace,
        "catboost_trace": log,
    }


def refit(daily, steps):
    from catboost import CatBoostRegressor

    x, y, counts = dataset(daily, 0, START)
    tr = models.Transform.fit(x)
    ridge = models.fit_ridge(x, y, transform=tr)
    mlp, trace = models.fit_mlp(x, y, steps["epochs"], tr)
    print("Refitting CatBoost", flush=True)
    trees = CatBoostRegressor(**PARAMS, iterations=steps["iterations"])
    trees.fit(x, y)
    weights = OUT / "ridge-mlp.npz"
    booster = OUT / "catboost.cbm"
    with output_file(weights) as tmp, tmp.open("wb") as stream:
        np.savez(stream, names=NAMES, **vars(tr), **ridge, **mlp)
    with output_file(booster) as tmp:
        trees.save_model(str(tmp))
    return {
        "fit": counts,
        "mlp_trace": trace,
        "catboost_trace": trees.get_evals_result(),
        "weights": {str(path): digest(path) for path in (weights, booster)},
    }


def load_models(artifacts):
    from catboost import CatBoostRegressor

    for path in (OUT / "ridge-mlp.npz", OUT / "catboost.cbm"):
        if artifacts["weights"].get(str(path)) != digest(path):
            raise ValueError(f"Stale model artifact: {path}")
    with np.load(OUT / "ridge-mlp.npz", allow_pickle=False) as archive:
        if tuple(archive["names"]) != NAMES:
            raise ValueError("Invalid relative-day feature order")
        tr = models.Transform(*(archive[k] for k in ("median", "center", "spread")))
        ridge = {k: archive[k] for k in ("coef", "intercept")}
        mlp = {k: archive[k] for k in ("w", "b", "v", "offset")}
    trees = CatBoostRegressor()
    trees.load_model(str(OUT / "catboost.cbm"))
    return tr, ridge, mlp, trees


def predict(estimators, x, scale):
    tr, ridge, mlp, trees = estimators
    z = tr.apply(x)
    raw = {
        "ridge": models.predict(ridge, z),
        "mlp": models.predict(mlp, z),
        "catboost": trees.predict(x, thread_count=PARAMS["thread_count"]),
    }
    result = {}
    for name, value in raw.items():
        amount = scale * np.expm1(value.astype(np.float64))
        if not np.isfinite(amount).all():
            raise ValueError(f"Nonfinite {name} forecast")
        result[name] = amount
    return result
