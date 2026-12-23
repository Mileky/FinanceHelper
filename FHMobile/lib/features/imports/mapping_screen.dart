import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:material_ui/material_ui.dart';

import '../../core/network/debt_models.dart';
import '../../core/ui/field_feedback.dart';
import 'import_ui.dart';

const headerNames = {
  'date': ['дата', 'дата операции', 'дата платежа', 'date', 'transaction date'],
  'amount': ['сумма', 'сумма операции', 'amount', 'сумма в валюте счёта'],
  'income': ['приход', 'зачисление', 'доход', 'income', 'credit'],
  'expense': ['расход', 'списание', 'expense', 'debit'],
  'description': [
    'описание',
    'назначение',
    'описание операции',
    'назначение платежа',
    'description',
  ],
  'merchant': ['продавец', 'магазин', 'merchant', 'получатель'],
  'account': ['счет', 'счёт', 'карта', 'account', 'номер счета'],
  'external_id': [
    'id',
    'внешний id',
    'идентификатор',
    'external id',
    'external_id',
    'id операции',
  ],
  'mcc': ['mcc', 'mcc код', 'код mcc', 'mcc-код'],
  'currency': ['валюта', 'currency', 'валюта операции'],
};

Json suggestColumns(List<String> headers) {
  final result = <String, dynamic>{};
  for (final e in headerNames.entries) {
    final matches = headers.indexed.where(
      (v) => e.value.contains(v.$2.trim().toLowerCase()),
    );
    if (matches.length == 1) result[e.key] = matches.first.$1 + 1;
  }
  if (result.containsKey('amount')) {
    result.remove('income');
    result.remove('expense');
  }
  return result;
}

