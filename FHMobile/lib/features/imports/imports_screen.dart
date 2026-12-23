import 'package:material_ui/material_ui.dart';

import '../../core/ui/paged_list.dart';
import 'batch_screen.dart';
import 'file_setup.dart';
import '../../core/network/debt_models.dart';
import 'import_ui.dart';

class ImportsScreen extends StatefulWidget {
  const ImportsScreen(
    this.api,
    this.calendar, {
    this.account,
    this.card,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final Account? account;
  final Debt? card;
  @override
  State<ImportsScreen> createState() => _ImportsScreenState();
}

class _ImportsScreenState extends State<ImportsScreen> {
  late var templates = widget.api.importTemplates();
  int version = 0;
  void refresh() {
    if (mounted) {
      setState(() {
        templates = widget.api.importTemplates();
        version++;
      });
    }
  }

  Future<void> open(String id) async {
    await pushImport<void>(
      context,
      BatchScreen(widget.api, widget.calendar, id),
    );
    refresh();
  }

  Future<void> start([ImportTemplate? template]) async {
    final id = await pushImport<String>(
      context,
      FileSetup(
        widget.api,
        widget.calendar,
        account: widget.account,
        card: widget.card,
        template: template,
      ),
    );
    if (!mounted) return;
    if (id != null) {
      await open(id);
    } else {
      refresh();
    }
  }

  Future<void> remove(ImportTemplate t) async {
    final result = await review(
      context,
      'Удалить шаблон?',
      '«${t.name}» исчезнет из списка. Прошлые импорты сохранятся.',
      'Удалить',
      (key, _) => widget.api.deleteImportTemplate(t, key),
      destructive: true,
    );
    if (!mounted || result == ReviewResult.cancelled) return;
    if (reviewNotice(result) != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(reviewNotice(result)!)));
    }
    refresh();
  }

  Widget history(ImportBatch b, List<ImportTemplate> list) {
    final t = list.where((t) => t.id == b.templateId).firstOrNull;
    final when = widget.calendar.dayAt(b.created);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        borderRadius: BorderRadius.circular(18),
        color: Colors.white,
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 6,
          ),
          onTap: () => open(b.id),
          title: Text(
            b.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              smallGap,
              Text(
                '${localDay(when)} · ${b.format} · Строк ${b.count('total')}',
              ),
              if (b.templateId != null)
                Text(
                  '${t?.name ?? 'Шаблон'} · v${b.parameters['template_revision']}',
                ),
              smallGap,
              BatchLabel(b),
              if (b.stalled) ...[
                smallGap,
                Text(deliveryMessage(b), style: hint),
              ],
              if (b.count('needs_review') > 0 || b.count('failed') > 0)
                Text(
                  'Требуют внимания · ${b.count('needs_review') + b.count('failed')}',
                ),
            ],
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Импорт операций'),
      actions: [
        IconButton(
          onPressed: refresh,
          tooltip: 'Обновить',
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: LoadedBody(
      templates,
      refresh,
      (list) => Body(
        children: [
          Panel(
            children: [
              const Row(
                children: [
                  Icon(Icons.upload_file_rounded, color: pine),
                  SizedBox(width: 8),
                  Expanded(child: Text('Банковская выписка', style: section)),
                ],
              ),
              smallGap,
              const Text(
                'CSV или XLSX до 20 МиБ. Сначала проверьте столбцы и совпадения. Операции появятся только после подтверждения.',
                style: hint,
              ),
              gap,
              Primary('Новый импорт', start, icon: Icons.add),
            ],
          ),
          gap,
          if (list.isNotEmpty) ...[
            ExpansionTile(
              title: Text('Мои шаблоны · ${list.length}'),
              children: [
                for (final t in list)
                  ListTile(
                    title: Text(t.name),
                    subtitle: Text('${t.format} · ${optionsLabel(t.options)}'),
                    onTap: () => start(t),
                    trailing: IconButton(
                      tooltip: 'Удалить шаблон',
                      onPressed: () => remove(t),
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ),
              ],
            ),
            gap,
          ],
          const Text('История импорта', style: section),
          gap,
          PagedList<ImportBatch>(
            key: ValueKey(version),
            fetch: widget.api.imports,
            item: (b) => history(b, list),
            empty: const Panel(
              children: [
                Text(
                  'Здесь появятся сохранённые предпросмотры и результаты импорта.',
                  style: hint,
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
