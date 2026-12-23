import numpy as np
import torch
from torch import nn

from ..files import output_file
from ..models import HIDDEN, Transform
from ..sber_models.panel import NAMES
from .sequences import CHANNELS

WIDTH = 24


class DailyGRU(nn.Module):
    def __init__(self):
        super().__init__()
        self.encoder = nn.GRU(len(CHANNELS), WIDTH, bias=False)
        self.head = nn.Sequential(
            nn.Linear(WIDTH + 2 * len(NAMES), HIDDEN), nn.Tanh(), nn.Linear(HIDDEN, 1)
        )

    def states(self, seq):
        states, _ = self.encoder(seq.transpose(0, 1).contiguous())
        return states

    def read(self, states, tabular, owners, as_of, origin):
        time = as_of - origin - 1
        if time.min() < 0 or time.max() >= len(states):
            raise ValueError("Query outside GRU context")
        codes = states[time, owners]
        return self.head(torch.cat((codes, tabular), dim=1)).squeeze(1)


def save(path, network, transform):
    tensors = {k: v.detach().cpu().numpy() for k, v in network.state_dict().items()}
    with output_file(path) as tmp, tmp.open("wb") as stream:
        np.savez(stream, names=NAMES, channels=CHANNELS, **vars(transform), **tensors)


def load(path):
    network = DailyGRU()
    with np.load(path, allow_pickle=False) as f:
        if tuple(f["names"]) != NAMES or tuple(f["channels"]) != CHANNELS:
            raise ValueError("Unexpected GRU inputs")
        network.load_state_dict({k: torch.from_numpy(f[k]) for k in network.state_dict()})
        transform = Transform(*(f[k] for k in ("median", "center", "spread")))
    return network.eval(), transform
