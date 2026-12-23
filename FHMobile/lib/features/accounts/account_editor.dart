import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/date_field.dart';
import '../../core/ui/field_feedback.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';

class AccountEditor extends StatefulWidget {
  const AccountEditor(this.api, this.calendar, {this.account, super.key});
  final Account? account;
  final BusinessCalendar calendar;
  final FinanceApi api;

  @override
  State<AccountEditor> createState() => _AccountEditorState();
}

class _AccountEditorState extends State<AccountEditor>
    with FieldFeedback<AccountEditor> {
  late final name = TextEditingController(text: widget.account?.name);
  final balance = TextEditingController();
  final form = GlobalKey<FormState>();
  late var kind = widget.account?.kind ?? AccountKind.debit;
  late DateTime date = widget.calendar.today;

  @override
  void dispose() {
    name.dispose();
    balance.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (!form.currentState!.validate()) return;
    final label = name.text.trim();
    final a = widget.account;
    if (a != null) {
      if (label == a.name && kind == a.kind) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Название и тип счёта не изменились.')),
        );
        return;
      }
      final result = await review(
        context,
        'Сохранить изменения?',
        [
          if (label != a.name) '«${a.name}» → «$label»',
          if (kind != a.kind) '${a.kind.label} → ${kind.label}',
          'Остаток и история операций сохранятся.',
        ].join('\n\n'),
        'Сохранить',
        (key, _) =>
            widget.api.updateAccount(a, name: label, kind: kind, key: key),
        onInvalid: showIssues,
      );
      if (mounted && result != ReviewResult.cancelled) {
        Navigator.pop(context, result);
      }
      return;
    }
    final amount = decimal(balance.text)!;
    final saved = await review(
      context,
      'Создать счёт?',
      '$label · ${kind.label}\n${localDay(date)}\n\nНачальный остаток  ${rub(amount)}\n'
          '${amount.startsWith('-') ? 'Остаток будет отрицательным. ' : ''}'
          'Эта сумма не попадёт в доходы.',
      'Создать',
      (key, _) => widget.api.createAccount(
        name: label,
        kind: kind,
        balance: amount,
        date: isoDay(date),
        key: key,
      ),
      onInvalid: showIssues,
    );
    if (saved == ReviewResult.conflict && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Проверьте название и список счетов.')),
      );
      return;
    }
    if (saved != ReviewResult.cancelled && mounted) {
      Navigator.pop(context, saved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.account;
    return Scaffold(
      appBar: AppBar(
        title: Text(a == null ? 'Новый счёт' : 'Редактировать счёт'),
      ),
      body: Body(
        children: [
          Form(
            key: form,
            onChanged: clearIssues,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Label('Название счёта'),
                TextFormField(
                  controller: name,
                  decoration: const InputDecoration(
                    hintText: 'Например, Основная карта',
                  ),
                  textCapitalization: TextCapitalization.sentences,
                  textInputAction: TextInputAction.next,
                  validator: (v) =>
                      v!.trim().isEmpty || v.trim().runes.length > 100
                      ? 'Введите название до 100 символов'
                      : null,
                ),
                ?fieldHint('name'),
                const SizedBox(height: 22),
                const Label('Тип счёта'),
                DropdownButtonFormField<AccountKind>(
                  initialValue: kind,
                  isExpanded: true,
                  items: [
                    for (final k in AccountKind.values)
                      DropdownMenuItem(value: k, child: Text(k.label)),
                  ],
                  onChanged: (v) => changeField(() => kind = v!),
                ),
                ?fieldHint('kind'),
                const SizedBox(height: 22),
                if (a == null) ...[
                  const Label('Начальный остаток'),
                  TextFormField(
                    controller: balance,
                    decoration: const InputDecoration(
                      hintText: '0,00',
                      suffixText: '₽',
                    ),
                    keyboardType: const TextInputType.numberWithOptions(
                      signed: true,
                      decimal: true,
                    ),
                    validator: (v) => decimal(v!) == null
                        ? 'Введите сумму с точностью до копеек'
                        : null,
                  ),
                  ?fieldHint('opening_balance'),
                  const SizedBox(height: 22),
                  Label('Дата начала учёта · ${widget.calendar.name}'),
                  DateField(
                    date,
                    (v) => changeField(() {
                      date = v;
                    }),
                    today: widget.calendar.today,
                  ),
                  ?fieldHint('opening_date'),
                  const SizedBox(height: 12),
                  const Text(
                    'Начальный остаток не считается доходом. Операции можно добавить с выбранной даты.',
                    style: TextStyle(color: muted),
                  ),
                ] else ...[
                  const Label('На начало учёта'),
                  Text(
                    '${localDay(a.openingDate)}  ·  ${rub(a.openingBalance)}',
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Дата и начальный остаток заданы при создании. Для изменения текущего остатка используйте сверку.',
                    style: TextStyle(color: muted),
                  ),
                ],
                const SizedBox(height: 30),
                Primary(
                  a == null ? 'Проверить и создать' : 'Проверить изменения',
                  submit,
                  icon: Icons.arrow_forward_rounded,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
