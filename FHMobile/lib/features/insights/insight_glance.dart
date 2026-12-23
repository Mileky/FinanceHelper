import 'insight_ui.dart';
import 'insights_screen.dart';

class InsightGlance extends StatefulWidget {
  const InsightGlance(this.api, this.calendar, this.open, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  final ValueChanged<Widget> open;
  @override
  State<InsightGlance> createState() => _InsightGlanceState();
}

class _InsightGlanceState extends State<InsightGlance> {
  late final outlook = widget.api.outlook();
  late final advice = widget.api.advicePage(null);
  @override
  Widget build(BuildContext context) => Material(
    color: Colors.white,
    clipBehavior: Clip.antiAlias,
    borderRadius: BorderRadius.circular(20),
    child: Column(
      children: [
        ListTile(
          leading: const Icon(Icons.insights_rounded, color: pine),
          title: const Text('Прогноз', style: section),
          trailing: const Icon(Icons.chevron_right_rounded, color: muted),
          subtitle: FutureBuilder(
            future: outlook,
            builder: (_, s) {
              if (!s.hasData) {
                return Text(
                  s.hasError ? 'Открыть для повторной проверки' : 'Считаем…',
                  style: hint,
                );
              }
              final m = s.requireData.months.last;
              final range = expenseRange(m);
              final parts = [
                if (Outlook.hasIncome(m)) 'Доходы ${money(m, "income")}',
                if (Outlook.chargesOnly(m))
                  'Только начисления по долгам ${money(m, "charges")}'
                else if (Outlook.knownExpensesOnly(m))
                  'Известные расходы ${money(m, "expenses")}'
                else if (Outlook.hasExpenses(m))
                  'Расходы ${money(m, "expenses")}',
              ];
              return Text(
                parts.isEmpty
                    ? 'Пока мало данных для оценки'
                    : [
                        '${monthName(m["month"])} · ${parts.join(" · ")}',
                        if (Outlook.knownExpensesOnly(m))
                          'Для прогноза покупок мало данных.',
                        if (range != null) 'Диапазон расходов · $range',
                      ].join('\n'),
                style: hint,
              );
            },
          ),
          onTap: () => widget.open(InsightsScreen(widget.api, widget.calendar)),
        ),
        const Divider(height: 1, color: mist, indent: 16, endIndent: 16),
        ListTile(
          leading: const Icon(Icons.lightbulb_outline_rounded, color: pine),
          title: const Text('Рекомендации', style: section),
          trailing: const Icon(Icons.chevron_right_rounded, color: muted),
          subtitle: FutureBuilder(
            future: advice,
            builder: (_, s) {
              final a = s.data?.items.where((v) => v.open).firstOrNull;
              return Text(
                a == null
                    ? 'Проверить план и возможные изменения'
                    : a.noSpareCash
                    ? 'После досрочного платежа не останется свободных денег'
                    : adviceName(a),
                style: hint,
              );
            },
          ),
          onTap: () => widget.open(
            InsightsScreen(widget.api, widget.calendar, advice: true),
          ),
        ),
      ],
    ),
  );
}
