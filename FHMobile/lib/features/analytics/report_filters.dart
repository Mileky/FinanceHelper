import 'package:material_ui/material_ui.dart';

import 'analytics_ui.dart';

class ReportFilters extends StatefulWidget {
  const ReportFilters(this.api, this.initial, this.today, {super.key});
  final FinanceApi api;
  final ReportQuery initial;
  final DateTime today;
  @override
  State<ReportFilters> createState() => _ReportFiltersState();
}

class _ReportFiltersState extends State<ReportFilters> {
  late DateTime from = widget.initial.from, to = widget.initial.to;
  late ReportAccount? account = widget.initial.account;
  late Category? category = widget.initial.category;
  late bool? necessary = widget.initial.necessary;
  bool loading = false;
  String? error;

  void preset(int length) => setState(() {
    to = addMonths(widget.today, 0);
    from = addMonths(to, 1 - length);
  });
  Future<void> changeMonth(bool first) async {
    final d = await selectMonth(context, first ? from : to);
    if (d == null || !mounted) return;
    setState(() {
      if (first) {
        from = d;
      } else {
        to = d;
      }
    });
  }

  Future<void> choose(bool byAccount) async {
    if (loading) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      if (byAccount) {
        final accounts = await widget.api.accountChoices();
        final cards = await widget.api.debts();
        if (!mounted) return;
        final labels = {
          for (final a in accounts)
            a.id: '${a.name}${a.archived ? ' · архив' : ''}',
          for (final d in cards)
            if (d.card)
              d.id:
                  '${d.name} · кредитная карта${d.closed ? ' · закрыта' : ''}',
        };
        if (labels.isEmpty) {
          error = 'Нет счетов для выбора.';
          return;
        }
        setState(() => loading = false);
        final id = await chooseValue(
          context,
          'Счёт или карта',
          labels,
          selected: account?.id,
        );
        if (id != null) account = (id: id, label: labels[id]!);
      } else {
        final categories = await widget.api.categories(archived: true);
        if (!mounted) return;
        setState(() => loading = false);
        final c = await pickCategory(
          context,
          categories,
          selected: category?.id,
          showKind: true,
        );
        if (c != null) {
          category = c;
          if (c.kind == 'INCOME') necessary = null;
        }
      }
    } on ApiError catch (e) {
      error = e.message;
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Widget choice(
    String? value,
    String placeholder,
    IconData icon,
    VoidCallback pick,
    VoidCallback clear,
  ) => Row(
    children: [
      Expanded(
        child: PickField(
          text: value ?? placeholder,
          icon: icon,
          hint: value == null,
          tap: pick,
        ),
      ),
      if (value != null)
        IconButton(
          icon: const Icon(Icons.close),
          tooltip: placeholder,
          onPressed: () => setState(clear),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final query = ReportQuery(
      from,
      to,
      account: account,
      category: category,
      necessary: necessary,
    );
    return Scaffold(
      appBar: AppBar(
        title: const Text('Период и фильтры'),
        actions: [
          TextButton(
            onPressed: () => setState(() {
              account = null;
              category = null;
              necessary = null;
              error = null;
            }),
            child: const Text('Сбросить'),
          ),
        ],
      ),
      body: Body(
        children: [
          Panel(
            children: [
              const Label('Период отчёта'),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final n in [1, 3, 6, 12])
                    ChoiceChip(
                      label: Text(n == 1 ? 'Этот месяц' : '$n мес.'),
                      showCheckmark: false,
                      selected:
                          query.length == n &&
                          monthKey(to) == monthKey(widget.today),
                      onSelected: (_) => preset(n),
                    ),
                ],
              ),
              gap,
              const Label('С месяца'),
              PickField(
                text: monthTitle(from),
                icon: Icons.calendar_today_outlined,
                tap: () => changeMonth(true),
              ),
              gap,
              const Label('По месяц включительно'),
              PickField(
                text: monthTitle(to),
                icon: Icons.event_outlined,
                tap: () => changeMonth(false),
              ),
              if (!query.valid) ...[
                gap,
                Notice(
                  query.length < 1
                      ? 'Конец периода раньше начала.'
                      : 'Выберите не более 120 месяцев.',
                ),
              ],
            ],
          ),
          gap,
          Panel(
            children: [
              const Label('Счёт'),
              choice(
                account?.label,
                'Все счета',
                Icons.account_balance_wallet_outlined,
                () => choose(true),
                () => account = null,
              ),
              gap,
              const Label('Категория'),
              choice(
                category == null
                    ? null
                    : '${category!.name}${category!.archived ? ' · архив' : ''}',
                'Все категории',
                Icons.category_outlined,
                () => choose(false),
                () => category = null,
              ),
              if (category != null && category!.userId == null) ...[
                smallGap,
                const Text('Включая личные подкатегории.', style: detail),
              ],
              if (loading) ...[gap, const LinearProgressIndicator()],
              if (error != null) ...[gap, Notice(error!)],
              if (category?.kind != 'INCOME') ...[
                gap,
                const Label('Обязательность расхода'),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final item in <bool?, String>{
                      null: 'Все',
                      true: 'Обязательные',
                      false: 'Необязательные',
                    }.entries)
                      ChoiceChip(
                        label: Text(item.value),
                        selected: item.key == necessary,
                        showCheckmark: false,
                        onSelected: (_) => setState(() => necessary = item.key),
                      ),
                  ],
                ),
                if (necessary != null)
                  const Text(
                    'Только части покупок и возвратов с этим признаком. Доходы и переводы исключены.',
                    style: detail,
                  ),
              ],
            ],
          ),
          gap,
          Primary(
            'Применить',
            loading || !query.valid
                ? null
                : () => Navigator.pop(context, query),
          ),
        ],
      ),
    );
  }
}
