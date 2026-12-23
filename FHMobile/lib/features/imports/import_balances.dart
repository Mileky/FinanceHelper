import 'package:material_ui/material_ui.dart';

import '../../core/ui/balance_panel.dart';
import 'import_ui.dart';

String? balanceNote(ImportBalance a, bool actual) {
  final lines = [
    if (a.negative)
      if (a.after.startsWith('-'))
        'Отрицательный остаток'
      else
        actual
            ? 'В ходе импорта остаток был ниже нуля'
            : 'В ходе импорта возможен минус',
    if (a.reservedUsed != '0.00')
      '${actual ? 'Накопления уменьшились на' : 'Накопления могут уменьшиться на'} ${rub(a.reservedUsed)}',
  ];
  return lines.isEmpty ? null : lines.join('\n');
}

String _name(CalendarCatalog catalog, ImportBalance a) =>
    catalog.accounts[a.id]?.name ?? 'Счёт ${a.id}';

String importSummary(ImportImpact impact, CalendarCatalog catalog) => [
  if (impact.negative) 'Возможен отрицательный остаток по счетам.',
  if (impact.reserved) 'Сокращение накоплений потребует отдельного согласия.',
  if (impact.warnings.contains('BUDGET_EXCEEDED'))
    'Возможен перерасход бюджета.',
  for (final a in impact.accounts)
    [
      _name(catalog, a),
      '${rub(a.before)} → ${rub(a.after)}',
      'Изменение  ${signedAmount(a.change)}',
      ?balanceNote(a, false),
    ].join('\n'),
  'Весь пакет\nДоходы  ${rub(impact.income)}\nРасходы  ${rub(impact.expenses)}\nПереводы  ${rub(impact.transfers)}\nПоток денег  ${signedAmount(impact.cashFlow)}',
  'Всего по затронутым счетам\n${rub(impact.before)} → ${rub(impact.after)}',
].join('\n\n');

class ImportBalances extends StatelessWidget {
  const ImportBalances(
    this.impact,
    this.catalog, {
    this.actual = false,
    super.key,
  });
  final ImportImpact impact;
  final CalendarCatalog catalog;
  final bool actual;

  @override
  Widget build(BuildContext context) => Panel(
    children: [
      Text(
        actual ? 'Остатки после обработки' : 'Остатки по выписке',
        style: section,
      ),
      smallGap,
      Text(
        actual
            ? 'Только проведённые операции'
            : 'Проведённые и готовые операции всего пакета',
        style: hint,
      ),
      if (impact.negative) ...[
        smallGap,
        Text(
          actual
              ? 'В ходе импорта был отрицательный остаток.'
              : 'Возможен отрицательный остаток.',
          style: const TextStyle(color: danger, fontWeight: FontWeight.w700),
        ),
      ],
      for (final a in impact.accounts)
        BalancePanel(
          _name(catalog, a),
          a,
          warning: a.negative,
          note: balanceNote(a, actual),
        ),
      if (impact.accounts.length > 1) ...[
        smallGap,
        Metric('Всего до', rub(impact.before)),
        Metric('Изменение', signedAmount(impact.change)),
        Metric('Всего после', rub(impact.after)),
      ],
      if (!actual && impact.reserved) ...[
        smallGap,
        const Text(
          'Сокращение накоплений потребует отдельного согласия.',
          style: hint,
        ),
      ],
    ],
  );
}
