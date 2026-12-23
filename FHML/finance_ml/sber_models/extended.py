from pathlib import Path

import numpy as np

from ..files import digest, output_file, write_json
from ..sber import START
from .fit import INNER, MAX_TREES, OUT, PARAMS, dataset
from .training import TRAIN_LOG, data

EXTENDED = OUT / "catboost-extended.cbm"
LOG = OUT / "extended.json"
LIMIT = 4 * MAX_TREES
PATIENCE = 25


def protocol():
    return {
        "limit": LIMIT,
        "patience": PATIENCE,
        "source_sha256": digest(Path(__file__)),
        "training_sha256": digest(TRAIN_LOG),
    }


def select(daily):
    from catboost import CatBoostRegressor

    x, y, _ = dataset(daily, 0, INNER)
    vx, vy, _ = dataset(daily, INNER, START)
    model = CatBoostRegressor(**PARAMS, iterations=LIMIT)
    model.fit(x, y, eval_set=(vx, vy), early_stopping_rounds=PATIENCE, use_best_model=True)
    trace = model.get_evals_result()
    steps = int(np.argmin(trace["validation"]["MAE"])) + 1
    print("Selected tree count with extended limit", steps, flush=True)
    return steps, trace


def extend():
    from catboost import CatBoostRegressor

    daily, _ = data()
    training = daily[:, :START]
    config = protocol()
    write_json(OUT / "extended-plan.json", config)
    steps, trace = select(training)
    x, y, counts = dataset(training, 0, START)
    model = CatBoostRegressor(**PARAMS, iterations=steps)
    model.fit(x, y)
    with output_file(EXTENDED) as tmp:
        model.save_model(str(tmp))
    write_json(
        LOG,
        {
            "protocol": config,
            "iterations": steps,
            "selection": trace,
            "fit": counts,
            "refit": model.get_evals_result(),
            "file": str(EXTENDED),
            "sha256": digest(EXTENDED),
        },
    )
    print("Extended model saved", flush=True)


if __name__ == "__main__":
    extend()
