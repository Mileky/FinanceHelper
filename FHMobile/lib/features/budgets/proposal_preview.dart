import 'package:material_ui/material_ui.dart';

import '../../core/network/budget_models.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import '../form_widgets.dart' show Metric, gap, hint, smallGap;
import 'budget_widgets.dart';

class ProposalPreview extends StatelessWidget {
  const ProposalPreview(
    this.proposal,
    this.limits, {
    required this.previous,
    required this.preserved,
    required this.changed,
    super.key,
  });

  final BudgetProposal proposal;
  final List<BudgetLimit> limits;
  final String? previous;
  final List<String> preserved;
  final bool changed;

  @override
  Widget build(BuildContext context) {
    final total = proposal.total!;
    final partial = proposal.forecast?.knownExpensesOnly == true;
    final delta = previous == null ? null : kopecks(total) - kopecks(previous!);
    return Scaffold(
      appBar: AppBar(title: const Text('Бюджет по прогнозу')),
      body: Body(
        children: [
          if (changed) ...[
            const Notice(
              'С момента просмотра прогноз изменился. Ниже показан новый расчёт.',
              error: false,
            ),
            gap,
          ],
          Panel(
            color: const Color(0xff103f39),
            children: [
              Text(
                monthName(proposal.month!),
                style: const TextStyle(color: Colors.white),
              ),
              smallGap,
              Text(rub(total), style: title.copyWith(color: Colors.white)),
              Text(
                partial
                    ? 'Известная часть расходов'
                    : 'Предложенный лимит на весь месяц',
                style: const TextStyle(color: Colors.white),
              ),
              if (partial) ...[
                smallGap,
                const Text(
                  'Для полного бюджета добавьте повседневные траты, которых ещё нет в календаре.',
                  style: TextStyle(color: Color(0xffffd6a8)),
                ),
              ],
              if (delta != null) ...[
                gap,
                Text(
                  delta == BigInt.zero
                      ? 'Совпадает с суммой в форме'
                      : 'На ${rub(fromKopecks(delta.abs()))} ${delta.isNegative ? "меньше" : "больше"}, чем в форме',
                  style: const TextStyle(
                    color: Color(0xffbcf3d9),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ],
          ),
          gap,
          Panel(
            children: [
              Text(
                partial ? 'Что вошло в сумму' : 'Как рассчитан лимит',
                style: section,
              ),
              smallGap,
              if (proposal.forecast case final f?) ...[
                Metric('Уже потрачено', rub(f.actual)),
                Metric('Ожидается до конца месяца', rub(f.remaining)),
                const Divider(color: mist),
                Text('Прогноз на ${localDay(f.asOf)}', style: hint),
                smallGap,
              ],
              Text(proposal.explanation, style: hint),
              const Text(
                'Погашение основного долга не входит в лимит.',
                style: hint,
              ),
            ],
          ),
          if (limits.isNotEmpty) ...[
            gap,
            Panel(
              children: [
                const Text('Лимиты по категориям', style: section),
                smallGap,
                for (final l in limits) ...[
                  Metric(l.category.name, rub(l.amount)),
                  LinearProgressIndicator(
                    value: kopecks(total) == BigInt.zero
                        ? 0
                        : (kopecks(l.amount) / kopecks(total))
                              .clamp(0, 1)
                              .toDouble(),
                    color: pine,
                    backgroundColor: mist,
                    minHeight: 6,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  smallGap,
                ],
                if (exceedsBudget(total, limits))
                  const Text(excessMessage, style: TextStyle(color: danger)),
              ],
            ),
          ],
          gap,
          if (preserved.isNotEmpty) ...[
            Text(
              'Останутся без изменений — ${preserved.join(", ")}.',
              style: hint,
            ),
            smallGap,
          ],
          const Text(
            'Заменим в форме общий лимит и суммы указанных категорий. Их можно изменить до сохранения. Утверждение бюджета выполняется отдельно.',
            style: hint,
          ),
          gap,
          Primary(
            partial ? 'Подставить известные расходы' : 'Подставить в форму',
            () => Navigator.pop(context, true),
            icon: Icons.edit_outlined,
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Оставить как есть'),
          ),
        ],
      ),
    );
  }
}
