import json
from pathlib import Path

import numpy as np
import torch

from ..files import PACKAGE, REPORTS, digest, write_json
from ..models import HIDDEN, SEED, Transform
from ..sber import FOLDER, START
from ..sber_models.fit import CHUNK, INNER
from ..sber_models.panel import BLOCK, NAMES, SLICES
from ..sber_models.training import data
from .network import WIDTH, DailyGRU, save
from .sequences import CHANNELS, PAST_BLOCKS, history, sample

ROOT = FOLDER / "gru"
WEIGHTS = ROOT / "weights.npz"
TRAIN_LOG = ROOT / "training.json"
REFERENCE = REPORTS / "sber-models.json"
BATCH = 256
THREADS = 2
RATES = (0.004,) * 5 + (0.001,) * 3
CLIP = 1.0


def source():
    daily, plan = data()
    prior = json.loads(REFERENCE.read_text())
    for name in ("input", "daily_sha256", "train", "validation", "seed", "config"):
        if prior[name] != json.loads(json.dumps(plan[name])):
            raise ValueError(f"Sberbank reference mismatch: {name}")
    for path, sha in prior["source_sha256"].items():
        if digest(PACKAGE / path) != sha:
            raise ValueError(f"Changed reference source {path}")
    for name in ("__init__", "sequences", "network", "training"):
        path = Path(__file__).with_name(name + ".py")
        plan["source_sha256"][str(path.relative_to(PACKAGE))] = digest(path)
    plan.update(
        schema="sber-gru-v1",
        reference_sha256=digest(REFERENCE),
        torch=str(torch.__version__),
        config={
            "channels": CHANNELS,
            "prior_blocks": PAST_BLOCKS,
            "tabular": NAMES,
            "target": "log1p(Y/B)",
            "loss": "MAE",
            "encoder": "unidirectional GRU, bias=False",
            "recurrent_units": WIDTH,
            "head_units": HIDDEN,
            "head_activation": "tanh",
            "device": "cpu",
            "threads": THREADS,
            "optimizer": "Adam",
            "rates": RATES,
            "clip": CLIP,
            "owners_per_update": BATCH,
            "sampling_chunk": CHUNK,
            "dates_per_block_and_request": SLICES,
            "inner": [INNER, START - 1],
            "selection": "minimum MAE on transformed inner targets",
        },
    )
    return daily, plan, prior


def batches(samples, sequence, order, tr):
    for start in range(0, len(order), BATCH):
        owners = order[start : start + BATCH]
        idx, local = samples.batch(owners)
        if not len(idx):
            continue
        yield (
            torch.from_numpy(sequence[owners]),
            torch.from_numpy(tr.apply(samples.x[idx])),
            local,
            samples.as_of[idx],
            torch.from_numpy(samples.labels[idx]),
        )


def epoch(net, samples, seq, order, tr, optimizer=None):
    net.train(optimizer is not None)
    loss_sum = 0.0
    total = 0
    with torch.set_grad_enabled(optimizer is not None):
        for daily, x, owners, t, y in batches(samples, seq, order, tr):
            if optimizer is not None:
                optimizer.zero_grad(set_to_none=True)
            out = net.read(net.states(daily), x, owners, t, 0)
            loss = (out - y).abs().mean()
            if optimizer is not None:
                loss.backward()
                torch.nn.utils.clip_grad_norm_(net.parameters(), CLIP, error_if_nonfinite=True)
                optimizer.step()
            loss_sum += loss.item() * len(y)
            total += len(y)
    if total != len(samples.labels) or not np.isfinite(loss_sum):
        raise ValueError("Invalid GRU epoch coverage or loss")
    return loss_sum / total


def histories(daily, stop):
    if stop > (PAST_BLOCKS + 2) * BLOCK:
        raise ValueError("Training range requires a rolling context")
    seq = np.empty((len(daily), stop - 1, len(CHANNELS)), np.float32)
    for i in range(0, len(daily), CHUNK):
        seq[i : i + CHUNK] = history(daily[i : i + CHUNK], 0, stop - 1)
    return seq


def fit(days, prior, *, epochs=None):
    selecting = epochs is None
    end = INNER if selecting else START
    refs = prior["selection" if selecting else "refit"]
    train = sample(days, 0, end)
    if train.counts != refs["fit"]:
        raise ValueError("Different training sample")
    tr = Transform.fit(train.x)
    log = {"fit": train.counts, "training_keys_and_targets_sha256": train.key_digest, "trace": []}
    if selecting:
        check = sample(days, end, START)
        if check.counts != refs["validation"]:
            raise ValueError("Different inner sample")
        log.update(validation=check.counts, validation_keys_and_targets_sha256=check.key_digest)
    else:
        with np.load(FOLDER / "models" / "ridge-mlp.npz", allow_pickle=False) as f:
            if not all(np.array_equal(val, f[key]) for key, val in vars(tr).items()):
                raise ValueError("Input statistics differ from the MLP run")
    print("GRU training", train.counts, flush=True)
    seq = histories(days, START)
    torch.manual_seed(SEED)
    rng = np.random.default_rng(SEED)
    net = DailyGRU()
    optimizer = torch.optim.Adam(net.parameters(), lr=RATES[0])
    for step, rate in enumerate(RATES[:epochs], 1):
        for group in optimizer.param_groups:
            group["lr"] = rate
        loss = epoch(net, train, seq[:, : end - 1], rng.permutation(len(days)), tr, optimizer)
        row = {"epoch": step, "lr": rate, "online_mae": loss}
        if selecting:
            row["inner_mae"] = epoch(net, check, seq, np.arange(len(days)), tr)
        log["trace"].append(row)
        print(row, flush=True)
    if selecting:
        log["epochs"] = min(log["trace"], key=lambda row: row["inner_mae"])["epoch"]
    else:
        save(WEIGHTS, net, tr)
        log.update(epochs=epochs, file=str(WEIGHTS), sha256=digest(WEIGHTS))
    return log


def train():
    torch.set_num_threads(THREADS)
    daily, plan, prior = source()
    write_json(ROOT / "plan.json", plan)
    train_days = daily[:, :START]
    selection = fit(train_days, prior)
    write_json(ROOT / "selection.json", selection)
    print("Refitting GRU from scratch for", selection["epochs"], "epochs", flush=True)
    refit = fit(train_days, prior, epochs=selection["epochs"])
    write_json(TRAIN_LOG, {**plan, "selection": selection, "refit": refit})
    print("Saved", WEIGHTS, flush=True)


if __name__ == "__main__":
    train()
