import 'package:material_ui/material_ui.dart';

import '../network/api.dart';
import '../network/balance_review.dart';
import '../network/errors.dart';
import '../network/models.dart';
import '../network/validation.dart';
import 'balance_panel.dart';
import 'money.dart';
import 'style.dart';

enum ReviewResult { saved, cancelled, checkHistory, conflict }

typedef SubmitCommand = Future<void> Function(String key, String? confirmation);

class CashContext {
  const CashContext(this.api, this.describe, {this.onAlternative});

  final FinanceApi api;
  final String Function(Map<String, Account>) describe;
  final ValueChanged<Account>? onAlternative;
}

Future<ReviewResult> review(
  BuildContext context,
  String title,
  String detail,
  String action,
  SubmitCommand submit, {
  Map<String, String> accounts = const {},
  CashContext? cash,
  bool destructive = false,
  String cancelLabel = 'Отмена',
  bool Function(ApiError)? handleConflict,
  ValueChanged<List<FieldIssue>>? onInvalid,
}) async =>
    await showDialog<ReviewResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _Review(
        title,
        detail,
        action,
        submit,
        accounts,
        cash,
        destructive,
        cancelLabel,
        handleConflict,
        onInvalid,
      ),
    ) ??
    ReviewResult.cancelled;

class _Review extends StatefulWidget {
  const _Review(
    this.title,
    this.detail,
    this.action,
    this.submit,
    this.accounts,
    this.cash,
    this.destructive,
    this.cancelLabel,
    this.handleConflict,
    this.onInvalid,
  );
  final ValueChanged<List<FieldIssue>>? onInvalid;
  final CashContext? cash;
  final bool destructive;
  final bool Function(ApiError)? handleConflict;
  final Map<String, String> accounts;
  final String title, detail, action, cancelLabel;
  final SubmitCommand submit;

  @override
  State<_Review> createState() => _ReviewState();
}

class _ReviewState extends State<_Review> {
  final key = commandKey();
  bool busy = false, uncertain = false, rejected = false;
  String? error, refreshed;
  BalanceReview? warning;
  Map<String, String> goalNames = const {};
  bool updated = false;
  List<FieldIssue> issues = const [];

  Future<void> save() async {
    if (busy) return;
    setState(() {
      error = null;
      busy = true;
    });
    try {
      await widget.submit(key, warning?.token);
      if (mounted) Navigator.pop(context, ReviewResult.saved);
    } on ApiError catch (e) {
      if (!mounted) return;
      if (widget.handleConflict?.call(e) == true ||
          e.code == 'FINANCE_CONFLICT') {
        Navigator.pop(context, ReviewResult.conflict);
        return;
      }
      if (e.status == 409 && e.code == 'BALANCE_REVIEW_CHANGED') {
        await refreshBalances();
        return;
      }
      final next = BalanceReview.parse(e);
      if (next != null) {
        final api = widget.cash?.api;
        if (api != null && next.reductions.any((r) => r.goal != null)) {
          try {
            goalNames = {for (final g in await api.goals()) g.id: g.name};
          } on ApiError {
            goalNames = const {};
          }
        }
        if (!mounted) return;
        setState(() {
          busy = uncertain = false;
          updated = warning != null || refreshed != null;
          warning = next;
        });
        return;
      }
      setState(() {
        busy = false;
        uncertain = e.uncertain;
        rejected = !uncertain;
        issues = e.fields;
        if (rejected) warning = null;
        error = uncertain
            ? 'Нет подтверждения от сервера. Статус неизвестен. Повторить запрос можно без дублирования.'
            : e.message;
      });
    }
  }

  Future<void> refreshBalances() async {
    final cash = widget.cash;
    setState(() {
      warning = null;
      uncertain = false;
    });
    if (cash == null) {
      Navigator.pop(context, ReviewResult.conflict);
      return;
    }
    try {
      final current = {
        for (final a in await cash.api.accountChoices()) a.id: a,
      };
      if (!mounted) return;
      if (!current.keys.toSet().containsAll(widget.accounts.keys)) {
        Navigator.pop(context, ReviewResult.conflict);
        return;
      }
      setState(() {
        busy = false;
        refreshed = cash.describe(current);
      });
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() {
        busy = false;
        rejected = true;
        error =
            'Операция не проведена. Не удалось обновить остатки. ${e.message}';
      });
    }
  }

  Future<void> selectAccount(AlternativeAccount option) async {
    if (busy || uncertain) return;
    final cash = widget.cash!;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final choices = await cash.api.accountChoices();
      if (!mounted) return;
      final selected = choices
          .where((a) => a.id == option.id && !a.archived)
          .firstOrNull;
      if (selected == null) {
        setState(() {
          busy = false;
          error = 'Этот счёт больше недоступен. Выберите другой.';
        });
        return;
      }
      Navigator.pop(context, ReviewResult.cancelled);
      cash.onAlternative!(selected);
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() {
        busy = false;
        error = 'Не удалось проверить счёт. ${e.message}';
      });
    }
  }

  String get action {
    if (busy) return widget.cash == null ? 'Сохранение…' : 'Проверяем…';
    if (uncertain) return 'Повторить запрос';
    if (warning == null) return widget.action;
    if (warning!.balances.isEmpty) return 'Уменьшить накопления';
    if (warning!.reductions.isEmpty) return 'Подтвердить минус';
    return 'Подтвердить оба изменения';
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy && !uncertain,
    child: AlertDialog(
      key: ObjectKey(warning ?? refreshed),
      scrollable: true,
      insetPadding: warning == null
          ? null
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      constraints: warning == null ? null : const BoxConstraints(maxWidth: 480),
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (error != null) ...[Notice(error!), const SizedBox(height: 12)],
          if (warning case final w?) ...[
            if (updated) ...[
              const Text(
                'Расчёт изменился. Проверьте новые суммы.',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
            ],
            BalanceWarning(
              w,
              widget.accounts,
              goalNames,
              choose: busy || uncertain || widget.cash?.onAlternative == null
                  ? null
                  : selectAccount,
            ),
          ] else ...[
            if (refreshed != null) ...[
              const Text(
                'Остатки изменились. Операция не проведена. Проверьте суммы ещё раз.',
                style: TextStyle(color: danger, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
            ],
            Text(refreshed ?? widget.detail),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: busy
              ? null
              : () {
                  Navigator.pop(
                    context,
                    uncertain
                        ? ReviewResult.checkHistory
                        : ReviewResult.cancelled,
                  );
                  if (issues.isNotEmpty) widget.onInvalid?.call(issues);
                },
          child: Text(
            uncertain
                ? 'Вернуться и проверить'
                : issues.isNotEmpty
                ? 'Исправить'
                : widget.cancelLabel,
          ),
        ),
        if (!rejected)
          FilledButton(
            style: widget.destructive || warning != null
                ? FilledButton.styleFrom(backgroundColor: danger)
                : null,
            onPressed: busy ? null : save,
            child: Text(action, textAlign: TextAlign.center),
          ),
      ],
    ),
  );
}
