import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/date_field.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';

BigInt availablePart(Allocation part) =>
    kopecks(part.amount) - kopecks(part.refunded ?? '0.00');

BigInt refundable(Operation purchase) =>
    purchase.allocations.fold(BigInt.zero, (sum, p) => sum + availablePart(p));

class RefundScreen extends StatefulWidget {
  const RefundScreen(
    this.api,
    this.purchase,
    this.accounts,
    this.calendar, {
    super.key,
  });
  final FinanceApi api;
  final Operation purchase;
  final List<Account> accounts;
  final BusinessCalendar calendar;

  @override
  State<RefundScreen> createState() => _RefundScreenState();
}

class _RefundScreenState extends State<RefundScreen> {
  Operation get purchase => widget.purchase;
  final form = GlobalKey<FormState>();
  final total = TextEditingController();
  final note = TextEditingController();
  late final parts = {
    for (final p in purchase.allocations)
      if (availablePart(p) > BigInt.zero) p: TextEditingController(),
  };
  late Account? target = widget.accounts
      .where((a) => a.id == purchase.accountId)
      .firstOrNull;
  late DateTime date = widget.calendar.today;
  String? error;

  bool get split => purchase.allocations.length > 1;
  DateTime get first {
    final opening = target?.openingDate;
    return opening != null && opening.isAfter(purchase.date)
        ? opening
        : purchase.date;
  }