class MappingScreen extends StatefulWidget {
  const MappingScreen(
    this.api,
    this.calendar,
    this.file,
    this.info, {
    this.template,
    this.account,
    this.card,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final StatementFile file;
  final Inspection info;
  final ImportTemplate? template;
  final Account? account;
  final Debt? card;
  @override
  State<MappingScreen> createState() => _MappingScreenState();
}

class _MappingScreenState extends State<MappingScreen>
    with FieldFeedback<MappingScreen> {
  late var load = widget.api.calendarCatalog();
  late final templates = widget.info.templates.toList();
  ImportTemplate? selected;
  late Json mapping;
  bool separate = false;
  String? error, warning;
  late Account? account = widget.account?.archived == false
      ? widget.account
      : null;
  final defaults = <String, Category>{};
  late Debt? card = widget.card;
  final bindings = <String, ({String name, Json source})>{};

  @override
  void initState() {
    super.initState();
    final t = widget.template;
    if (t != null &&
        !templates.any((x) => x.id == t.id) &&
        t.format == widget.info.format &&
        listEquals(t.headers, widget.info.headers)) {
      templates.add(t);
    }
    final match = templates
        .where(
          (x) =>
              x.id == t?.id &&
              x.revision == t?.revision &&
              mapEquals(x.options, widget.info.options),
        )
        .firstOrNull;
    apply(match);
    if (t != null && match == null) {
      warning =
          'Настройки или заголовки изменились. Проверьте сопоставление заново.';
    }
  }

  void apply(ImportTemplate? t) {
    clearIssues();
    selected = t;
    mapping = t == null ? suggestColumns(widget.info.headers) : {...t.mapping};
    separate = mapping.containsKey('income') || mapping.containsKey('expense');
    warning = null;
    error = null;
  }

  bool get exact =>
      selected != null &&
      mapEquals(mapping, selected!.mapping) &&
      mapEquals(widget.info.options, selected!.options);
  bool validate() {
    final values = <int>{};
    for (final key in [
      'date',
      if (separate) ...['income', 'expense'] else 'amount',
    ]) {
      if (mapping[key] == null) {
        setState(() => error = 'Выберите столбец «${columns[key]}».');
        return false;
      }
    }
    for (final e in mapping.entries) {
      if (e.value is int && !values.add(e.value)) {
        setState(
          () => error =
              'Один столбец выбран дважды. Проверьте «${columns[e.key]}».',
        );
        return false;
      }
    }
    setState(() => error = null);
    return true;
  }

  Future<void> saveTemplate({bool update = false}) async {
    if (!validate()) return;
    final replace = update ? selected : null;
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _TemplateName(replace?.name),
    );
    if (!mounted || name == null) return;
    final input = <String, dynamic>{
      'name': name,
      'format': widget.info.format,
      'options': widget.info.options,
      'headers': widget.info.headers,
      'mapping': {...mapping},
    };
    late ImportTemplate saved;
    final result = await review(
      context,
      update ? 'Обновить шаблон?' : 'Сохранить шаблон?',
      '«$name» · ${widget.info.format}\nСохранятся настройки чтения и соответствия столбцов. Строки и суммы в шаблон не входят.',
      'Сохранить',
      (key, _) async {
        saved = await widget.api.saveImportTemplate(
          input,
          key,
          replace: replace,
        );
      },
      onInvalid: showIssues,
    );
    if (!mounted) return;
    setState(() {
      error = reviewNotice(result);
      if (result == ReviewResult.saved) {
        templates.removeWhere((t) => t.id == saved.id);
        templates.add(saved);
        apply(saved);
      }
    });
  }

  Future<void> bind(List<Account> accounts, {bool credit = false}) async {
    final label = await showDialog<String>(
      context: context,
      builder: (_) => const _TemplateName(null, binding: true),
    );
    if (label == null || !mounted) return;
    if (credit) {
      final d = await pickImportCard(context, widget.api);
      if (mounted && d != null) {
        changeField(
          () => bindings[label] = (
            name: 'Кредитная карта · ${d.name}',
            source: {'card_id': d.id},
          ),
        );
      }
      return;
    }
    final a = await pickAccount(
      context,
      accounts,
      heading: 'Счёт для «$label»',
    );
    if (mounted && a != null) {
      changeField(
        () => bindings[label] = (name: a.name, source: {'account_id': a.id}),
      );
    }
  }

  Future<void> submit() async {
    if (!validate()) return;
    final input = <String, dynamic>{
      if (card != null) 'card_id': card!.id else 'account_id': ?account?.id,
      if (mapping.containsKey('account') && bindings.isNotEmpty)
        'accounts': [
          for (final e in bindings.entries) {'label': e.key, ...e.value.source},
        ],
      if (exact) ...{
        'template_id': selected!.id,
        'template_revision': selected!.revision,
      } else ...{
        'options': widget.info.options,
        'mapping': {...mapping},
      },
      for (final e in defaults.entries)
        '${e.key.toLowerCase()}_category': e.value.reference,
    };
    late ImportBatch batch;
    final result = await review(
      context,
      'Сохранить предпросмотр?',
      '${widget.file.name} · Строк ${widget.info.count}\n${card?.name ?? account?.name ?? 'Счета определятся по строкам'}\nСервер сохранит распознанные строки. Операции и остатки пока не изменятся.',
      'Продолжить',
      (key, _) async {
        batch = await widget.api.uploadStatement(widget.file, input, key);
      },
      onInvalid: showIssues,
    );
    if (!mounted) return;
    if (result == ReviewResult.saved) {
      Navigator.pop(context, batch.id);
    } else if (reviewNotice(result) != null) {
      setState(() => error = reviewNotice(result));
    }
  }

  Widget column(String key) {
    final index = mapping[key] as int?;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ChoiceField(
            columns[key]!,
            {
              '': 'Не выбрано',
              for (int i = 1; i <= widget.info.headers.length; i++)
                '$i': columnLabel(widget.info.headers, i),
            },
            index?.toString() ?? '',
            (v) => changeField(() {
              if (v.isEmpty) {
                mapping.remove(key);
              } else {
                mapping[key] = int.parse(v);
              }
              error = null;
            }),
            icon: Icons.view_column_outlined,
          ),
          ?fieldHint('mapping.$key'),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Столбцы выписки')),
    body: LoadedBody(
      load,
      () => setState(() {
        load = widget.api.calendarCatalog();
      }),
      (catalog) {
        final accounts = catalog.active(widget.calendar.today);
        return Body(
          children: [
            const Text('Шаг 2 из 3 · Настройки', style: hint),
            smallGap,
            const LinearProgressIndicator(
              value: 2 / 3,
              color: pine,
              backgroundColor: Colors.white,
            ),
            gap,
            Panel(
              children: [
                Text(widget.file.name, style: section),
                smallGap,
                Text(
                  'Строк ${widget.info.count} · ${optionsLabel(widget.info.options)}',
                  style: hint,
                ),
                gap,
                if (templates.isNotEmpty)
                  ChoiceField(
                    'Шаблон',
                    {
                      '': 'По заголовкам',
                      for (final t in templates) t.id: t.name,
                    },
                    selected?.id ?? '',
                    (v) => setState(
                      () =>
                          apply(templates.where((t) => t.id == v).firstOrNull),
                    ),
                  ),
                ?fieldHint('template_id'),
                ?fieldHint('template_revision'),
                ?fieldHint('name'),
                ?fieldHint('options', nested: true),
                if (warning != null) ...[smallGap, Notice(warning!)],
                if (selected != null && !exact)
                  const Text(
                    'Разметка изменена. Без обновления шаблона применятся только текущие настройки.',
                    style: hint,
                  ),
                gap,
                const Label('Источник по умолчанию'),
                PickField(
                  text: card == null
                      ? account?.name ?? 'Указать для каждой строки'
                      : 'Кредитная карта · ${card!.name}',
                  icon: card == null
                      ? Icons.account_balance_wallet_outlined
                      : Icons.credit_card,
                  tap: () async {
                    if (card != null) {
                      final d = await pickImportCard(
                        context,
                        widget.api,
                        selected: card!.id,
                      );
                      if (mounted && d != null) {
                        changeField(() {
                          card = d;
                        });
                      }
                      return;
                    }
                    final a = await pickAccount(
                      context,
                      accounts,
                      heading: 'Счёт для выписки',
                      selected: account?.id,
                    );
                    if (mounted && a != null) {
                      changeField(() {
                        account = a;
                      });
                    }
                  },
                ),
                if (card == null)
                  TextButton.icon(
                    icon: const Icon(Icons.credit_card),
                    label: const Text('Выбрать кредитную карту'),
                    onPressed: () async {
                      final d = await pickImportCard(context, widget.api);
                      if (mounted && d != null) {
                        changeField(() {
                          card = d;
                          account = null;
                        });
                      }
                    },
                  )
                else
                  const Text(
                    'Списания станут покупками. Для поступлений укажите возврат или погашение.',
                    style: hint,
                  ),
                if (account != null || card != null)
                  TextButton(
                    onPressed: () => changeField(() {
                      account = null;
                      card = null;
                    }),
                    child: Text(card == null ? 'Убрать счёт' : 'Убрать карту'),
                  ),
                ?fieldHint('account_id'),
                ?fieldHint('card_id'),
                if (accounts.isEmpty && card == null)
                  const Notice(
                    'Для погашения долга понадобится активный денежный счёт.',
                    error: false,
                  ),
              ],
            ),
            gap,
            Panel(
              children: [
                const Text('Дата и движение денег', style: section),
                smallGap,
                const Text(
                  'Проверьте подсказки по заголовкам. Каждый столбец можно использовать один раз.',
                  style: hint,
                ),
                gap,
                ?fieldHint('mapping'),
                column('date'),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Приход и расход отдельно'),
                  value: separate,
                  onChanged: (v) => changeField(() {
                    separate = v;
                    for (final k in [
                      'income',
                      'expense',
                      'amount',
                      'positive_expense',
                    ]) {
                      mapping.remove(k);
                    }
                  }),
                ),
                if (separate) ...[
                  column('income'),
                  column('expense'),
                ] else ...[
                  column('amount'),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Расход со знаком плюс'),
                    value: mapping['positive_expense'] == true,
                    onChanged: (v) => changeField(() {
                      if (v) {
                        mapping['positive_expense'] = true;
                      } else {
                        mapping.remove('positive_expense');
                      }
                    }),
                  ),
                ],
              ],
            ),
            gap,
            Panel(
              children: [
                const Text('Детали операций', style: section),
                smallGap,
                const Text(
                  'Необязательные поля помогают найти совпадения. MCC можно пропустить.',
                  style: hint,
                ),
                gap,
                for (final k in [
                  'description',
                  'merchant',
                  'mcc',
                  'external_id',
                  'currency',
                  'account',
                ])
                  column(k),
                if (mapping.containsKey('account')) ...[
                  const Text(
                    'Укажите названия счетов точно как в файле. Несопоставленные строки можно уточнить позже.',
                    style: hint,
                  ),
                  ?fieldHint('accounts'),
                  for (final (i, e) in bindings.entries.indexed) ...[
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(e.key),
                      subtitle: Text(e.value.name),
                      trailing: IconButton(
                        onPressed: () => changeField(() {
                          bindings.remove(e.key);
                        }),
                        icon: const Icon(Icons.close),
                      ),
                    ),
                    ?fieldHint('accounts[$i]', nested: true),
                  ],
                  if (bindings.length < 100 && accounts.isNotEmpty)
                    TextButton(
                      onPressed: () => bind(accounts),
                      child: const Text('Связать название со счётом'),
                    ),
                  if (bindings.length < 100)
                    TextButton(
                      onPressed: () => bind(accounts, credit: true),
                      child: const Text('Связать название с кредитной картой'),
                    ),
                ],
              ],
            ),
            gap,
            ExpansionTile(
              title: const Text('Категории по умолчанию'),
              subtitle: const Text('Если не подошли правила и MCC'),
              children: [
                for (final kind in ['EXPENSE', 'INCOME'])
                  ListTile(
                    title: Text(kindLabel(kind)),
                    subtitle: Text(defaults[kind]?.name ?? 'Проверить вручную'),
                    trailing: defaults[kind] == null
                        ? const Icon(Icons.chevron_right)
                        : IconButton(
                            onPressed: () =>
                                changeField(() => defaults.remove(kind)),
                            icon: const Icon(Icons.clear),
                          ),
                    onTap: () async {
                      final c = await pickCategory(
                        context,
                        catalog.choices(kind),
                        selected: defaults[kind]?.id,
                      );
                      if (mounted && c != null) {
                        changeField(() {
                          defaults[kind] = c;
                        });
                      }
                    },
                  ),
              ],
            ),
            gap,
            ?fieldHint('expense_category', nested: true),
            ?fieldHint('income_category', nested: true),
            if (selected != null && !exact)
              OutlinedButton(
                onPressed: () => saveTemplate(update: true),
                child: const Text('Обновить шаблон'),
              ),
            OutlinedButton.icon(
              onPressed: saveTemplate,
              icon: const Icon(Icons.bookmark_border),
              label: Text(
                selected == null
                    ? 'Сохранить шаблон'
                    : 'Сохранить как новый шаблон',
              ),
            ),
            if (error != null) ...[gap, Notice(error!)],
            gap,
            Primary('Перейти к предпросмотру', submit),
          ],
        );
      },
    ),
  );
}

class _TemplateName extends StatefulWidget {
  const _TemplateName(this.name, {this.binding = false});
  final String? name;
  final bool binding;
  @override
  State<_TemplateName> createState() => _TemplateNameState();
}

class _TemplateNameState extends State<_TemplateName> {
  late final value = TextEditingController(text: widget.name);
  @override
  void dispose() {
    value.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.binding ? 'Название счёта в файле' : 'Название шаблона'),
    content: TextField(
      controller: value,
      autofocus: true,
      maxLength: widget.binding ? 100 : 120,
      onChanged: (_) => setState(() {}),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: value.text.trim().isEmpty
            ? null
            : () => Navigator.pop(context, value.text.trim()),
        child: const Text('Далее'),
      ),
    ],
  );
}
