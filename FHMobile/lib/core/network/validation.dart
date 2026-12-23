import 'models.dart';

class FieldIssue {
  const FieldIssue(this.path, this.code, this.message);
  final String path, code, message;

  String get summary => '$label — $message';

  static final _path = RegExp(
    r'^[a-z][a-z0-9_]*(\[[0-9]+\])?(\.[a-z][a-z0-9_]*(\[[0-9]+\])?)*$',
  );
  static List<FieldIssue> parse(Json? details) {
    final raw = details?['fields'];
    if (raw is! List) return const [];
    final found = <FieldIssue>[];
    for (final item in raw.whereType<Json>()) {
      final path = item['field'],
          code = item['code'],
          message = item['message'];
      if (path is! String ||
          !_path.hasMatch(path) ||
          code is! String ||
          message is! String ||
          message.trim().isEmpty) {
        continue;
      }
      found.add(FieldIssue(path, code, message.trim()));
    }
    return found;
  }

  String get label => path
      .split('.')
      .map((part) {
        final i = part.indexOf('[');
        final name = i < 0 ? part : part.substring(0, i);
        final text = _labels[name] ?? name;
        if (i < 0) return text;
        final n = int.tryParse(part.substring(i + 1, part.length - 1));
        return n == null ? text : '$text ${n + 1}';
      })
      .join(' · ');
}

const _labels = {
  'from': 'Начало периода',
  'to': 'Конец периода',
  'known_at': 'Дата среза',
  'include_archived': 'Показывать архивные',
  'unread_only': 'Только непрочитанные',
  'cursor': 'Страница',
  'limit': 'Число записей',
  'platform': 'Платформа',
  'operation_id': 'Операция',
  'currency': 'Валюта',
  'account_id': 'Счёт',
  'target_account_id': 'Счёт зачисления',
  'card_id': 'Кредитная карта',
  'name': 'Название',
  'label': 'Метка',
  'kind': 'Тип',
  'amount': 'Сумма',
  'description': 'Комментарий',
  'external_id': 'Внешний ID',
  'income': 'Приход',
  'expense': 'Расход',
  'positive_expense': 'Расход со знаком плюс',
  'merchant': 'Продавец',
  'mcc': 'Код продавца',
  'business_date': 'Дата операции',
  'date': 'Дата',
  'opening_date': 'Дата начала учёта',
  'opening_balance': 'Начальный остаток',
  'actual_balance': 'Фактический остаток',
  'category': 'Категория',
  'user_category_id': 'Личная категория',
  'system_code': 'Системная категория',
  'allocations': 'Часть',
  'allocation_id': 'Часть операции',
  'necessity': 'Обязательность',
  'refund_parts': 'Часть возврата',
  'total_limit': 'Общий лимит',
  'limits': 'Лимит',
  'accounts': 'Привязка',
  'mapping': 'Столбцы выписки',
  'account': 'Счёт в выписке',
  'items': 'Решение',
  'number': 'Номер строки',
  'numbers': 'Строка для повтора',
  'pair_number': 'Номер парной строки',
  'purchase_number': 'Строка покупки',
  'purchase_id': 'Покупка',
  'fact_id': 'Запись в учёте',
  'occurrence_id': 'Событие',
  'occurrence_revision': 'Версия события',
  'expense_category': 'Категория расходов',
  'income_category': 'Категория доходов',
  'template_id': 'Шаблон',
  'template_revision': 'Версия шаблона',
  'confirm_rebase': 'Перенос начала учёта',
  'header_row': 'Строка заголовков',
  'sheet': 'Лист',
  'encoding': 'Кодировка',
  'delimiter': 'Разделитель',
  'split': 'Состав платежа',
  'principal': 'Основной долг',
  'interest': 'Проценты',
  'fees': 'Комиссии',
  'penalties': 'Штрафы',
  'strategy': 'Стратегия погашения',
  'alternative': 'Вариант распределения',
  'target_id': 'Долг для переноса',
  'basis': 'Основа расчёта',
  'debt_extra': 'Доплата по долгам',
  'debt_targets': 'Назначение доплаты',
  'confirmed_balance': 'Подтверждённый остаток',
  'reference': 'Документ или источник',
  'debt_id': 'Долг',
  'debt_revision': 'Версия долга',
  'installment_id': 'Взнос',
  'credit_limit': 'Кредитный лимит',
  'creditor': 'Кредитор',
  'opening_source': 'Источник остатка',
  'periods': 'Количество месяцев',
  'timing': 'Период округления',
  'rounding': 'Округление',
  'rate_changes': 'Изменение ставки',
  'allow_shorten': 'Сокращение срока',
  'allow_lower': 'Уменьшение платежа',
  'terms': 'Условия',
  'annual_rate': 'Годовая ставка',
  'method': 'Метод расчёта',
  'day_count': 'Дни в году',
  'minimum_payment': 'Минимальный платёж',
  'first_due_date': 'Первый платёж',
  'due_dates': 'Дата платежа',
  'monthly_budget': 'Месячный бюджет',
  'extra': 'Доплата',
  'extras': 'Доплата',
  'budgets': 'Бюджет',
  'options': 'Параметры',
  'parameters': 'Параметры',
  'as_of': 'Дата расчёта',
  'months': 'Месяц',
  'month': 'Месяц',
  'horizon': 'Горизонт',
  'min_free': 'Свободный минимум',
  'overrides': 'Месяц плана',
  'category_caps': 'Лимит категории',
  'target_amount': 'Целевая сумма',
  'target_date': 'Срок цели',
  'goals': 'Цель',
  'priority': 'Приоритет',
  'reserve': 'Подушка',
  'months_target': 'Число месяцев',
  'custom_target_amount': 'Размер подушки',
  'essential_monthly': 'Обязательные расходы',
  'start_date': 'Начало',
  'end_date': 'Окончание',
  'frequency': 'Периодичность',
  'interval': 'Интервал',
  'effective_from': 'Дата изменения',
  'adjusted_amount': 'Уточнённая сумма',
  'reason': 'Причина',
  'timezone': 'Часовой пояс',
  'email': 'Электронная почта',
  'new_email': 'Новая почта',
  'password': 'Пароль',
  'current_password': 'Текущий пароль',
  'new_password': 'Новый пароль',
  'token': 'Код',
  'expected_revision': 'Версия данных',
  'confirm': 'Подтверждение',
  'body': 'Данные формы',
};
