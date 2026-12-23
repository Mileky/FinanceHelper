from dataclasses import dataclass

import numpy as np

from .files import FEATURES, output_file

SEED = 42
BATCH = 8192
HIDDEN = 32
LEARNING_RATE = 0.003
L2 = 0.001
MAX_EPOCHS = 6


@dataclass
class Transform:
    median: np.ndarray
    center: np.ndarray
    spread: np.ndarray

    @classmethod
    def fit(cls, x):
        if not len(x) or np.isinf(x).any():
            raise ValueError("Empty or non-finite train matrix")
        stats = []
        for column in x.T:
            available = column[~np.isnan(column)]
            median = np.median(available) if available.size else 0
            filled = np.where(np.isnan(column), median, column)
            stats.append(
                (median, filled.mean(dtype=np.float64), filled.std(dtype=np.float64) or 1.0)
            )
        return cls(*np.asarray(stats, dtype=np.float32).T)

    def apply(self, x):
        n, w = x.shape
        z = np.empty((n, 2 * w), np.float32)
        for start in range(0, n, 65536):
            block = slice(start, start + 65536)
            missing = np.isnan(x[block])
            z[block, :w] = (np.where(missing, self.median, x[block]) - self.center) / self.spread
            z[block, w:] = missing
        return z


def fit_ridge(x, y, penalty=L2, *, transform=None):
    width = x.shape[1] * (2 if transform else 1) + 1
    gram = np.zeros((width, width))
    rhs = np.zeros(width)
    for start in range(0, len(x), 32768):
        block = slice(start, start + 32768)
        design = np.ones((len(x[block]), width))
        design[:, :-1] = transform.apply(x[block]) if transform else x[block]
        gram += design.T @ design
        rhs += design.T @ y[block]
    gram[:-1, :-1] += np.eye(width - 1) * len(x) * penalty
    coef = np.linalg.solve(gram, rhs)
    return {"coef": coef[:-1], "intercept": coef[-1:]}


def init_mlp(width, rng):
    def layer(n, m):
        return rng.normal(0, np.sqrt(2 / (n + m)), (n, m)).astype(np.float32)

    return {
        "w": layer(width, HIDDEN),
        "b": np.zeros(HIDDEN, np.float32),
        "v": layer(HIDDEN, 1)[:, 0],
        "offset": np.zeros(1, np.float32),
    }


def predict(params, x):
    if "coef" in params:
        return x @ params["coef"] + params["intercept"]
    return np.tanh(x @ params["w"] + params["b"]) @ params["v"] + params["offset"]


def gradients(params, x, y):
    hidden = np.tanh(x @ params["w"] + params["b"])
    e = hidden @ params["v"] + params["offset"] - y
    delta = np.sign(e) / len(y)
    inner = delta[:, None] * params["v"] * (1 - hidden**2)
    return float(np.abs(e).sum()), {
        "w": x.T @ inner,
        "b": inner.sum(axis=0),
        "v": hidden.T @ delta,
        "offset": delta.sum(keepdims=True),
    }


def fit_mlp(x, y, epochs, transform, validation=None):
    rng = np.random.default_rng(SEED)
    params = init_mlp(2 * x.shape[1], rng)
    first = {k: np.zeros_like(v) for k, v in params.items()}
    second = {k: np.zeros_like(v) for k, v in params.items()}
    step = 0
    trace = []
    for epoch in range(epochs):
        order = rng.permutation(len(y))
        loss = 0.0
        for start in range(0, len(x), BATCH):
            idx = order[start : start + BATCH]
            total, grad = gradients(params, transform.apply(x[idx]), y[idx])
            loss += total
            step += 1
            for key, deriv in grad.items():
                first[key] = 0.9 * first[key] + 0.1 * deriv
                second[key] = 0.999 * second[key] + 0.001 * deriv**2
                m = first[key] / (1 - 0.9**step)
                v = second[key] / (1 - 0.999**step)
                params[key] -= LEARNING_RATE * m / (np.sqrt(v) + 1e-8)
        row = {"epoch": epoch + 1, "train_online_mae": loss / len(y)}
        if validation is not None:
            vx, vy = validation
            row["inner_mae"] = float(np.abs(predict(params, vx) - vy).mean(dtype=np.float64))
        trace.append(row)
        print(row, flush=True)
    return params, trace


def save(path, transform, ridge, mlp):
    with output_file(path) as tmp, tmp.open("wb") as stream:
        np.savez(stream, names=FEATURES, **vars(transform), **ridge, **mlp)


def load(path):
    with np.load(path, allow_pickle=False) as archive:
        if tuple(archive["names"]) != FEATURES:
            raise ValueError("Unexpected feature order")
        t = Transform(*(archive[k] for k in ("median", "center", "spread")))
        return (
            t,
            {k: archive[k] for k in ("coef", "intercept")},
            {k: archive[k] for k in ("w", "b", "v", "offset")},
        )


def forecast(path, snapshot):
    if snapshot["status"] != "OK":
        return {"status": snapshot["status"], "result": snapshot.get("result")}
    t, ridge, mlp = load(path)
    x = t.apply(np.array([[snapshot["features"][k] for k in FEATURES]], dtype=np.float32))
    result = {"status": "OK"}
    for name, params in [("ridge", ridge), ("mlp", mlp)]:
        raw = float(predict(params, x)[0]) * snapshot["scale"]
        result[name] = {"raw": raw, "plan": max(0.0, raw)}
    return result
