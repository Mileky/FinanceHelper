import 'package:material_ui/material_ui.dart';

import '../../core/network/calendar_models.dart';
import '../../core/network/debt_models.dart';
import '../../core/network/api.dart';
import '../../core/network/errors.dart';
import '../../core/network/import_models.dart';
import '../../core/network/models.dart';
import '../../core/ui/date_field.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import '../calendar/calendar_ui.dart';
import '../form_widgets.dart';

export '../../core/business_calendar.dart';
export '../../core/network/api.dart';
export '../../core/network/calendar_models.dart';
export '../../core/network/errors.dart';
export '../../core/network/import_models.dart';
export '../../core/network/models.dart' hide Page;
export '../../core/ui/command.dart';
export '../../core/ui/finance_fields.dart';
export '../../core/ui/money.dart';
export '../../core/ui/style.dart';
export '../calendar/calendar_ui.dart'
    show StateLabel, reviewNotice, chooseValue, amberInk;
export '../form_widgets.dart';

const batchLabels = {
  'PREVIEW': 'Предпросмотр',
  'PROCESSING': 'Обработка',
  'PARTIAL': 'Частично обработан',
  'COMPLETED': 'Завершён',
  'CANCELLED': 'Отменён',
};
String batchLabel(ImportBatch batch) => switch (batch.delivery) {
  ImportDelivery.waiting => 'Ожидает обработки',
  ImportDelivery.running => 'Обрабатывается',
  ImportDelivery.stopped => 'Обработка остановлена',
  null => batchLabels[batch.status] ?? batch.status,
};

String deliveryMessage(ImportBatch batch) => switch (batch.delivery) {
  ImportDelivery.waiting =>
    'Задание в очереди. Сервер ожидает начала обработки или повторной попытки.',
  ImportDelivery.running =>
    'Сервер обрабатывает строки выписки. Экран можно закрыть.',
  ImportDelivery.stopped => switch (batch.deliveryReason) {
    'PUBLISH_FAILED' => 'Не удалось передать задание на обработку. Автоматические попытки закончились.',
    'DEAD_LETTERED' =>
      'Сервер не смог завершить обработку. Задание передано в очередь ошибок.',
    'SOURCE_UNAVAILABLE' =>
      'Исходное задание недоступно. Нужно проверить историю этого импорта.',
    _ => 'Сервер остановил обработку и не указал причину.',
  },
  null => 'Обработка идёт в фоне. Этот экран можно закрыть.',
};

class BatchLabel extends StatelessWidget {
  const BatchLabel(this.batch, {super.key});
  final ImportBatch batch;
  @override
  Widget build(BuildContext context) =>
      StateLabel(batchLabel(batch), switch (batch.delivery) {
        ImportDelivery.stopped => danger,
        ImportDelivery.waiting => amberInk,
        _ => statusColor(batch.status),
      });
}

