import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'analytics_ui.dart';

const _palette = [
  Color(0xff147963),
  Color(0xffeba060),
  Color(0xff658cce),
  Color(0xffb387ba),
  Color(0xff5eb9ab),
  Color(0xffd97763),
  Color(0xff899d90),
];

class SpendingChart extends StatelessWidget {
  const SpendingChart(this.amounts, {super.key});
  final Actuals amounts;
  @override
  Widget build(BuildContext context) {
    final total = amounts[Figure.consumption];
    final list = amounts.categories;
    final positive =
        total > BigInt.zero && !list.any((e) => e.amount.isNegative);
    final max = list.fold(
      BigInt.zero,
      (v, e) => v > e.amount.abs() ? v : e.amount.abs(),
    );
    final grouped = list.length > _palette.length;
    final count = grouped ? _palette.length - 1 : list.length;
    final slices = [
      for (final entry in list.take(count)) entry.amount,
      if (grouped) list.skip(count).fold(BigInt.zero, (a, b) => a + b.amount),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Panel(
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text('Структура расходов', style: section),
                ),
                if (list.isNotEmpty)
                  IconButton(
                    tooltip: 'Таблица по категориям',
                    icon: const Icon(Icons.table_chart_outlined, color: pine),
                    onPressed: () =>
                        openPage<void>(context, _SpendingTable(amounts)),
                  ),
              ],
            ),
            smallGap,
            const Text('После возвратов за выбранный период', style: detail),
            gap,
            if (positive) ...[
              Center(
                child: Semantics(
                  label: 'Чистые расходы ${rubFromKopecks(total)}',
                  excludeSemantics: true,
                  child: SizedBox.square(
                    dimension: 202,
                    child: CustomPaint(
                      painter: _Ring(slices, total),
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(29),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Text('Всего', style: detail),
                              smallGap,
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  rubFromKopecks(total),
                                  style: section.copyWith(fontSize: 21),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              gap,
              if (grouped)
                const Text(
                  'Серо-зелёный сектор объединяет категории после первых шести.',
                  style: detail,
                ),
            ] else ...[
              Metric('Чистые расходы', rubFromKopecks(total)),
              if (list.isNotEmpty)
                Text(
                  total <= BigInt.zero
                      ? 'При нулевом или отрицательном итоге доли не определены.'
                      : 'Возвраты могут дать отрицательную долю. Слева от центра показаны суммы ниже нуля.',
                  style: detail,
                )
              else
                const Text(
                  'Нет расходов или возвратов по выбранным условиям.',
                  style: hint,
                ),
              gap,
            ],
            for (final (i, row) in list.indexed)
              _SpendingRow(
                row,
                row.share(total),
                positive ? _palette[math.min(i, count)] : null,
                max,
              ),
            if (list.any((c) => c.id != null))
              const Text(
                'Личные подкатегории указаны отдельно. В строке основной категории учтены только прямые расходы.',
                style: detail,
              ),
          ],
        ),
        gap,
        Panel(
          children: [
            const Text('Обязательность', style: section),
            smallGap,
            const Text(
              'По признаку, указанному при записи каждой части покупки.',
              style: detail,
            ),
            gap,
            if (amounts[Figure.necessary] >= BigInt.zero &&
                amounts[Figure.optional] >= BigInt.zero &&
                total > BigInt.zero) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(9),
                child: LinearProgressIndicator(
                  minHeight: 12,
                  value: amounts[Figure.necessary] / total,
                  color: greenBar,
                  backgroundColor: apricot,
                  semanticsLabel: 'Обязательные расходы',
                ),
              ),
              gap,
            ],
            Metric(
              'Обязательные',
              rubFromKopecks(amounts[Figure.necessary]),
              color: pine,
            ),
            Metric(
              'Необязательные',
              rubFromKopecks(amounts[Figure.optional]),
              color: orangeInk,
            ),
          ],
        ),
      ],
    );
  }
}

