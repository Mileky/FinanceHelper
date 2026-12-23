import argparse


def run_experiment(
    description,
    *,
    train,
    evaluate,
    render,
    evaluate_help="Verify and score saved weights without retraining",
):
    parser = argparse.ArgumentParser(description=description)
    parser.add_argument("--evaluate-only", action="store_true", help=evaluate_help)
    if not parser.parse_args().evaluate_only:
        train()
    render(evaluate())
