import 'package:material_ui/material_ui.dart';

import 'import_balances.dart' show balanceNote;
import 'import_ui.dart';

class TransferPanel extends StatefulWidget {
  const TransferPanel(
    this.api,
    this.batchId,
    this.number,
    this.review,
    this.catalog, {
    this.onSelect,
    super.key,
  });

  final FinanceApi api;
  final String batchId;
  final int number;
  final TransferReview review;
  final CalendarCatalog catalog;
  final ValueChanged<TransferOption>? onSelect;

  @override
  State<TransferPanel> createState() => _TransferPanelState();
}

class _TransferPanelState extends State<TransferPanel> {
  late final options = [...widget.review.options];
  late String? cursor = options.length < widget.review.count
      ? options.lastOrNull?.counterpart(widget.number)?.toString()
      : null;
  bool loading = false;
  String? error;

  Future<void> more() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final page = await widget.api.importRows(
        widget.batchId,
        transferFor: widget.number,
        cursor: cursor,
        limit: 10,
      );
      if (!mounted) return;
      for (final row in page.items) {
        final pair = row.transfer?.options
            .where((o) => o.counterpart(widget.number) == row.number)
            .firstOrNull;
        if (pair != null) options.add(pair);
      }
      cursor = page.next;
    } on ApiError catch (e) {
      error = e.message;
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final review = widget.review;
    final heading = switch (review.action) {
      'CONFIRM_PAIR' => 'Проверьте пару строк перевода',
      'CHOOSE_PAIR' => 'Выберите пару для перевода · ${review.count}',
      'SELECT_RECIPIENT' => 'Для перевода выберите счёт зачисления',
      'CHECK_SOURCE' => 'Проверьте, с какого счёта списаны деньги',
      'LINK_EXISTING' => 'Проверьте связь с учтённым переводом',
      'LINKED' => 'Связано с учтённым переводом',
      'DUPLICATE' => 'Перевод уже учтён',
      'SELECTED' => 'Выбранный перевод',
      _ => 'Перевод между счетами',
    };
    return Panel(
      children: [
        Text(heading, style: section),
        for (final option in options) ...[
          const Divider(height: 22),
          Text('Перевод ${rub(option.amount)} · комиссия ${rub(option.fee)}'),
          for (final balance in [option.from, option.to]) ...[
            smallGap,
            Text(accountName(widget.catalog, balance.id), style: hint),
            Text('${rub(balance.before)} → ${rub(balance.after)}'),
            if (balanceNote(balance, false) case final note?)
              Text(note, style: const TextStyle(color: danger)),
          ],
          smallGap,
          Text(
            'Всего ${rub(option.before)} → ${rub(option.after)} (${signedAmount(option.change)})',
            style: hint,
          ),
          if (review.canPair &&
              widget.onSelect != null &&
              option.counterpart(widget.number) != null)
            TextButton(
              onPressed: () => widget.onSelect!(option),
              child: Text(
                'Выбрать строку №${option.counterpart(widget.number)}',
              ),
            ),
        ],
        if (error != null) Notice(error!),
        if (cursor != null)
          TextButton(
            onPressed: loading ? null : more,
            child: Text(loading ? 'Загрузка…' : 'Показать ещё варианты'),
          ),
      ],
    );
  }
}
