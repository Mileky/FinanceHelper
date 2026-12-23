import 'package:material_ui/material_ui.dart';

import '../../core/network/calendar_models.dart';
import '../../core/ui/style.dart';
import 'calendar_ui.dart';

class MonthGrid extends StatelessWidget {
  const MonthGrid(
    this.month,
    this.today,
    this.items,
    this.selected,
    this.onSelect, {
    super.key,
  });
  final DateTime month, today;
  final List<Occurrence> items;
  final int? selected;
  final ValueChanged<int?> onSelect;

  @override
  Widget build(BuildContext context) {
    final start = month.weekday - 1;
    final days = DateTime(month.year, month.month + 1, 0).day;
    final markers = <int, Set<Color>>{};
    for (final e in items) {
      (markers[e.due.day] ??= <Color>{}).add(eventColor(e));
    }
    Widget cell(int day) {
      final date = DateTime(month.year, month.month, day);
      final active = selected == day;
      final now = DateUtils.isSameDay(date, today);
      return Expanded(
        child: day < 1 || day > days
            ? const SizedBox.shrink()
            : Semantics(
                label: humanDate(date),
                selected: active,
                button: true,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => onSelect(active ? null : day),
                  child: Ink(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      color: active
                          ? pine
                          : now
                          ? mist
                          : null,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Column(
                        children: [
                          Text(
                            '$day',
                            style: TextStyle(
                              fontWeight: now || active
                                  ? FontWeight.w800
                                  : FontWeight.w600,
                              color: active
                                  ? Colors.white
                                  : now
                                  ? pine
                                  : ink,
                            ),
                          ),
                          const SizedBox(height: 3),
                          SizedBox(
                            height: 5,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              spacing: 2,
                              children: [
                                for (final color
                                    in (markers[day] ?? <Color>{}).take(3))
                                  DecoratedBox(
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: active ? Colors.white : color,
                                    ),
                                    child: const SizedBox.square(dimension: 5),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
      );
    }

    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        child: Column(
          children: [
            Row(
              children: [
                for (final name in ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'])
                  Expanded(
                    child: Center(
                      child: Text(
                        name,
                        style: const TextStyle(
                          color: muted,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            for (int i = 1 - start; i <= days; i += 7)
              Row(children: [for (int j = 0; j < 7; j++) cell(i + j)]),
          ],
        ),
      ),
    );
  }
}
