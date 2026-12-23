import 'package:material_ui/material_ui.dart';

import '../network/balance_review.dart';
import 'money.dart';
import 'style.dart';

class BalancePanel extends StatelessWidget {
  const BalancePanel(
    this.name,
    this.effect, {
    this.warning = false,
    this.note,
    super.key,
  });
  final String name;
  final BalanceChange effect;
  final bool warning;
  final String? note;

  Widget line(String label, String value, {bool total = false}) => Wrap(
    alignment: WrapAlignment.spaceBetween,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 8,
    children: [
      Text(label, style: const TextStyle(color: muted)),
      Text(
        value,
        style: TextStyle(
          color: total && effect.after.startsWith('-') ? danger : ink,
          fontWeight: total ? FontWeight.w800 : FontWeight.w600,
          fontSize: total ? 18 : 14,
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(top: 10),
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    decoration: BoxDecoration(
      color: warning ? const Color(0xffffefeb) : mist,
      borderRadius: BorderRadius.circular(16),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(name, style: section.copyWith(fontSize: 16)),
        const SizedBox(height: 8),
        line('До', rub(effect.before)),
        line('Изменение', signedAmount(effect.change)),
        const Divider(height: 16, color: Color(0x26102f2d)),
        line('После', rub(effect.after), total: true),
        if (note != null) ...[
          const SizedBox(height: 6),
          Text(
            note!,
            style: const TextStyle(color: danger, fontWeight: FontWeight.w600),
          ),
        ],
      ],
    ),
  );
}

class BalanceWarning extends StatelessWidget {
  const BalanceWarning(
    this.review,
    this.accounts,
    this.goals, {
    this.choose,
    super.key,
  });
  final BalanceReview review;
  final Map<String, String> accounts, goals;
  final ValueChanged<AlternativeAccount>? choose;

  @override
  Widget build(BuildContext context) {
    final names = {...accounts, for (final b in review.balances) b.id: b.name};
    return Semantics(
      liveRegion: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (review.balances.isNotEmpty) ...[
            const Text(
              'Отрицательный остаток',
              style: TextStyle(
                color: danger,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
            for (final b in review.balances)
              BalancePanel(b.name, b, warning: true),
          ],
          if (review.reductions.isNotEmpty) ...[
            if (review.balances.isNotEmpty) const SizedBox(height: 16),
            const Text(
              'Накопления уменьшатся',
              style: TextStyle(
                color: danger,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
            for (final r in review.reductions) ...[
              const SizedBox(height: 8),
              Text(
                '${names[r.account] ?? 'Счёт'} · ${r.goal == null ? 'Подушка' : goals[r.goal] ?? 'Цель ${r.goal}'}',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              Text('${rub(r.before)} → ${rub(r.after)}'),
              if (!review.balances.any((b) => b.id == r.account))
                Text(
                  'Остаток счёта  ${rub(r.balance)}',
                  style: const TextStyle(color: muted),
                ),
            ],
          ],
          if (review.alternatives.isNotEmpty && choose != null) ...[
            const SizedBox(height: 18),
            const Text(
              'Списать с другого счёта',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
            const Text(
              'Выбор вернёт вас к проверке без списания.',
              style: TextStyle(color: muted, fontSize: 13),
            ),
            for (final a in review.alternatives) ...[
              const SizedBox(height: 8),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  alignment: Alignment.centerLeft,
                ),
                onPressed: () => choose!(a),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            a.name,
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                          Text(rub(a.balance)),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right_rounded),
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}
