import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/network/debt_models.dart';
import '../../core/ui/field_feedback.dart';
import 'import_ui.dart';
import 'mapping_screen.dart';

Future<XFile?> selectStatement() => openFile(
  acceptedTypeGroups: const [
    XTypeGroup(
      label: 'CSV и XLSX',
      extensions: ['csv', 'xlsx'],
      mimeTypes: [
        'text/csv',
        'text/plain',
        'application/csv',
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      ],
      uniformTypeIdentifiers: [
        'public.comma-separated-values-text',
        'public.delimited-values-text',
        'org.openxmlformats.spreadsheetml.sheet',
      ],
    ),
  ],
);

class FileSetup extends StatefulWidget {
  const FileSetup(
    this.api,
    this.calendar, {
    this.account,
    this.card,
    this.template,
    this.pick = selectStatement,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final Account? account;
  final Debt? card;
  final ImportTemplate? template;
  final Future<XFile?> Function() pick;
  @override
  State<FileSetup> createState() => _FileSetupState();
}

class _FileSetupState extends State<FileSetup> with FieldFeedback<FileSetup> {
  StatementFile? file;
  bool busy = false;
  String? error;
  Inspection? inspection;
  final header = TextEditingController(text: '1'),
      sheet = TextEditingController();
  String delimiter = '', encoding = 'UTF-8';
  List<String> sheets = [];
  @override
  void dispose() {
    header.dispose();
    sheet.dispose();
    super.dispose();
  }

  Future<void> choose() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final selected = await widget.pick();
      if (selected == null || !mounted) return;
      clearIssues();
      file = null;
      inspection = null;
      final name = selected.name.toLowerCase();
      if (!name.endsWith('.csv') && !name.endsWith('.xlsx')) {
        throw const ApiError('IMPORT_INVALID_FILE');
      }
      if (await selected.length() > StatementFile.maxBytes) {
        throw const ApiError('IMPORT_LIMIT');
      }
      final bytes = await selected.readAsBytes();
      if (bytes.isEmpty) throw const ApiError('IMPORT_INVALID_FILE');
      if (bytes.length > StatementFile.maxBytes) {
        throw const ApiError('IMPORT_LIMIT');
      }
      if (!mounted) return;
      file = StatementFile(selected.name, bytes);
      final opts = widget.template?.format == (file!.csv ? 'CSV' : 'XLSX')
          ? widget.template!.options
          : <String, dynamic>{};
      inspection = null;
      sheets = [];
      header.text = '${opts['header_row'] ?? 1}';
      sheet.text = opts['sheet'] ?? '';
      delimiter = opts['delimiter'] ?? '';
      encoding = opts['encoding'] ?? 'UTF-8';
    } on ApiError catch (e) {
      error = e.message;
    } catch (_) {
      error = 'Не удалось прочитать файл. Проверьте доступ и повторите выбор.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void invalidate() {
    changeField(() {
      inspection = null;
      error = null;
    });
  }

  Future<void> inspect() async {
    final n = int.tryParse(header.text.trim());
    if (n == null || n < 1 || n > 100) {
      setState(() => error = 'Укажите строку заголовков от 1 до 100.');
      return;
    }
    final f = file!;
    final options = <String, dynamic>{
      'header_row': n,
      if (f.csv) ...{
        'encoding': encoding,
        if (delimiter.isNotEmpty) 'delimiter': delimiter,
      } else if (sheet.text.trim().isNotEmpty)
        'sheet': sheet.text.trim(),
    };
    setState(() {
      busy = true;
      inspection = null;
      error = null;
    });
    try {
      final result = await widget.api.inspectStatement(f, options);
      if (!mounted) return;
      inspection = result;
      sheets = result.sheets;
      if (!f.csv) sheet.text = result.options['sheet'] ?? '';
      if (result.headers.isEmpty || result.count == 0) {
        error = 'Нет строк с данными. Уточните лист и строку заголовков.';
      }
    } on ApiError catch (e) {
      error = formError(e, {
        'header_row',
        'options.header_row',
        if (f.csv) ...{
          'encoding',
          'options.encoding',
          'delimiter',
          'options.delimiter',
        } else ...{
          'sheet',
          'options.sheet',
        },
      });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> map() async {
    final id = await pushImport<String>(
      context,
      MappingScreen(
        widget.api,
        widget.calendar,
        file!,
        inspection!,
        account: widget.account,
        card: widget.card,
        template: widget.template,
      ),
    );
    if (mounted && id != null) Navigator.pop(context, id);
  }

  @override
  Widget build(BuildContext context) {
    final f = file, found = inspection;
    return Scaffold(
      appBar: AppBar(title: const Text('Выбор выписки')),
      body: AbsorbPointer(
        absorbing: busy,
        child: Body(
          children: [
            const Text('Шаг 1 из 3 · Файл', style: hint),
            smallGap,
            const LinearProgressIndicator(
              value: 1 / 3,
              color: pine,
              backgroundColor: Colors.white,
            ),
            gap,
            Panel(
              children: [
                if (widget.template != null) ...[
                  Text('Шаблон «${widget.template!.name}»', style: section),
                  gap,
                ],
                if (f != null) ...[
                  Text(f.name, style: section),
                  Text('${(f.bytes.length / 1024).ceil()} КиБ', style: hint),
                ] else ...[
                  const Text('Выписка в рублях', style: section),
                  smallGap,
                  const Text(
                    'CSV или XLSX · До 20 МиБ, 10 000 строк и 256 столбцов. В книге не должно быть формул.',
                    style: hint,
                  ),
                ],
                gap,
                OutlinedButton.icon(
                  onPressed: choose,
                  icon: const Icon(Icons.file_open_outlined),
                  label: Text(f == null ? 'Выбрать файл' : 'Заменить файл'),
                ),
              ],
            ),
            if (f != null) ...[
              gap,
              Panel(
                children: [
                  const Label('Номер строки с заголовками'),
                  TextField(
                    controller: header,
                    onChanged: (_) => invalidate(),
                    keyboardType: TextInputType.number,
                  ),
                  ?fieldHint('header_row'),
                  ?fieldHint('options.header_row'),
                  gap,
                  if (f.csv) ...[
                    ChoiceField(
                      'Кодировка',
                      const {'UTF-8': 'UTF-8', 'Windows-1251': 'Windows-1251'},
                      encoding,
                      (v) {
                        encoding = v;
                        invalidate();
                      },
                    ),
                    ?fieldHint('encoding'),
                    ?fieldHint('options.encoding'),
                    gap,
                    ChoiceField('Разделитель', delimiters, delimiter, (v) {
                      delimiter = v;
                      invalidate();
                    }),
                    ?fieldHint('delimiter'),
                    ?fieldHint('options.delimiter'),
                  ] else if (sheets.isEmpty) ...[
                    const Label('Лист в книге'),
                    TextField(
                      controller: sheet,
                      onChanged: (_) => invalidate(),
                      decoration: const InputDecoration(
                        hintText: 'Первый лист',
                      ),
                    ),
                  ] else
                    ChoiceField(
                      'Лист в книге',
                      {for (final s in sheets) s: s},
                      sheet.text,
                      (v) {
                        sheet.text = v;
                        invalidate();
                      },
                    ),
                  ?fieldHint('sheet'),
                  ?fieldHint('options.sheet'),
                ],
              ),
              gap,
              const Text(
                'Для проверки файл отправится на сервер приложения. В истории пока ничего не появится.',
                style: hint,
              ),
            ],
            if (error != null) ...[gap, Notice(error!)],
            if (busy || f != null && found == null) ...[
              gap,
              Primary('Проверить структуру', inspect, busy: busy),
            ],
            if (found != null) ...[
              gap,
              Panel(
                children: [
                  Text(
                    'Строк · ${found.count}   Столбцов · ${found.headers.length}',
                    style: section,
                  ),
                  smallGap,
                  Text(optionsLabel(found.options), style: hint),
                  smallGap,
                  Text(
                    found.headers.take(8).join('  ·  '),
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (found.templates.isNotEmpty)
                    Text(
                      'Подходящие шаблоны · ${found.templates.length}',
                      style: const TextStyle(color: pine),
                    ),
                ],
              ),
              gap,
              if (found.headers.isNotEmpty && found.count > 0)
                Primary('Сопоставить столбцы', map)
              else
                OutlinedButton(
                  onPressed: inspect,
                  child: const Text('Повторить проверку'),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
