import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/field_feedback.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import '../form_widgets.dart';

typedef ReconcileResult = ({ReviewResult status, Reconciliation? receipt});

class ReconcileScreen extends StatefulWidget {
  const ReconcileScreen(this.api, this.account, this.calendar, {super.key});
  final FinanceApi api;
  final Account account;
  final BusinessCalendar calendar;

  @override
  State<ReconcileScreen> createState() => _ReconcileScreenState();
}

class _ReconcileScreenState extends State<ReconcileScreen>
    with FieldFeedback<ReconcileScreen> {
  final form = GlobalKey<FormState>();
  final amount = TextEditingController();
  final reason = TextEditingController();

  @override
  void dispose() {
    amount.dispose();
    reason.dispose();
    super.dispose();
  }

  String difference(String value) =>
      fromKopecks(kopecks(value) - kopecks(widget.account.balance));

  Future<void> submit() async {
    if (!form.currentState!.validate()) return;
    final a = widget.account;
    final actual = decimal(amount.text)!;
    final note = reason.text.trim();
    Reconciliation? receipt;
    String describe(Map<String, Account> current) {
      final a = current[widget.account.id]!;
      final delta = fromKopecks(kopecks(actual) - kopecks(a.balance));
      return [
        '«${a.name}» · сегодня',
        'В приложении  ${rub(a.balance)}\nФактически  ${rub(actual)}',
        if (delta == '0.00')
          'Остатки совпадают. Операция не появится.'
        else
          'Корректировка  ${signedAmount(delta)}\nДоходы и расходы не изменятся.',
        if (actual.startsWith('-')) 'Остаток будет отрицательным.',
        if (note.isNotEmpty) note,
      ].join('\n\n');
    }

    final status = await review(
      context,
      'Подтвердить сверку?',
      describe({a.id: a}),
      'Подтвердить',
      (key, confirmation) async {
        receipt = await widget.api.reconcile(
          a,
          actual: actual,
          key: key,
          reason: note,
          confirmation: confirmation,
        );
      },
      accounts: {a.id: a.name},
      cash: CashContext(widget.api, describe),
      onInvalid: showIssues,
    );
    if (mounted && status != ReviewResult.cancelled) {
      Navigator.pop<ReconcileResult>(context, (
        status: status,
        receipt: receipt,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.account;
    final actual = decimal(amount.text);
    final delta = actual == null ? null : difference(actual);
    return Scaffold(
      appBar: AppBar(title: const Text('Сверка остатка')),
      body: Body(
        children: [
          Form(
            key: form,
            onChanged: clearIssues,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Panel(
                  children: [
                    Text(a.name, style: section),
                    smallGap,
                    Text(
                      'Сегодня, ${localDay(widget.calendar.today)} · ${widget.calendar.name}',
                      style: hint,
                    ),
                    const Divider(height: 24),
                    Metric('В приложении', rub(a.balance)),
                  ],
                ),
                const SizedBox(height: 22),
                const Label('Фактический остаток'),
                TextFormField(
                  controller: amount,
                  keyboardType: const TextInputType.numberWithOptions(
                    signed: true,
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    hintText: '0,00',
                    suffixText: '₽',
                  ),
                  textInputAction: TextInputAction.next,
                  validator: (v) {
                    final value = decimal(v!);
                    if (value == null) {
                      return 'Введите сумму с точностью до копеек';
                    }
                    if (decimal(difference(value)) == null) {
                      return 'Сумма корректировки слишком велика';
                    }
                    return null;
                  },
                  onChanged: (_) => setState(() {}),
                ),
                ?fieldHint('actual_balance'),
                smallGap,
                const Text(
                  'Укажите весь остаток, включая отложенные деньги.',
                  style: hint,
                ),
                const SizedBox(height: 20),
                ?fieldHint('reason'),
                ShortTextField(
                  'Причина · необязательно',
                  reason,
                  max: 500,
                  required: false,
                  example: 'Например, по выписке банка',
                ),
                const SizedBox(height: 22),
                Panel(
                  color: mist,
                  children: [
                    Metric(
                      'Корректировка',
                      delta == null ? '—' : signedAmount(delta),
                      color: delta?.startsWith('-') == true ? danger : pine,
                    ),
                    smallGap,
                    Text(
                      delta == '0.00'
                          ? 'Остатки совпадают. Новая операция не нужна.'
                          : 'Разница появится в истории за сегодня. Доходы и расходы не изменятся.',
                      style: hint,
                    ),
                  ],
                ),
                if (actual?.startsWith('-') == true) ...[
                  gap,
                  const Notice('Остаток будет отрицательным.'),
                ],
                const SizedBox(height: 22),
                Primary(
                  'Проверить сверку',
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
