import 'models.dart';
import 'validation.dart';

class ApiError implements Exception {
  const ApiError(this.code, {this.status = 0, this.details});
  final String code;
  final int status;
  final Json? details;

  bool get uncertain => status == 0 || status >= 500 || status == 408;

  List<FieldIssue> get fields =>
      !uncertain && (code == 'VALIDATION_FAILED' || code == 'INVALID_QUERY')
      ? FieldIssue.parse(details)
      : const [];

  String get message {
    final issues = fields;
    if (issues.isNotEmpty) {
      return issues.map((e) => e.summary).join('\n');
    }
    return _message;
  }

  String get _message => switch (code) {
    'IMPORT_LIMIT' =>
      'Превышен лимит выписки. До 20 МиБ, 10 000 строк и 256 столбцов.',
    'IMPORT_RATE_LIMIT' => 'Слишком много загрузок. Повторите через минуту.',
    'IMPORT_INVALID_MAPPING' =>
      'Проверьте заголовки, порядок столбцов и настройки чтения.',
    'IMPORT_INVALID_FILE' => _fileMessage(details),
    'INVALID_MULTIPART' ||
    'UNSUPPORTED_MEDIA_TYPE' => 'Не удалось передать файл и параметры импорта.',
    'INVALID_CREDENTIALS' =>
      'Проверьте почту и пароль. Для входа подтвердите адрес.',
    'UNAUTHORIZED' => 'Сессия завершена. Войдите снова.',
    'UNKNOWN_TIMEZONE' => 'Не удалось определить часовой пояс профиля.',
    'INVALID_TOKEN' => 'Код неверный или устарел. Запросите новый.',
    'TOO_MANY_REQUESTS' => 'Слишком много попыток. Попробуйте через минуту.',
    'INVALID_QUERY' => 'Проверьте параметры запроса.',
    'VALIDATION_FAILED' => 'Проверьте введённые данные.',
    'FINANCE_BEFORE_OPENING' =>
      'Выберите дату не раньше начала учёта по этому счёту.',
    'FINANCE_ARCHIVED' => 'Счёт или категория в архиве. Обновите данные.',
    'FINANCE_ARCHIVE_CONFIRMATION_REQUIRED' =>
      'Не удалось проверить привязки. Обновите счёт перед архивированием.',
    'FINANCE_CONFLICT' =>
      'Данные изменились. Сверьте изменения с актуальной версией.',
    'FINANCE_HAS_REFUNDS' =>
      'Сначала отмените связанные возвраты в карточке покупки.',
    'FINANCE_REFUND_LIMIT' => 'Превышен остаток покупки или части. Откройте покупку заново и проверьте суммы.',
    'NEGATIVE_BALANCE_CONFIRMATION_REQUIRED' =>
      'Не удалось проверить отрицательный остаток. Операция не проведена.',
    'BALANCE_REVIEW_CHANGED' =>
      'Остатки изменились. Проверьте операцию ещё раз.',
    'INVALID_ALLOCATION_CONFIRMATION' =>
      'Подтверждение недействительно. Проверьте операцию ещё раз.',
    'IMPORT_PREVIEW_CHANGED' =>
      'Расчёт выписки изменился. Обновите предпросмотр.',
    'ALLOCATION_CONFIRMATION_REQUIRED' =>
      'Расход затронет накопления. Операция не проведена.',
    'NOT_FOUND' => 'Запись больше недоступна. Обновите данные.',
    'NETWORK' => 'Нет связи с сервером. Проверьте подключение и повторите.',
    'STORAGE' =>
      'Защищённое хранилище недоступно. Разблокируйте устройство и повторите.',
    'INVALID_RESPONSE' => 'Не удалось прочитать ответ сервера.',
    _ => 'Сервис временно недоступен. Попробуйте снова.',
  };
}

String _fileMessage(Json? details) {
  final issue = switch (details?['reason']) {
    'CSV_QUOTE' => 'Проверьте кавычки в CSV.',
    'CSV_ENCODING' => 'Выберите другую кодировку CSV.',
    'CSV_DELIMITER' => 'Выберите разделитель вручную.',
    'INVALID_HEADER' => 'Проверьте номер строки и названия столбцов.',
    'FORMULA_NOT_ALLOWED' => 'Выгрузите значения без формул на всех листах.',
    'INVALID_XLSX' => 'Проверьте книгу XLSX. Шифрование и встроенные объекты не поддерживаются.',
    'NO_ROWS' => 'После заголовков нет данных.',
    _ => 'Проверьте имя и содержимое файла CSV или XLSX.',
  };
  return [
    issue,
    if (details?['row'] != null) 'Строка ${details!['row']}',
    if (details?['column'] != null) 'Столбец ${details!['column']}',
  ].join(' · ');
}
