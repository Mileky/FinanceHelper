import 'package:material_ui/material_ui.dart';

import '../../core/network/debt_models.dart';
import '../../core/network/history_filter.dart';
import '../../core/ui/paged_list.dart';
import '../debts/debt_ui.dart' show splitText;
import 'import_ui.dart';

typedef ImportMatch = ({String id, String kind, String label});
String operationSummary(Operation o) => [
  o.merchant,
  o.note,
  ...o.allocations.map((a) => a.category.name),
].where((s) => s.isNotEmpty).toSet().join(' · ');
String paymentSummary(PaymentMatch m) => [
  '${m.name} · ${m.creditor}',
  '${localDay(m.date)} · ${rub(m.amount)}',
  if (m.split case final split?) splitText(split),
  if (m.reversed) 'Платёж отменён',
].join('\n');

class MatchPicker extends StatefulWidget {
  const MatchPicker(this.api, this.row, this.account, this.date, {super.key});
  final FinanceApi api;
  final ImportRow row;
  final Account account;
  final DateTime date;
  @override
  State<MatchPicker> createState() => _MatchPickerState();
}

class _MatchPickerState extends State<MatchPicker> {
  late var data = load();
  Future<List<ImportMatch>> load() async {
    final r = widget.row, a = widget.account, d = widget.date;
    final matches = <ImportMatch>[];
    final candidateIds = r.candidates.map((c) => c['id']).toSet();
    if (r.direction == 'EXPENSE') {
      final payments = await widget.api.matchingPayments(
        accountId: a.id,
        date: isoDay(d),
        amount: r.amount,
      );
      for (final m in payments) {
        if (m.reversed) continue;
        matches.add((id: m.id, kind: 'DEBT_PAYMENT', label: paymentSummary(m)));
      }
    }
    String? cursor;
    do {
      final p = await widget.api.operations(
        filter: HistoryFilter(account: a, from: d, to: d),
        cursor: cursor,
      );
      for (final op in p.items) {
        if ((op.source == 'DEBT' && op.kind != 'REFUND') ||
            op.amount != r.amount ||
            isoDay(op.date) != isoDay(d)) {
          continue;
        }
        final incoming = r.direction == 'INCOME';
        if (op.kind == 'TRANSFER') {
          if ((incoming ? op.targetId : op.accountId) != a.id) continue;
        } else if (op.accountId != a.id ||
            !(incoming ? {'INCOME', 'REFUND'} : {'EXPENSE'}).contains(
              op.kind,
            )) {
          continue;
        }
        matches.add((
          id: op.id,
          kind: op.kind,
          label:
              '${operationSummary(op)}\n${localDay(d)} · ${rub(op.amount)} · ${a.name}',
        ));
      }
      cursor = p.next;
    } while (cursor != null);
    matches.sort(
      (x, y) => (candidateIds.contains(x.id) ? 0 : 1).compareTo(
        candidateIds.contains(y.id) ? 0 : 1,
      ),
    );
    return matches;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Найти в учёте')),
    body: LoadedBody(
      data,
      () => setState(() {
        data = load();
      }),
      (matches) => Body(
        children: [
          Text(
            '${widget.account.name} · ${localDay(widget.date)}',
            style: hint,
          ),
          smallGap,
          Text(rowAmount(widget.row), style: title),
          gap,
          const Text(
            'Выберите только уже учтённое движение. Сумма, счёт, дата и направление должны совпадать.',
            style: hint,
          ),
          gap,
          if (matches.isEmpty)
            const Notice(
              'Подходящих записей нет. Проверьте дату и счёт.',
              error: false,
            ),
          for (final m in matches) ...[
            Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              child: ListTile(
                title: Text(kindLabel(m.kind)),
                subtitle: Text(m.label),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.pop(context, m),
              ),
            ),
            gap,
          ],
        ],
      ),
    ),
  );
}

class PurchasePicker extends StatelessWidget {
  const PurchasePicker(this.api, this.row, this.date, {super.key});
  final FinanceApi api;
  final ImportRow row;
  final DateTime date;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Исходная покупка')),
    body: Body(
      children: [
        const Text(
          'Выберите покупку, по которой получен возврат.',
          style: hint,
        ),
        gap,
        PagedList<Operation>(
          fetch: (cursor) => api.operations(
            cursor: cursor,
            filter: HistoryFilter(kind: 'EXPENSE', to: date),
          ),
          empty: const Text('Нет покупок до выбранной даты.'),
          item: (o) {
            final available = o.allocations.fold(
              BigInt.zero,
              (v, a) => v + kopecks(a.amount) - kopecks(a.refunded ?? '0.00'),
            );
            final suggested = row.candidates.any(
              (c) => c['kind'] == 'PURCHASE' && c['id'] == o.id,
            );
            return ListTile(
              title: Text('${localDay(o.date)} · ${rub(o.amount)}'),
              subtitle: Text(
                '${suggested ? 'Совпадение · ' : ''}${operationSummary(o)}\nМожно вернуть ${rub(fromKopecks(available))}',
              ),
              enabled: o.editable && available >= kopecks(row.amount),
              onTap: () async {
                final purchase = await apiOperation(context, o);
                if (context.mounted && purchase != null) {
                  Navigator.pop(context, purchase);
                }
              },
            );
          },
        ),
      ],
    ),
  );
  Future<Operation?> apiOperation(BuildContext context, Operation o) async {
    try {
      return await api.operation(o.id);
    } on ApiError catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
      return null;
    }
  }
}
