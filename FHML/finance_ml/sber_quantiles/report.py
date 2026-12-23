from ..files import REPORTS, output_file
from ..report import number
from .training import LEVELS

VARIANTS = {"full": "Все 360 дней", "split": "270 дней", "calibrated": "270 дней + калибровка"}
LABELS = {"remaining": "Остаток", "next": "Следующий блок"}


def count(n):
    return f"{n:,}".replace(",", " ")


def interval_table(lines, items):
    lines.extend(
        [
            "| Выборка | Цель | Покрытие | 95% интервал оценки | Ниже | Выше | Средняя ширина | Интервальная оценка |",
            "|---|---:|---:|---:|---:|---:|---:|---:|",
        ]
    )
    for label, stats in items:
        for level in LEVELS:
            row = stats[str(level)]
            low, high = row["coverage_ci95_pct"]
            lines.append(
                f"| {label} | {level}% | **{number(row['coverage_pct'])}%** | "
                f"{number(low)}–{number(high)}% | {number(row['below_pct'])}% | {number(row['above_pct'])}% | "
                f"{number(row['mean_width'])} | {number(row['interval_score'])} |"
            )
    lines.append("")


def render(result):
    scores = result["scores"]
    main = result["summary"]["full"]
    owners = scores["remaining"]["owners"]
    n = sum(v["rows"] for v in scores.values())
    lines = [
        "# Сбер · интервалы прогноза расходов",
        "",
        f"В центральный интервал 90% основной модели попало **{number(main['90']['coverage_pct'])}%** фактических сумм при равном весе двух горизонтов. "
        f"Если считать каждую дату отдельно, покрытие составило {number(main['90']['pooled_coverage_pct'])}%. "
        f"Всего проверено {count(n)} прогнозов для {count(owners)} клиентов.",
        "",
        "Интервал описывает будущую сумму расходов одного клиента. Покрытие показывает, как часто наблюдаемая сумма попадала между границами включительно. "
        "Колонка «95% интервал оценки» отражает неопределённость самого измеренного покрытия по клиентам. "
        "Ширина и ошибки указаны в [преобразованных единицах Сбера](https://ods.ai/competitions/sberbank-sirius-lesson/data).",
        "",
        "## Проверка на днях 360–539 после обучения на днях 0–359",
        "",
    ]
    interval_table(
        lines, [(LABELS[k], v["variants"]["full"]["intervals"]) for k, v in scores.items()]
    )
    lines.extend(
        [
            "«Ниже» и «Выше» — доли фактических сумм строго ниже нижней и строго выше верхней границ. "
            "Интервальная оценка складывается из ширины и штрафа за выход за границы. Штраф равен расстоянию до интервала, умноженному на 2 и делённому на долю допустимых промахов. "
            "При одинаковом уровне покрытия меньшее значение лучше.",
            "",
            "## Сравнение с калибровкой",
            "",
            "Каждый горизонт имеет вес 50%. Эффект поправки оценивается по двум последним вариантам с одними и теми же весами модели. "
            "У основной модели больше обучающих данных.",
            "",
        ]
    )
    interval_table(lines, [(VARIANTS[k], v) for k, v in result["summary"].items()])
    lines.extend(
        [
            "## Где чаще происходят промахи",
            "",
            "### Покрытие 90% по длине остатка",
            "",
            "| Дней | Все 360 дней | 270 дней | 270 дней + калибровка | Ниже, основная | Выше, основная | Средняя ширина, основная |",
            "|---|---:|---:|---:|---:|---:|---:|",
        ]
    )
    remaining = scores["remaining"]["variants"]
    for band, levels in remaining["full"]["lengths"].items():
        row = levels["90"]
        data = [number(remaining[k]["lengths"][band]["90"]["coverage_pct"]) + "%" for k in VARIANTS]
        lines.append(
            f"| {band} | "
            + " | ".join(data)
            + f" | {number(row['below_pct'])}% | {number(row['above_pct'])}% | {number(row['mean_width'])} |"
        )
    lines.extend(
        [
            "",
            "### Последние семь дней, интервал 90%",
            "",
            "Каждая строка охватывает все шесть блоков и всех клиентов. Столбец «Ноль ниже границы» показывает долю всех срезов основной модели, в которых фактический расход равен нулю, а нижняя граница положительна.",
            "",
            "| Дней | Все 360 дней | 270 дней | 270 дней + калибровка | Нулевой факт | Ноль ниже границы | Выше, основная |",
            "|---|---:|---:|---:|---:|---:|---:|",
        ]
    )
    for length in range(1, 8):
        row = remaining["full"]["by_day"][str(length)]["90"]
        data = [
            number(remaining[k]["by_day"][str(length)]["90"]["coverage_pct"]) + "%"
            for k in VARIANTS
        ]
        lines.append(
            f"| {length} | "
            + " | ".join(data)
            + f" | {number(row['zero_pct'])}% | {number(row['zero_below_pct'])}% | {number(row['above_pct'])}% |"
        )
    lines.extend(
        [
            "",
            "### Покрытие по целевым блокам",
            "",
            "| Запрос | Дни цели | 80% | 90% | 95% | 90% после калибровки |",
            "|---|---|---:|---:|---:|---:|",
        ]
    )
    for kind, group in scores.items():
        variants = group["variants"]
        for period, levels in variants["full"]["blocks"].items():
            cells = [number(levels[str(level)]["coverage_pct"]) + "%" for level in LEVELS]
            adj = variants["calibrated"]["blocks"][period]["90"]["coverage_pct"]
            lines.append(
                f"| {LABELS[kind]} | {period} | " + " | ".join(cells) + f" | {number(adj)}% |"
            )
    lines.extend(
        [
            "",
            "## Проверка квантилей основной модели",
            "",
            "Уровень квантили сопоставляется с долей фактов строго ниже прогноза и долей фактов не выше прогноза. "
            "Разница возникает при точных совпадениях, в частности при нулевых расходах. Потери по квантилям (pinball loss) рассчитаны после обратного преобразования.",
            "",
            "| Квантиль | Остаток, строго ниже | Остаток, не выше | Потери | Следующий, строго ниже | Следующий, не выше | Потери |",
            "|---|---:|---:|---:|---:|---:|---:|",
        ]
    )
    for a in result["config"]["alphas"]:
        cells = []
        for kind in LABELS:
            q = scores[kind]["variants"]["full"]["quantiles"][str(a)]
            cells.extend(
                [
                    number(q["strict_below_pct"]) + "%",
                    number(q["at_or_below_pct"]) + "%",
                    number(q["pinball"]),
                ]
            )
        lines.append(f"| {number(100 * a)}% | " + " | ".join(cells) + " |")
    lines.extend(
        [
            "",
            "## Условия эксперимента",
            "",
            "- CatBoost MultiQuantile одновременно оценивает семь квантилей. Границы 80%, 90% и 95% образуют пары 10/90, 5/95 и 2,5/97,5 процентиля. "
            "Медиана служит точечным прогнозом. Отрицательные оценки ограничены нулём, при пересечении квантили упорядочены.",
            f"- Обе модели используют по {result['config']['params']['iterations']} деревьев глубины {result['config']['params']['depth']}, "
            "22 признака, личный масштаб B и цель `log1p(Y/B)`. Параметры фиксированы до проверки. Квантили переводятся в исходные единицы по формуле `B × expm1(q)`.",
            f"- Основная модель обучена на {count(sum(result['models']['full']['fit'].values()))} примерах за дни 0–359. "
            f"Вторая модель обучена на {count(sum(result['models']['split']['fit'].values()))} примерах за дни 0–269. "
            "Её веса фиксированы перед калибровкой на днях 270–359. После калибровки эта модель не переобучается.",
            "- Поправки вычислены отдельно для четырёх диапазонов остатка и следующего блока. Для уровня p берём элемент с номером "
            "`ceil((n+1) × p)` в отсортированном ряду `max(L − z, z − U)`, где z — преобразованный факт. "
            "Вычитаем поправку из нижней границы и прибавляем к верхней. Сохраняем неотрицательность, медиану и вложенность интервалов.",
            "- Проверка охватывает все доступные срезы на днях 360–539. День расчёта исключён из истории и цели. "
            "Дни без записей после первого неполного блока принимаются за нулевые. Дни 540–729 и файл test остаются в резерве.",
            "- Для интервалов оценки покрытия выполнено 1 000 повторных выборок клиентов с возвращением. Все даты клиента сохраняются вместе. "
            "Зависимость между срезами и изменения поведения во времени ограничивают переносимость. Измеренное покрытие не гарантирует попадания для конкретного человека или будущего блока.",
            "",
        ]
    )
    for kind, group in scores.items():
        stats = group["variants"]["full"]
        lines.append(
            f"- {LABELS[kind]} — {count(group['rows'])} прогнозов. MAE медианы {number(stats['median_mae'])}. "
            f"Доля нулевых фактов {number(group['zero_target_pct'])}%. Строк с пересечением квантилей до обработки {count(group['raw_crossed_rows']['full'])}."
        )
    lines.extend(
        [
            "",
            "[Метрики, параметры, контрольные суммы и поправки](sber-quantiles.json) · [Воспроизведение](../README.md)",
            "",
        ]
    )
    with output_file(REPORTS / "sber-quantiles.md") as path:
        path.write_text("\n".join(lines), encoding="utf-8")
