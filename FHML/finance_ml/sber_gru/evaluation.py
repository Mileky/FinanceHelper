import hashlib
import json
from pathlib import Path

import numpy as np
import torch

from ..files import PACKAGE, REPORTS, digest, write_json
from ..metrics import evaluate, summary
from ..models import SEED
from ..sber import START, STOP
from ..sber_models.fit import CHUNK, load_models
from ..sber_models.panel import BLOCK, examples
from ..sber_models.score import RESAMPLES, UNIT, load_extended, relative_predictions
from .network import load
from .sequences import PAST_BLOCKS, history, key_bytes
from .training import THREADS, TRAIN_LOG, WEIGHTS, source

COMPARATORS = ("mlp", "catboost", "catboost_extended")
KINDS = ("remaining", "next")


@torch.inference_mode()
def rolling(network, tr, daily):
    panels = [examples(daily, START, STOP, remaining) for remaining in (True, False)]
    ratios = [np.full(len(p.y), np.nan) for p in panels]
    inputs = [torch.from_numpy(tr.apply(p.x)) for p in panels]
    for base in range(START, STOP, BLOCK):
        origin = base - PAST_BLOCKS * BLOCK
        seq = history(daily, origin, base + BLOCK - 1)
        states = network.states(torch.from_numpy(seq))
        for p, x, out in zip(panels, inputs, ratios, strict=True):
            idx = np.flatnonzero((p.as_of >= base) & (p.as_of < base + BLOCK))
            if len(idx):
                out[idx] = network.read(states, x[idx], p.owner[idx], p.as_of[idx], origin).numpy()
    values = []
    for p, r in zip(panels, ratios, strict=True):
        raw = p.scale * np.expm1(r)
        if not np.isfinite(raw).all():
            raise ValueError("Missing or non-finite GRU predictions")
        values.append(raw)
    return panels, values


def forecast_all(network, tr, daily):
    hashes = {kind: hashlib.sha256() for kind in KINDS}
    preds = {kind: [] for kind in KINDS}
    for start in range(0, len(daily), CHUNK):
        panels, values = rolling(network, tr, daily[start : start + CHUNK])
        for kind, p, raw in zip(KINDS, panels, values, strict=True):
            hashes[kind].update(key_bytes(p, start))
            preds[kind].append(raw)
        if (start + CHUNK) % 5000 == 0:
            print("GRU validation owners", start + CHUNK, flush=True)
    return {k: (np.concatenate(preds[k]), hashes[k].hexdigest()) for k in KINDS}


def paired(errors):
    delta = np.column_stack([errors[k] - errors["gru"] for k in COMPARATORS])
    rng = np.random.default_rng(SEED)
    draws = np.empty((RESAMPLES, len(COMPARATORS)))
    for i in range(RESAMPLES):
        draws[i] = delta[rng.integers(len(delta), size=len(delta))].mean(axis=0)
    intervals = np.quantile(draws, [0.025, 0.975], axis=0)
    return {
        name: {
            "mae_minus_gru": float(delta[:, j].mean()),
            "ci95": intervals[:, j].tolist(),
            "gru_owner_win_pct": float(100 * (delta[:, j] > 0).mean()),
        }
        for j, name in enumerate(COMPARATORS)
    }


def score(daily, kind, gru, estimators, extended, reference):
    remaining = kind == "remaining"
    y, previous, keys = relative_predictions(daily, remaining, estimators, extended)
    predictions, fingerprint = gru
    if keys != fingerprint or keys != reference["keys_and_targets_sha256"]:
        raise ValueError("Forecast keys or targets differ from the original Sberbank experiment")
    if len(predictions) != len(y) or not np.isfinite(predictions).all():
        raise ValueError("Incomplete GRU comparison")
    raw = {name: previous[name] for name in (*COMPARATORS, "pace_30d")}
    raw["gru"] = predictions
    del previous
    width = BLOCK - int(remaining)
    ends = np.arange(START + (1 if remaining else 2) * BLOCK, STOP + 1, BLOCK)
    owner = np.repeat(np.arange(len(daily)), width * len(ends))
    stop = np.tile(np.repeat(ends, width), len(daily))
    stats = evaluate(owner, stop, y, raw, UNIT)
    for name in (*COMPARATORS, "pace_30d"):
        if stats["scores"][name] != reference["all"]["scores"][name]:
            raise ValueError(f"{name} scores differ from reference")
    stats["scores"].pop("pace_30d")
    raw.pop("pace_30d")
    users, blocks = {}, {}
    for name, values in raw.items():
        if stats["scores"][name]["fallback_rows"]:
            raise ValueError(f"Incomplete predictions: {name}")
        errors = np.abs(y / UNIT - np.maximum(values / UNIT, 0))
        cells = errors.reshape(len(daily), len(ends), width).mean(axis=2)
        users[name] = cells.mean(axis=1)
        if not np.isclose(
            users[name].mean(), stats["scores"][name]["plan"]["macro_mae"], rtol=1e-10, atol=1e-10
        ):
            raise ValueError("Mismatch in owner aggregation")
        for end, value in zip(ends, cells.mean(axis=0), strict=True):
            blocks.setdefault(f"{end - BLOCK}-{end - 1}", {})[name] = float(value)
    return {
        "all": stats,
        "keys_and_targets_sha256": keys,
        "block_mae": blocks,
        "paired": paired(users),
    }, users


def evaluate_saved():
    torch.set_num_threads(THREADS)
    daily, plan, prior = source()
    run = json.loads(TRAIN_LOG.read_text())
    for key, value in json.loads(json.dumps(plan)).items():
        if run[key] != value:
            raise ValueError(f"Stale GRU training metadata: {key}")
    if run["refit"]["sha256"] != digest(WEIGHTS):
        raise ValueError("GRU weights have changed")
    estimators = load_models(prior["refit"])
    extended = load_extended(prior["extended"])
    network, tr = load(WEIGHTS)
    predictions = forecast_all(network, tr, daily)
    report = {
        **run,
        "unit": "transformed",
        "scores": {},
        "bootstrap": {"unit": "owner", "seed": SEED, "resamples": RESAMPLES},
        "reference_trees": {
            "catboost": prior["selection"]["iterations"],
            "catboost_extended": prior["extended"]["iterations"],
        },
    }
    for name in ("evaluation", "report", "__main__"):
        path = Path(__file__).with_name(name + ".py")
        report["source_sha256"][str(path.relative_to(PACKAGE))] = digest(path)
    errors = {}
    for kind in KINDS:
        group, users = score(
            daily, kind, predictions.pop(kind), estimators, extended, prior["scores"][kind]
        )
        report["scores"][kind] = group
        for name, values in users.items():
            errors[name] = errors.get(name, 0) + values / 2
        print(kind, group["all"]["rows"], "matched", flush=True)
    report["paired"] = paired(errors)
    report["summary"] = summary(list(report["scores"].values()))
    write_json(REPORTS / "sber-gru.json", report)
    print(report["summary"], flush=True)
    return report
