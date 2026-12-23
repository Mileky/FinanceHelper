from ..cli import run_experiment
from .extended import extend
from .report import render
from .score import evaluate_saved
from .training import train


def train_all():
    train()
    extend()


def main():
    run_experiment(
        "Local Sberbank 30-day model comparison",
        train=train_all,
        evaluate=evaluate_saved,
        render=render,
    )


if __name__ == "__main__":
    main()
