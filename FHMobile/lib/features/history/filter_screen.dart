import 'package:material_ui/material_ui.dart';

import '../../core/network/api.dart';
import '../../core/network/errors.dart';
import '../../core/network/history_filter.dart';
import '../../core/network/models.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';

class FilterScreen extends StatefulWidget {
  const FilterScreen(
    this.api,
    this.initial,
    this.accounts,
    this.today, {
    super.key,
  });
  final FinanceApi api;
  final HistoryFilter initial;
  final List<Account> accounts;
  final DateTime today;
  @override
  State<FilterScreen> createState() => _FilterScreenState();
}

class _FilterScreenState extends State<FilterScreen> {
  late Account? account = widget.initial.account;
  late Category? category = widget.initial.category;
  late String? kind = widget.initial.kind;
  late DateTime? from = widget.initial.from, to = widget.initial.to;
  late bool? necessary = widget.initial.necessary;
  List<Category>? catalog;
  bool loading = false;
  String? error;

  Future<void> selectAccount() async {
    final chosen = await pickAccount(
      context,
      widget.accounts,
      heading: 'Выберите счёт',
      selected: account?.id,
    );
    if (chosen != null && mounted) setState(() => account = chosen);
  }

  Future<void> selectCategory() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      catalog ??= await widget.api.categories(archived: true);
      if (!mounted) return;
      setState(() => loading = false);
      final chosen = await pickCategory(
        context,
        catalog!,
        selected: category?.id,
        showKind: true,
      );
      if (chosen != null && mounted) setState(() => category = chosen);
    } on ApiError catch (e) {
      if (mounted) {
        setState(() {
          loading = false;
          error = e.message;
        });
      }
    }
  }

  Future<void> date(bool start) async {
    final first = !start && from != null ? from! : DateTime(1);
    final last = start && to != null ? to! : widget.today;
    final selected = await showDatePicker(
      context: context,
      helpText: start ? 'Начало периода' : 'Конец периода',
      initialDate: (start ? from : to) ?? last,
      firstDate: first,
      lastDate: last,
      currentDate: widget.today,
    );
    if (selected != null && mounted) {
      setState(() {
        if (start) {
          from = selected;
        } else {
          to = selected;
        }
      });
    }
  }

  Widget choice(
    String? value,
    String hint,
    IconData icon,
    VoidCallback pick,
    VoidCallback clear,
  ) => Row(
    children: [
      Expanded(
        child: PickField(
          text: value ?? hint,
          icon: icon,
          hint: value == null,
          tap: pick,
        ),
      ),
      if (value != null)
        IconButton(
          tooltip: 'Сбросить · $hint',
          onPressed: () => setState(clear),
          icon: const Icon(Icons.close_rounded),
        ),
    ],
  );

  void reset() => setState(() {
    from = to = null;
    account = null;
    category = null;
    kind = null;
    necessary = null;
    error = null;
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Фильтры'),
      actions: [TextButton(onPressed: reset, child: const Text('Сбросить'))],
    ),
    body: Body(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Label('Период включительно'),
            choice(
              from == null ? null : localDay(from!),
              'С начала учёта',
              Icons.calendar_today_outlined,
              () => date(true),
              () => from = null,
            ),
            const SizedBox(height: 8),
            choice(
              to == null ? null : localDay(to!),
              'По сегодня',
              Icons.event_outlined,
              () => date(false),
              () => to = null,
            ),
            Wrap(
              spacing: 8,
              children: [
                for (final delta in [0, -1])
                  ActionChip(
                    label: Text(delta == 0 ? 'Этот месяц' : 'Прошлый месяц'),
                    onPressed: () => setState(() {
                      final today = widget.today;
                      from = DateTime(today.year, today.month + delta);
                      to = delta == 0
                          ? today
                          : DateTime(today.year, today.month, 0);
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            const Label('Счёт'),
            choice(
              account?.name,
              'Все счета',
              Icons.account_balance_wallet_outlined,
              selectAccount,
              () => account = null,
            ),
            const SizedBox(height: 20),
            const Label('Категория'),
            choice(
              category?.name,
              'Все категории',
              Icons.category_outlined,
              loading ? () {} : selectCategory,
              () => category = null,
            ),
            if (loading) const LinearProgressIndicator(),
            if (error != null) Notice(error!, retry: selectCategory),
            const SizedBox(height: 20),
            const Label('Тип операции'),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final item in [
                  null,
                  'INCOME',
                  'EXPENSE',
                  'TRANSFER',
                  'REFUND',
                  'ADJUSTMENT',
                ])
                  ChoiceChip(
                    label: Text(item == null ? 'Все' : operationLabel(item)),
                    selected: item == kind,
                    onSelected: (on) => setState(() => kind = on ? item : null),
                  ),
              ],
            ),
            const SizedBox(height: 20),
            const Label('Обязательность'),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final option in [null, true, false])
                  ChoiceChip(
                    label: Text(
                      option == null
                          ? 'Любая'
                          : option
                          ? 'Обязательные'
                          : 'Необязательные',
                    ),
                    selected: necessary == option,
                    onSelected: (on) =>
                        setState(() => necessary = on ? option : null),
                  ),
              ],
            ),
            const SizedBox(height: 20),
            Primary(
              'Показать операции',
              () => Navigator.pop(
                context,
                HistoryFilter(
                  account: account,
                  category: category,
                  kind: kind,
                  from: from,
                  to: to,
                  necessary: necessary,
                ),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}
