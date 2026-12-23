from ..cli import run_experiment
from .evaluation import evaluate_saved
from .report import render
from .training import train


def main():
    run_experiment(
        "Compare GRU with frozen Sberbank MLP and CatBoost models",
        train=train,
        evaluate=evaluate_saved,
        render=render,
    )


if __name__ == "__main__":
    main()