class _SpendingRow extends StatelessWidget {
  const _SpendingRow(this.item, this.share, this.color, this.max);
  final Spending item;
  final String? share;
  final Color? color;
  final BigInt max;
  @override
  Widget build(BuildContext context) {
    final negative = item.amount.isNegative;
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 10),
      shape: const Border(bottom: BorderSide(color: mist)),
      collapsedShape: const Border(bottom: BorderSide(color: mist)),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (color != null) ...[
                    CircleAvatar(radius: 6, backgroundColor: color),
                    const SizedBox(width: 8),
                  ],
                  Flexible(
                    child: Text(item.label, style: bold.copyWith(fontSize: 14)),
                  ),
                ],
              ),
              Text(
                rubFromKopecks(item.amount),
                style: bold.copyWith(
                  fontSize: 14,
                  color: negative ? orangeInk : ink,
                ),
              ),
            ],
          ),
          if (share != null || item.id != null)
            Text(
              [
                if (share != null) percent(share!),
                if (item.id != null) 'Подкатегория',
              ].join(' · '),
              style: detail,
            ),
          if (color == null && max > BigInt.zero) ...[
            smallGap,
            SizedBox(
              height: 10,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  const ColoredBox(
                    color: mist,
                    child: SizedBox(height: 6, width: double.infinity),
                  ),
                  Align(
                    alignment: negative
                        ? Alignment.centerLeft
                        : Alignment.centerRight,
                    child: FractionallySizedBox(
                      widthFactor: .5,
                      child: Align(
                        alignment: negative
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: FractionallySizedBox(
                          widthFactor: item.amount.abs() / max,
                          child: ColoredBox(
                            color: negative ? apricot : greenBar,
                            child: const SizedBox(height: 6),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const ColoredBox(
                    color: muted,
                    child: SizedBox(height: 10, width: 1),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
      children: [
        Metric('Обязательные', rubFromKopecks(item.necessary)),
        Metric('Необязательные', rubFromKopecks(item.optional)),
      ],
    );
  }
}

class _Ring extends CustomPainter {
  const _Ring(this.slices, this.total);
  final List<BigInt> slices;
  final BigInt total;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 21;
    final bounds = (Offset.zero & size).deflate(12);
    double start = -math.pi / 2;
    for (final (i, slice) in slices.indexed) {
      final angle = 2 * math.pi * (slice / total);
      canvas.drawArc(bounds, start, angle, false, paint..color = _palette[i]);
      start += angle;
    }
  }

  @override
  bool shouldRepaint(_Ring old) => old.total != total || old.slices != slices;
}

class _SpendingTable extends StatelessWidget {
  const _SpendingTable(this.amounts);
  final Actuals amounts;
  @override
  Widget build(BuildContext context) {
    final total = amounts[Figure.consumption];
    final list = amounts.categories;
    return Scaffold(
      appBar: AppBar(title: const Text('По категориям')),
      body: SafeArea(
        child: SingleChildScrollView(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              horizontalMargin: 16,
              columnSpacing: 20,
              headingRowColor: const WidgetStatePropertyAll(mist),
              columns: [
                for (final name in [
                  'Категория',
                  'Сумма',
                  'Доля',
                  'Обязательные',
                  'Необязательные',
                ])
                  DataColumn(
                    label: Text(name, style: bold),
                    numeric: name != 'Категория',
                  ),
              ],
              rows: [
                for (final item in list)
                  DataRow(
                    cells: [
                      DataCell(Text(item.label)),
                      DataCell(Text(rubFromKopecks(item.amount))),
                      DataCell(
                        Text(switch (item.share(total)) {
                          final value? => percent(value),
                          _ => '—',
                        }),
                      ),
                      DataCell(Text(rubFromKopecks(item.necessary))),
                      DataCell(Text(rubFromKopecks(item.optional))),
                    ],
                  ),
                DataRow(
                  color: const WidgetStatePropertyAll(mist),
                  cells: [
                    const DataCell(Text('Итого', style: bold)),
                    DataCell(Text(rubFromKopecks(total), style: bold)),
                    const DataCell(Text('—')),
                    DataCell(
                      Text(
                        rubFromKopecks(amounts[Figure.necessary]),
                        style: bold,
                      ),
                    ),
                    DataCell(
                      Text(
                        rubFromKopecks(amounts[Figure.optional]),
                        style: bold,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
