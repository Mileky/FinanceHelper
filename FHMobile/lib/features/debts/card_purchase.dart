import 'package:material_ui/material_ui.dart';

import '../../core/network/api.dart';
import '../../core/network/debt_models.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/date_field.dart';
import '../../core/ui/field_feedback.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import '../operations/allocation_fields.dart';
import '../operations/category_lookup.dart';
import 'debt_ui.dart';

class CardPurchaseScreen extends StatefulWidget {
  const CardPurchaseScreen(this.api, this.debt, {super.key});
  final FinanceApi api;
  final Debt debt;
  @override
  State<CardPurchaseScreen> createState() => _CardPurchaseState();
}

class _CardPurchaseState extends State<CardPurchaseScreen>
    with FieldFeedback<CardPurchaseScreen> {
  final form = GlobalKey<FormState>();
  final amount = TextEditingController(),
      merchant = TextEditingController(),
      note = TextEditingController(),
      code = TextEditingController();
  final parts = [PartDraft()];
  Debt get d => widget.debt;
  late DateTime day = debtDay(d);
  late Future<List<Category>> data = load();
  Future<List<Category>> load() async => (await widget.api.categories())
      .where((c) => c.kind == 'EXPENSE' && !c.archived)
      .toList();
  String? error;

  @override
  void dispose() {
    for (final c in [
      amount,
      merchant,
      note,
      code,
      ...parts.map((p) => p.amount),
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> save() async {
    if (!form.currentState!.validate()) return;
    if (parts.any((p) => p.category == null)) {
      setState(() => error = 'Выберите категорию для каждой части.');
      return;
    }
    final value = decimal(amount.text)!;
    final items = parts
        .map((p) => p.build(parts.length == 1 ? value : null))
        .toList();
    if (items.fold(BigInt.zero, (s, a) => s + kopecks(a.amount)) !=
        kopecks(value)) {
      setState(
        () => error = 'Сумма частей должна совпасть с покупкой до копейки.',
      );
      return;
    }
    final after = previewBalance(d.principal, value, false);
    final input = <String, dynamic>{
      'amount': value,
      'business_date': isoDay(day),
      if (items.length == 1) ...{
        'category': items.single.category.reference,
        'necessity': items.single.necessary,
      } else
        'allocations': items.map((a) => a.toJson()).toList(),
      if (merchant.text.trim().isNotEmpty) 'merchant': merchant.text.trim(),
      if (note.text.trim().isNotEmpty) 'description': note.text.trim(),
      if (code.text.trim().isNotEmpty) 'mcc': code.text.trim(),
    };
    final result = await review(
      context,
      'Покупка по карте',
      [
        '${d.name} · ${localDay(day)}',
        if (input['merchant'] != null) input['merchant'],
        if (input['mcc'] != null) 'MCC ${input['mcc']}',
        if (input['description'] != null) input['description'],
        for (final a in items)
          '${a.category.name} · ${rub(a.amount)}${a.necessary ? ' · обязательный' : ''}',
        '\nРасход  ${rub(value)}',
        'Долг  ${rub(d.principal)} → ${rub(after)}',
        if (d.limit != null && kopecks(after) > kopecks(d.limit!))
          'Будет превышен кредитный лимит.',
        'Остатки денежных счетов сохранятся.',
      ].join('\n'),
      'Сохранить',
      (key, _) => widget.api.recordDebt(d, DebtAction.purchase, input, key),
      onInvalid: showIssues,
    );
    if (mounted) finishReview(context, result);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Покупка по карте')),
    body: DebtBody(
      data,
      () => setState(() => data = load()),
      (cats) => Body(
        children: [
          Form(
            key: form,
            onChanged: clearIssues,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Panel(
                  children: [
                    Text(d.name, style: section),
                    Metric('Текущий долг', rub(d.principal)),
                    if (decimal(amount.text) case final String value)
                      Metric(
                        'После покупки',
                        rub(previewBalance(d.principal, value, false)),
                        color: pine,
                      ),
                  ],
                ),
                gap,
                const Label('Сумма покупки'),
                AmountField(
                  amount,
                  onChanged: (_) => setState(() => error = null),
                ),
                ?fieldHint('amount'),
                gap,
                const Label('Дата покупки'),
                DateField(
                  day,
                  (v) => changeField(() {
                    day = v;
                  }),
                  today: debtDay(d),
                  first: d.opening,
                ),
                ?fieldHint('business_date'),
                gap,
                AllocationFields(
                  parts: parts,
                  expense: true,
                  prompt: 'Выбрать категорию',
                  onChanged: () => changeField(() {
                    error = null;
                  }),
                  categories: cats,
                  errorFor: (path) => fieldHint(path, nested: true),
                ),
                ?fieldHint('category', nested: true),
                ?fieldHint('allocations'),
                gap,
                DebtText('Продавец', merchant, required: false, max: 150),
                ?fieldHint('merchant'),
                gap,
                DebtText('Комментарий', note, required: false, max: 500),
                ?fieldHint('description'),
                gap,
                const Label('Код продавца (MCC) · необязательно'),
                TextFormField(
                  controller: code,
                  keyboardType: TextInputType.number,
                  validator: validateMcc,
                  decoration: const InputDecoration(hintText: '4 цифры'),
                ),
                ?fieldHint('mcc'),
                const MerchantCodeHelp(),
                if (parts.length == 1 && parts.single.category == null)
                  CategoryLookup(
                    widget.api,
                    kind: 'EXPENSE',
                    categories: cats,
                    merchant: merchant,
                    description: note,
                    mcc: code,
                    onSelected: (choice) => setState(() {
                      parts.single
                        ..category = choice
                        ..necessary = choice.necessary;
                      error = null;
                    }),
                  ),
                gap,
                if (error != null) ...[Notice(error!), gap],
                Primary('Проверить', save),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
