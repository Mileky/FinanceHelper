import 'package:material_ui/material_ui.dart';

import '../../core/ui/landscape.dart';
import 'analytics_ui.dart';

class BalanceSummary extends StatelessWidget {
  const BalanceSummary(this.figures, {super.key});
  final Actuals figures;
  @override
  Widget build(BuildContext context) {
    final net = figures[Figure.net];
    Widget value(String label, Figure field, IconData icon, Color color) =>
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Icon(icon, size: 17, color: color),
                Text(
                  label,
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              rubFromKopecks(figures[field]),
              style: section.copyWith(fontSize: 17, color: Colors.white),
            ),
          ],
        );
    return ClipRRect(
      borderRadius: BorderRadius.circular(22),
      child: CustomPaint(
        painter: const Landscape(),
        child: Container(
          padding: const EdgeInsets.fromLTRB(19, 17, 19, 21),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xe0053532), Color(0xa507433f)],
              begin: Alignment.bottomLeft,
              end: Alignment.topRight,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Итог периода',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: .14),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: const Text(
                      'Факт',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                '${net > BigInt.zero ? '+' : ''}${rubFromKopecks(net)}',
                style: title.copyWith(color: Colors.white, fontSize: 29),
              ),
              const Divider(color: Color(0x47ffffff), height: 26),
              Wrap(
                spacing: 14,
                runSpacing: 10,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  value(
                    'Доходы',
                    Figure.income,
                    Icons.south_west_rounded,
                    const Color(0xffa5f2d5),
                  ),
                  value(
                    'Чистые расходы',
                    Figure.consumption,
                    Icons.north_east_rounded,
                    const Color(0xffffb785),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ReportDetails extends StatelessWidget {
  const ReportDetails(this.amounts, {super.key});
  final Actuals amounts;
  @override
  Widget build(BuildContext context) {
    Widget row(String label, Figure field, {Color color = ink}) =>
        Metric(label, rubFromKopecks(amounts[field]), color: color);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Panel(
          children: [
            const Text('Доходы и расходы', style: section),
            gap,
            row('Доходы', Figure.income, color: pine),
            row('Расходы до возвратов', Figure.expenses),
            row('Возвраты', Figure.refunds),
            row('Чистые расходы', Figure.consumption, color: orangeInk),
            row('Из них обязательные', Figure.necessary),
            row('Необязательные', Figure.optional),
            const Divider(),
            row(
              'Итог периода',
              Figure.net,
              color: amounts[Figure.net].isNegative ? danger : pine,
            ),
            smallGap,
            const Text(
              'Из доходов вычтены чистые расходы. Возвраты уменьшают расходы в месяце зачисления. Начальные остатки и сверки в итог не входят.',
              style: detail,
            ),
          ],
        ),
        gap,
        Panel(
          children: [
            const Text('Денежный поток', style: section),
            gap,
            row('Внешние поступления', Figure.cashIn),
            row('Внешние выплаты', Figure.cashOut),
            row(
              'Чистый поток',
              Figure.cashFlow,
              color: amounts[Figure.cashFlow].isNegative ? danger : pine,
            ),
            const Divider(),
            row('Переводы на счёт', Figure.transferIn),
            row('Переводы со счёта', Figure.transferOut),
            smallGap,
            const Text(
              'Переводы между своими счетами показаны отдельно. Они не меняют общий денежный поток.',
              style: detail,
            ),
          ],
        ),
        gap,
        Panel(
          children: [
            const Text('Кредиты и долги', style: section),
            gap,
            row('Покупки по кредитной карте', Figure.creditPurchases),
            row('Возвраты на кредитную карту', Figure.creditRefunds),
            const Divider(),
            row('Платежи по долгам', Figure.debtPayments),
            row('Основной долг', Figure.principal),
            row('Проценты', Figure.interest),
            row('Комиссии', Figure.fees),
            row('Штрафы', Figure.penalties),
            smallGap,
            const Text(
              'Покупка в кредит входит в расходы в день покупки. При погашении весь платёж входит в выплаты, а расходы увеличивают только проценты, комиссии и штрафы.',
              style: detail,
            ),
          ],
        ),
      ],
    );
  }
}

class MonthlyTable extends StatelessWidget {
  const MonthlyTable(this.months, this.open, {super.key});
  final List<ReportMonth> months;
  final ValueChanged<ReportMonth> open;
  @override
  Widget build(BuildContext context) => Panel(
    children: [
      const Text('По месяцам', style: section),
      smallGap,
      const Text('Выберите месяц для подробного отчёта.', style: detail),
      gap,
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          headingRowHeight: 42,
          dataRowMinHeight: 48,
          dataRowMaxHeight: 72,
          horizontalMargin: 6,
          columnSpacing: 18,
          showCheckboxColumn: false,
          headingRowColor: const WidgetStatePropertyAll(mist),
          columns: [
            for (final name in [
              'Месяц',
              'Доходы',
              'Чистые расходы',
              'Итог',
              'Поток',
            ])
              DataColumn(
                label: Text(name, style: bold),
                numeric: name != 'Месяц',
              ),
          ],
          rows: [
            for (final m in months.reversed)
              DataRow(
                onSelectChanged: (_) => open(m),
                cells: [
                  DataCell(
                    Text(
                      '${shortMonth(m.date)} ${m.date.year}',
                      style: bold.copyWith(color: pine),
                    ),
                  ),
                  for (final key in [
                    Figure.income,
                    Figure.consumption,
                    Figure.net,
                    Figure.cashFlow,
                  ])
                    DataCell(
                      Text(
                        rubFromKopecks(m.actual[key]),
                        style: TextStyle(
                          color: m.actual[key].isNegative ? danger : ink,
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    ],
  );
}