const rowLabels = {
  'NEEDS_REVIEW': 'На проверке',
  'READY': 'Готово',
  'QUEUED': 'В очереди',
  'FAILED': 'С ошибкой',
  'CREATED': 'Создано',
  'LINKED': 'Связано',
  'SKIPPED': 'Пропущено',
};
const columns = {
  'date': 'Дата',
  'amount': 'Сумма',
  'income': 'Приход',
  'expense': 'Расход',
  'description': 'Описание',
  'merchant': 'Продавец',
  'mcc': 'MCC',
  'external_id': 'Внешний ID',
  'account': 'Счёт в выписке',
  'currency': 'Валюта',
};
const delimiters = {
  '': 'Определить автоматически',
  ';': 'Точка с запятой',
  ',': 'Запятая',
  '\t': 'Табуляция',
  '|': 'Вертикальная черта',
};
const sourceLabels = {
  'MCC': 'По MCC',
  'RULE': 'Личное правило',
  'DEFAULT': 'Для этой выписки',
  'MODEL': 'Подсказка модели',
  'USER': 'Ваш выбор',
  'MANUAL': 'Вручную',
};
const issues = {
  'CARD_CREDIT_REVIEW':
      'Уточните поступление на карту. Это может быть возврат или погашение.',
  'CARD_DEBIT_REVIEW': 'Проверьте покупку по кредитной карте.',
  'CARD_ORIGINAL': 'Есть подходящая покупка по карте.',
  'CANCELLED': 'Обработка отменена.',
  'ACCOUNT_REQUIRED': 'Выберите счёт.',
  'CATEGORY_REQUIRED': 'Выберите категорию.',
  'ALREADY_IMPORTED': 'Уже учтено. Повторного движения денег не будет.',
  'POSSIBLE_DUPLICATE': 'Возможный дубль. Сравните с другими операциями.',
  'SIMILAR_ROW': 'Похожая строка в этом файле.',
  'SAME_EXTERNAL_ID': 'В файле повторяется внешний ID.',
  'DUPLICATE_EXTERNAL_ID': 'Повтор внешнего ID. Проверьте обе строки.',
  'DUPLICATE_REFERENCE': 'Строка или внешний ID уже учтены.',
  'POSSIBLE_TRANSFER': 'Возможен перевод между своими счетами.',
  'POSSIBLE_REFUND': 'Проверьте, не возврат ли это покупки.',
  'POSSIBLE_DEBT_PAYMENT': 'Возможен платёж по долгу.',
  'AMBIGUOUS_RULE': 'Подходит несколько правил категорий.',
  'SCHEDULE_MATCH': 'Есть совпадение в календаре.',
  'MODEL_REVIEW': 'Проверьте подсказку модели.',
  'BEFORE_OPENING': 'Дата раньше начала учёта по счёту.',
  'FUTURE_DATE': 'Нужна дата не позднее сегодняшней.',
  'PAIR_RELEASED': 'Связь с парной строкой снята.',
  'INVALID_DATE': 'Исправьте дату.',
  'INVALID_ACCOUNT': 'Уточните счёт.',
  'INVALID_AMOUNT': 'Некорректная или нулевая сумма.',
  'INVALID_CURRENCY': 'Поддерживаются только рубли.',
  'EXTRA_COLUMNS': 'В строке больше столбцов, чем в заголовке.',
  'INVALID_DESCRIPTION': 'Проверьте описание.',
  'INVALID_MCC': 'MCC должен содержать четыре цифры.',
  'INVALID_MERCHANT': 'Проверьте название продавца.',
  'INVALID_EXTERNAL_ID': 'Проверьте внешний ID.',
  'INVALID_ROW': 'Проверьте содержимое строки.',
  'INVALID_DECISION': 'Обновите решение для этой строки.',
  'CONFLICT': 'Данные изменились. Проверьте решение заново.',
  'ARCHIVED': 'Счёт или категория в архиве.',
  'MONEY_RANGE': 'Сумма вне допустимого диапазона.',
  'NOT_FOUND': 'Связанная запись недоступна.',
  'REFUND_LIMIT': 'Сумма больше доступного возврата.',
  'ALLOCATION_CONFIRMATION_REQUIRED':
      'Затронуты накопления. Проверьте суммы перед повтором.',
};
String issue(String code) => issues[code] ?? 'Проверьте строку · $code';
Color statusColor(String status) => switch (status) {
  'NEEDS_REVIEW' || 'PARTIAL' => amberInk,
  'FAILED' => danger,
  'SKIPPED' || 'CANCELLED' => muted,
  'QUEUED' || 'PROCESSING' => blueInk,
  _ => pine,
};
String rowKindLabel(ImportRow row) =>
    row.cardId != null &&
        !row.edited &&
        row.status == 'NEEDS_REVIEW' &&
        row.direction == 'INCOME'
    ? 'Поступление на карту'
    : kindLabel(row.kind);

String kindLabel(String kind) => switch (kind) {
  'CARD_PURCHASE' => 'Покупка по карте',
  'CARD_REFUND' => 'Возврат на карту',
  'DEBT_PAYMENT' => 'Платёж по долгу',
  '' => 'Тип не определён',
  _ => operationLabel(kind),
};
String accountName(CalendarCatalog c, String? id) =>
    c.accounts[id]?.name ?? 'Счёт не выбран';
String rowDate(ImportRow r) =>
    r.day == null ? 'Дата не определена' : localDay(r.day!);
String rowAmount(ImportRow r) => r.amount == '0.00'
    ? 'Нет суммы'
    : '${r.direction == 'EXPENSE'
          ? '−'
          : r.direction == 'INCOME'
          ? '+'
          : ''}${rub(r.amount)}';
String? categorySourceLabel(ImportRow row) {
  if (row.categorySource == 'MODEL' && !row.modelHint) return null;
  if (row.edited && !row.modelHint && row.categoryId != null) {
    return 'Ваш выбор';
  }
  return sourceLabels[row.categorySource] ?? row.categorySource;
}

List<String> reasons(ImportRow r) {
  final warnings = r.warnings.toSet();
  if (warnings.contains('MODEL_REVIEW')) {
    if (!r.modelHint) warnings.remove('MODEL_REVIEW');
    if (r.modelHint || (r.edited && r.categoryId != null)) {
      warnings.remove('CATEGORY_REQUIRED');
    }
  }
  return {?r.error, ...r.errors, ...warnings}.map(issue).toList();
}

