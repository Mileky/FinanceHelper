import 'package:material_ui/material_ui.dart';

import '../../core/network/api.dart';
import '../../core/network/budget_models.dart';
import '../../core/network/errors.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/field_feedback.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import 'budget_widgets.dart';
import 'proposal_preview.dart';

class _Row {
  _Row(this.category, [String? value])
    : controller = TextEditingController(text: value?.replaceAll('.', ','));
  final Category category;
  final TextEditingController controller;
}

class BudgetEditor extends StatefulWidget {
  const BudgetEditor(this.api, this.initial, {this.forecastBasis, super.key});
  final String? forecastBasis;
  final FinanceApi api;
  final BudgetSummary initial;
  @override
  State<BudgetEditor> createState() => _BudgetEditorState();
}

class _BudgetEditorState extends State<BudgetEditor>
    with FieldFeedback<BudgetEditor> {
  final form = GlobalKey<FormState>();
  final total = TextEditingController();
  final rows = <_Row>[];
  late BudgetSummary base;
  List<Category>? catalog;
  bool loading = false, comparing = false, requesting = false;
  int edits = 0;
  String? catalogError, error, proposalMessage;

  @override
  void initState() {
    super.initState();
    populate(widget.initial);
    loadCatalog(openProposal: widget.forecastBasis != null);
  }

  void populate(BudgetSummary data) {
    base = data;
    final version = data.draft ?? data.approved;
    replace(version?.total ?? '', version?.limits ?? []);
    error = proposalMessage = null;
  }

  void replace(String value, List<BudgetLimit> limits) {
    total.text = value.replaceAll('.', ',');
    for (final row in rows) {
      row.controller.dispose();
    }
    rows.clear();
    rows.addAll(limits.map((l) => _Row(l.category, l.amount)));
  }

  @override
  void dispose() {
    total.dispose();
    for (final row in rows) {
      row.controller.dispose();
    }
    super.dispose();
  }

  Future<void> loadCatalog({bool openProposal = false}) async {
    final revision = edits;
    setState(() {
      loading = true;
      catalogError = null;
    });
    try {
      catalog = (await widget.api.categories())
          .where((c) => c.kind == 'EXPENSE' && !c.archived)
          .toList();
    } on ApiError catch (e) {
      catalogError = e.message;
    } finally {
      if (mounted) setState(() => loading = false);
    }
    if (mounted && openProposal && catalog != null && edits == revision) {
      await proposal();
    }
  }

  Future<void> add() async {
    final category = await pickCategory(
      context,
      catalog!,
      exclude: {for (final row in rows) row.category.id},
    );
    if (category != null && mounted) {
      changeField(() => rows.add(_Row(category)));
    }
  }

  Future<void> proposal() async {
    final revision = edits;
    setState(() {
      proposalMessage = null;
      requesting = true;
    });
    try {
      final suggestion = await widget.api.proposal(base.month);
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      if (revision != edits) {
        proposalMessage = 'Вы изменили форму. Запросите предложение ещё раз.';
        return;
      }
      final amount = suggestion.total;
      if (amount == null) {
        proposalMessage =
            'Для этого месяца нет предложения. Задайте лимиты вручную. ${suggestion.explanation}'
                .trim();
        return;
      }
      if (suggestion.month != base.month ||
          suggestion.explanation.trim().isEmpty ||
          decimal(amount) != amount ||
          amount.startsWith('-')) {
        throw const ApiError('INVALID_RESPONSE');
      }
      final forecast = suggestion.forecast;
      if (forecast != null &&
          (decimal(forecast.actual) != forecast.actual ||
              decimal(forecast.remaining) != forecast.remaining ||
              kopecks(forecast.actual) + kopecks(forecast.remaining) !=
                  kopecks(amount))) {
        throw const ApiError('INVALID_RESPONSE');
      }
      final byId = {for (final c in catalog!) c.id: c};
      final limits = <BudgetLimit>[];
      for (final (id, value) in suggestion.limits) {
        final category = byId.remove(id);
        if (category == null ||
            decimal(value) != value ||
            value.startsWith('-')) {
          proposalMessage = 'Не удалось проверить лимиты категорий. Значения в форме не изменились.';
          return;
        }
        limits.add(BudgetLimit(category, value));
      }
      final suggestedIds = limits.map((l) => l.category.id).toSet();
      final use = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => ProposalPreview(
            suggestion,
            limits,
            previous: decimal(total.text),
            preserved: [
              for (final row in rows)
                if (!suggestedIds.contains(row.category.id)) row.category.name,
            ],
            changed:
                widget.forecastBasis != null &&
                forecast != null &&
                widget.forecastBasis != forecast.basis,
          ),
        ),
      );
      if (!mounted || use != true || edits != revision) return;
      total.text = amount.replaceAll('.', ',');
      final existing = {for (final row in rows) row.category.id: row};
      for (final limit in limits) {
        final row = existing[limit.category.id];
        if (row == null) {
          rows.add(_Row(limit.category, limit.amount));
        } else {
          row.controller.text = limit.amount.replaceAll('.', ',');
        }
      }
      error = null;
      proposalMessage = forecast?.knownExpensesOnly == true
          ? 'Подставлены только известные расходы. Добавьте повседневные траты в общий лимит и проверьте категории.'
          : 'Лимиты подставлены. Проверьте суммы и сохраните черновик.';
    } on ApiError catch (e) {
      proposalMessage =
          'Не удалось получить предложение. ${e.message} Можно заполнить бюджет вручную.';
    } finally {
      if (mounted) setState(() => requesting = false);
    }
  }

  Future<void> compare() async {
    setState(() => comparing = true);
    try {
      final current = await widget.api.budget(base.month);
      if (!mounted) return;
      final version = current.draft ?? current.approved;
      setState(() => comparing = false);
      final load = await confirm(
        context,
        'Бюджет изменился',
        'Сейчас на сервере\n${version == null ? 'Лимиты не заданы' : versionSummary(version)}\n\n'
            'Загрузить эту версию вместо несохранённых значений формы?',
        'Загрузить',
      );
      if (!mounted) return;
      if (load) {
        populate(current);
        await loadCatalog();
      } else {
        error =
            'Ваши изменения не сохранены. На сервере версия ${current.revision}.';
      }
    } on ApiError catch (e) {
      error = e.message;
    } finally {
      if (mounted) setState(() => comparing = false);
    }
  }

  List<BudgetLimit>? values() {
    final limits = <BudgetLimit>[];
    for (final row in rows) {
      final amount = decimal(row.controller.text);
      if (amount == null || amount.startsWith('-')) return null;
      limits.add(BudgetLimit(row.category, amount));
    }
    return limits;
  }

  Future<void> save() async {
    if (!form.currentState!.validate()) return;
    final value = decimal(total.text)!;
    final limits = values()!;
    final result = await review(
      context,
      'Сохранить черновик?',
      [
        monthName(base.month),
        'Общий лимит · ${rub(value)}',
        if (limits.isEmpty) 'Без лимитов по категориям',
        for (final l in limits) '${l.category.name} · ${rub(l.amount)}',
        if (exceedsBudget(value, limits)) '\n$excessMessage',
        '\nДействующие лимиты изменятся только после утверждения.',
      ].join('\n'),
      'Сохранить',
      (key, _) => widget.api.saveBudget(base, value, limits, key),
      onInvalid: showIssues,
    );
    if (!mounted || result == ReviewResult.cancelled) return;
    if (result == ReviewResult.conflict) return compare();
    Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) {
    final value = decimal(total.text);
    final limits = values();
    final warning =
        value != null &&
        !value.startsWith('-') &&
        limits != null &&
        exceedsBudget(value, limits);
    final invalid = catalog == null
        ? <_Row>{}
        : rows
              .where(
                (row) => !catalog!.any(
                  (c) => c.id == row.category.id && c.code == row.category.code,
                ),
              )
              .toSet();
    return Scaffold(
      appBar: AppBar(title: const Text('Лимиты бюджета')),
      body: Form(
        key: form,
        onChanged: () {
          edits++;
          clearIssues();
        },
        child: Body(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(monthName(base.month), style: title),
                const SizedBox(height: 18),
                const Label('Общий лимит на месяц'),
                AmountField(
                  total,
                  zero: true,
                  onChanged: (_) => setState(() {}),
                ),
                ?fieldHint('total_limit'),
                const SizedBox(height: 10),
                const Text(
                  '0 ₽ означает нулевой лимит. Остаток не переносится на следующий месяц.',
                  style: TextStyle(color: muted),
                ),
                if (catalog != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      icon: const Icon(Icons.auto_graph_rounded),
                      onPressed: requesting || comparing ? null : proposal,
                      label: Text(
                        requesting ? 'Загрузка…' : 'Запросить предложение',
                      ),
                    ),
                  ),
                if (proposalMessage != null)
                  Text(proposalMessage!, style: const TextStyle(color: muted)),
                const SizedBox(height: 22),
                const Text('Лимиты категорий', style: section),
                const SizedBox(height: 6),
                const Text(
                  'Можно оставить часть бюджета нераспределённой. Лимит категории включает её подкатегории.',
                  style: TextStyle(color: muted),
                ),
                if (loading) const LinearProgressIndicator(),
                if (catalogError != null)
                  Notice(catalogError!, retry: loadCatalog),
                ?fieldHint('limits'),
                for (final (i, row) in rows.indexed)
                  Padding(
                    key: ObjectKey(row),
                    padding: const EdgeInsets.only(top: 10),
                    child: Panel(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${row.category.name}${row.category.userId == null ? '' : ' · Подкатегория'}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Убрать лимит',
                              icon: const Icon(Icons.remove_circle_outline),
                              onPressed: () => changeField(() {
                                edits++;
                                rows.remove(row);
                                row.controller.dispose();
                              }),
                            ),
                          ],
                        ),
                        if (invalid.contains(row))
                          const Text(
                            'Категория изменилась или в архиве. Уберите лимит и выберите активную категорию.',
                            style: TextStyle(color: danger),
                          ),
                        AmountField(
                          row.controller,
                          zero: true,
                          onChanged: (_) => setState(() {}),
                        ),
                        ?fieldHint('limits[$i]', nested: true),
                      ],
                    ),
                  ),
                const SizedBox(height: 8),
                TextButton.icon(
                  icon: const Icon(Icons.add),
                  label: const Text('Добавить категорию'),
                  onPressed: catalog == null || comparing || requesting
                      ? null
                      : add,
                ),
                if (warning) const Notice(excessMessage),
                if (error != null) Notice(error!),
                const SizedBox(height: 16),
                Primary(
                  'Сохранить черновик',
                  invalid.isNotEmpty || requesting ? null : save,
                  busy: comparing,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