  @override
  void dispose() {
    for (final c in [total, note, ...parts.values]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> choose() async {
    final account = await pickAccount(
      context,
      widget.accounts,
      heading: 'Куда вернуть деньги',
      selected: target?.id,
    );
    if (account != null && mounted) setState(() => target = account);
  }

  void fill() => setState(() {
    total.text = fromKopecks(refundable(purchase)).replaceAll('.', ',');
    for (final row in parts.entries) {
      row.value.text = fromKopecks(availablePart(row.key)).replaceAll('.', ',');
    }
    error = null;
  });

  String? valueFor(Allocation part) {
    final text = parts[part]!.text.trim();
    return text.isEmpty ? '0.00' : decimal(text);
  }

  String get progress {
    var sum = BigInt.zero;
    for (final p in parts.keys) {
      final value = valueFor(p);
      if (value == null || value.startsWith('-')) {
        return 'Проверьте суммы частей';
      }
      sum += kopecks(value);
    }
    final value = decimal(total.text);
    return 'Распределено  ${rub(fromKopecks(sum))}${value == null ? '' : ' из ${rub(value)}'}';
  }

  void invalid(String message) => setState(() => error = message);

  Future<void> submit() async {
    setState(() => error = null);
    if (!form.currentState!.validate()) {
      return invalid('Проверьте сумму возврата и указанные части покупки.');
    }
    final account = target;
    if (account == null) return invalid('Выберите счёт зачисления.');
    if (date.isBefore(first) || date.isAfter(widget.calendar.today)) {
      return invalid(
        'Выберите дату не раньше ${localDay(first)} и не позже сегодняшнего дня.',
      );
    }
    final amount = decimal(total.text)!;
    if (kopecks(amount) > refundable(purchase)) {
      return invalid(
        'Доступно к возврату только ${rub(fromKopecks(refundable(purchase)))}.',
      );
    }
    final selected = <String, String>{};
    final lines = <String>[];
    var sum = BigInt.zero;
    for (final p in parts.keys) {
      final value = split ? valueFor(p)! : amount;
      if (value == '0.00') continue;
      if (p.id == null && split) {
        return invalid('Обновите карточку покупки, чтобы получить её части.');
      }
      if (p.id != null) selected[p.id!] = value;
      sum += kopecks(value);
      lines.add('${p.category.name} · ${rub(value)}');
    }
    if (sum != kopecks(amount)) {
      return invalid('Сумма частей должна совпадать с суммой возврата.');
    }
    final description = note.text.trim();
    final day = isoDay(date);
    final after = previewBalance(account.balance, amount, false);
    late Operation saved;
    final result = await review(
      context,
      'Записать возврат?',
      [
        'Покупка от ${localDay(purchase.date)} · ${rub(purchase.amount)}',
        'Возврат от ${localDay(date)} · ${rub(amount)}',
        ...lines,
        if (description.isNotEmpty) description,
        '\n${account.name} · ожидаемый остаток',
        '${rub(account.balance)} → ${rub(after)}',
        '\nЧистые расходы уменьшатся в месяце возврата. Доход не изменится.',
      ].join('\n'),
      'Записать',
      (key, token) async {
        saved = await widget.api.refund(
          purchaseId: purchase.id,
          accountId: account.id,
          day: day,
          amount: amount,
          note: description,
          parts: selected,
          key: key,
          confirmation: token,
        );
      },
      accounts: {account.id: account.name},
    );
    if (!mounted || result == ReviewResult.cancelled) return;
    if (result == ReviewResult.conflict) {
      return invalid(
        'Покупка изменилась. Откройте её заново и проверьте остаток.',
      );
    }
    final balance = result == ReviewResult.saved
        ? saved.balances[account.id]
        : null;
    Navigator.pop(
      context,
      result == ReviewResult.saved
          ? 'Возврат записан · ${rub(amount)}${balance == null ? '' : '\n${account.name} · ${rub(balance)}'}'
          : 'Проверьте возвраты в истории перед повторным вводом.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final left = refundable(purchase);
    final credited = kopecks(purchase.amount) - left;
    return Scaffold(
      appBar: AppBar(title: const Text('Возврат покупки')),
      body: Form(
        key: form,
        child: Body(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Panel(
                  color: const Color(0xffe1f1ea),
                  children: [
                    const Label('Доступно к возврату'),
                    Text(rub(fromKopecks(left)), style: title),
                    const SizedBox(height: 8),
                    Text(
                      'Покупка от ${localDay(purchase.date)} · ${rub(purchase.amount)}',
                    ),
                    if (credited > BigInt.zero)
                      Text('Уже возвращено  ${rub(fromKopecks(credited))}'),
                  ],
                ),
                const SizedBox(height: 20),
                const Label('Счёт зачисления'),
                PickField(
                  text: target?.name ?? 'Выберите счёт',
                  icon: Icons.account_balance_wallet_outlined,
                  hint: target == null,
                  tap: choose,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Сумма возврата',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    TextButton(
                      onPressed: fill,
                      child: const Text('Весь остаток'),
                    ),
                  ],
                ),
                AmountField(total, onChanged: (_) => setState(() {})),
                if (split) ...[
                  const SizedBox(height: 20),
                  const Text('По частям покупки', style: section),
                  const SizedBox(height: 6),
                  const Text(
                    'Укажите суммы для нужных частей. Остальные поля можно оставить пустыми.',
                    style: TextStyle(color: muted),
                  ),
                  for (final (i, p) in purchase.allocations.indexed) ...[
                    const SizedBox(height: 12),
                    Panel(
                      children: [
                        Label(
                          '${i + 1}. ${p.category.name} · ${rub(p.amount)}',
                        ),
                        if (parts.containsKey(p)) ...[
                          Text(
                            'Доступно  ${rub(fromKopecks(availablePart(p)))}',
                            style: const TextStyle(color: muted),
                          ),
                          const SizedBox(height: 10),
                          TextFormField(
                            controller: parts[p],
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: const InputDecoration(
                              hintText: '0,00',
                              suffixText: '₽',
                            ),
                            onChanged: (_) => setState(() {}),
                            validator: (_) {
                              final value = valueFor(p);
                              if (value == null || value.startsWith('-')) {
                                return 'Укажите неотрицательную сумму с точностью до копеек';
                              }
                              return kopecks(value) > availablePart(p)
                                  ? 'Максимум ${rub(fromKopecks(availablePart(p)))}'
                                  : null;
                            },
                          ),
                        ] else
                          const Text(
                            'Полностью возвращено',
                            style: TextStyle(color: muted),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  Text(
                    progress,
                    style: const TextStyle(
                      color: pine,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                Label('Дата возврата · ${widget.calendar.name}'),
                DateField(
                  date,
                  (day) => setState(() => date = day),
                  today: widget.calendar.today,
                  first: first,
                ),
                const SizedBox(height: 20),
                const Label('Комментарий'),
                TextFormField(
                  controller: note,
                  maxLength: 500,
                  decoration: const InputDecoration(hintText: 'Необязательно'),
                ),
                if (error != null) Notice(error!),
                const SizedBox(height: 16),
                Primary('Проверить возврат', submit),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