class ModelCategoryNotice extends StatelessWidget {
  const ModelCategoryNotice(this.row, this.selected, {super.key});
  final ImportRow row;
  final Category? selected;
  @override
  Widget build(BuildContext context) {
    if (!row.modelHint || selected == null || !row.acceptsCategory(selected!)) {
      return const SizedBox.shrink();
    }
    return const Padding(
      padding: EdgeInsets.only(top: 8),
      child: Text(
        'Категорию предложила модель. Проверьте её или выберите другую до подтверждения.',
        style: hint,
      ),
    );
  }
}

String columnLabel(List<String> headers, int index) =>
    '$index · ${headers[index - 1]}';
String optionsLabel(Json opts) => [
  if (opts['sheet'] != null) opts['sheet'],
  if (opts['encoding'] != null) opts['encoding'],
  if (opts['delimiter'] != null) delimiters[opts['delimiter']],
  'Заголовок в строке ${opts['header_row'] ?? 1}',
].join(' · ');
Future<T?> pushImport<T>(BuildContext context, Widget screen) =>
    Navigator.push<T>(context, MaterialPageRoute(builder: (_) => screen));

Future<Debt?> pickImportCard(
  BuildContext context,
  FinanceApi api, {
  String? selected,
}) async {
  try {
    final cards = (await api.debts()).where((d) => d.card && !d.closed);
    if (!context.mounted) return null;
    if (cards.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Добавьте кредитную карту в разделе «Долги и кредиты».',
          ),
        ),
      );
      return null;
    }
    final id = await chooseValue(context, 'Кредитная карта', {
      for (final d in cards) d.id: '${d.name} · ${d.creditor}',
    }, selected: selected);
    return cards.where((d) => d.id == id).firstOrNull;
  } on ApiError catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    }
    return null;
  }
}

String sourceName(
  ImportRow row,
  CalendarCatalog catalog,
  Map<String, String> cards,
) {
  if (row.cardId == null) return accountName(catalog, row.accountId);
  final name = cards[row.cardId] ?? 'Кредитная карта';
  return row.accountId == null
      ? name
      : '${accountName(catalog, row.accountId)} → $name';
}

class RowCard extends StatelessWidget {
  const RowCard(
    this.row,
    this.catalog,
    this.open, {
    this.cards = const {},
    super.key,
  });
  final Map<String, String> cards;
  final ImportRow row;
  final CalendarCatalog catalog;
  final VoidCallback open;
  @override
  Widget build(BuildContext context) {
    final r = row,
        issues = reasons(row),
        cat = catalog.categories[r.categoryId];
    final source = categorySourceLabel(r);
    final detail = [
      if (cat != null) cat.name,
      if (source != null && cat != null) source,
      if (r.decision['action'] == 'LINK_EXISTING') 'Без повторной записи',
      if (r.purchaseNumber != null) 'Покупка №${r.purchaseNumber}',
      if (r.pair != null) 'Пара №${r.pair}',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: Colors.white,
        clipBehavior: Clip.antiAlias,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          onTap: open,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    Text('№${r.number} · ${rowDate(r)}', style: hint),
                    StateLabel(
                      rowLabels[r.status] ?? r.status,
                      statusColor(r.status),
                    ),
                  ],
                ),
                smallGap,
                Metric(
                  rowKindLabel(r),
                  rowAmount(r),
                  color: r.direction == 'INCOME' ? pine : ink,
                ),
                if (r.description.isNotEmpty)
                  Text(
                    r.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                smallGap,
                Text(sourceName(r, catalog, cards), style: hint),
                if (detail.isNotEmpty) Text(detail, style: hint),
                if (issues.isNotEmpty &&
                    (!r.edited ||
                        r.status == 'NEEDS_REVIEW' ||
                        r.status == 'FAILED')) ...[
                  smallGap,
                  Text(
                    issues.first,
                    style: TextStyle(color: statusColor(r.status)),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class ImportDateField extends StatelessWidget {
  const ImportDateField(
    this.day,
    this.onChange, {
    required this.today,
    this.first,
    super.key,
  });
  final DateTime? day, first;
  final DateTime today;
  final ValueChanged<DateTime> onChange;

  @override
  Widget build(BuildContext context) {
    final date = day;
    final start = first ?? DateTime(1900);
    if (date != null && !date.isBefore(start) && !date.isAfter(today)) {
      return DateField(date, onChange, today: today, first: start);
    }
    return PickField(
      text: 'Уточнить дату',
      icon: Icons.event,
      tap: () async {
        final selected = await showDatePicker(
          context: context,
          initialDate: today,
          firstDate: start,
          lastDate: today,
          currentDate: today,
        );
        if (context.mounted && selected != null) onChange(selected);
      },
    );
  }
}
