import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/errors.dart';
import '../../core/network/models.dart';
import '../../core/ui/date_field.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import '../form_widgets.dart';

class BalanceScreen extends StatefulWidget {
  const BalanceScreen(this.api, this.account, this.calendar, {super.key});
  final FinanceApi api;
  final Account account;
  final BusinessCalendar calendar;

  @override
  State<BalanceScreen> createState() => _BalanceScreenState();
}

class _BalanceScreenState extends State<BalanceScreen> {
  late DateTime day = widget.calendar.today;
  Future<String>? balance;

  void select(DateTime date) => setState(() {
    day = date;
    balance = null;
  });

  @override
  Widget build(BuildContext context) {
    final a = widget.account;
    final today = widget.calendar.today;
    return Scaffold(
      appBar: AppBar(title: const Text('Баланс на дату')),
      body: Body(
        children: [
          Text(a.name, style: section),
          smallGap,
          Text(
            '${a.kind.label}${a.archived ? ' · В архиве' : ''}',
            style: hint,
          ),
          const SizedBox(height: 24),
          Label('Дата · ${widget.calendar.name}'),
          DateField(day, select, today: today, first: a.openingDate),
          Wrap(
            spacing: 8,
            children: [
              for (final (label, date) in [
                ('Сегодня', today),
                ('Вчера', DateTime(today.year, today.month, today.day - 1)),
                ('Начало учёта', a.openingDate),
              ])
                if (!date.isBefore(a.openingDate))
                  TextButton(
                    onPressed: day == date ? null : () => select(date),
                    child: Text(label),
                  ),
            ],
          ),
          gap,
          FutureBuilder<String>(
            future: balance ??= widget.api.historicalBalance(a.id, isoDay(day)),
            builder: (_, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const LinearProgressIndicator();
              }
              if (snapshot.hasError) {
                return Notice(
                  (snapshot.error as ApiError).message,
                  retry: () => select(day),
                );
              }
              final value = snapshot.requireData;
              return Panel(
                children: [
                  Text('На конец дня · ${localDay(day)}', style: hint),
                  smallGap,
                  Text(
                    rub(value),
                    style: title.copyWith(
                      color: value.startsWith('-') ? danger : pine,
                    ),
                  ),
                  if (value.startsWith('-')) ...[
                    smallGap,
                    const Text(
                      'Отрицательный остаток',
                      style: TextStyle(color: danger),
                    ),
                  ],
                  const Divider(height: 28),
                  Metric('Начальный остаток', rub(a.openingBalance)),
                  Text('На начало ${localDay(a.openingDate)}', style: hint),
                ],
              );
            },
          ),
          gap,
          const Text(
            'Учтены операции и корректировки за выбранный день и все предыдущие дни.',
            style: hint,
          ),
        ],
      ),
    );
  }
}
