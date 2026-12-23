from ..cli import run_experiment
from .evaluation import evaluate_saved
from .report import render
from .training import train


def main():
    run_experiment(
        "Quantile forecasts on Sberbank 30-day periods",
        train=train,
        evaluate=evaluate_saved,
        render=render,
        evaluate_help="Recompute corrections and scores with frozen CatBoost models",
    )


if __name__ == "__main__":
    main()
