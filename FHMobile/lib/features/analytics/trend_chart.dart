import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'analytics_ui.dart';

enum Trend {
  income(
    'Доходы и расходы',
    'Доходы',
    'Чистые расходы',
    Figure.income,
    Figure.consumption,
  ),
  flow(
    'Денежный поток',
    'Поступления',
    'Выплаты',
    Figure.cashIn,
    Figure.cashOut,
  ),
  split(
    'Состав расходов',
    'Обязательные',
    'Необязательные',
    Figure.necessary,
    Figure.optional,
  );

  const Trend(this.label, this.left, this.right, this.first, this.second);
  final String label, left, right;
  final Figure first, second;
}

class _Scale {
  _Scale(Iterable<BigInt> values) {
    var lo = 0.0, hi = 0.0;
    for (final value in values) {
      final v = value.toDouble() / 100;
      lo = math.min(lo, v);
      hi = math.max(hi, v);
    }
    final raw = (hi - lo) / 3;
    final unit = raw == 0
        ? 1.0
        : math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    step =
        unit *
        [
          1.0,
          1.5,
          2.0,
          2.5,
          3.0,
          4.0,
          5.0,
          6.0,
          8.0,
          10.0,
        ].firstWhere((s) => s * unit >= raw, orElse: () => 10);
    bottom = (lo / step).floor();
    top = raw == 0 ? 3 : (hi / step).ceil();
  }
  late final int bottom, top;
  late final double step;
  double get zero => top / (top - bottom);
  double height(BigInt v) => v.abs().toDouble() / 100 / step / (top - bottom);
  String tick(int index) {
    if (index == 0) return '0';
    final value = index * step;
    final power = (math.log(value.abs()) / math.ln10 / 3).floor().clamp(0, 6);
    final number = value / math.pow(1000, power);
    final text = number
        .toStringAsFixed(power == 0 && step < .01 ? 3 : 2)
        .replaceFirst(RegExp(r'\.?0+$'), '')
        .replaceAll('.', ',')
        .replaceAll('-', '−');
    return '$text${['', ' тыс.', ' млн', ' млрд', ' трлн', ' квадр.', ' квинт.'][power]}';
  }
}

class TrendChart extends StatefulWidget {
  const TrendChart(this.months, this.onReport, {super.key});
  final List<ReportMonth> months;
  final ValueChanged<ReportMonth> onReport;
  @override
  State<TrendChart> createState() => _TrendChartState();
}

class _TrendChartState extends State<TrendChart> {
  Trend trend = Trend.income;
  late int selected = widget.months.length - 1;

  Future<void> mode() async {
    final result = await chooseValue(context, 'Что сравнить', {
      for (final t in Trend.values) t.name: t.label,
    }, selected: trend.name);
    if (mounted && result != null) {
      setState(() => trend = Trend.values.byName(result));
    }
  }

  Widget legend(String name, Color color) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      DecoratedBox(
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(4),
        ),
        child: const SizedBox(width: 11, height: 11),
      ),
      const SizedBox(width: 6),
      Text(name, style: detail),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final focus = widget.months[selected];
    final months = widget.months;
    final end = months.length - ((months.length - 1 - selected) ~/ 6) * 6;
    final first = math.max(0, end - 6);
    final slice = months.sublist(first, end);
    final scale = _Scale([
      for (final m in slice) ...[m.actual[trend.first], m.actual[trend.second]],
    ]);
    return Panel(
      children: [
        Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: mode,
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 4,
                    children: [
                      Text(trend.label, style: section),
                      const Icon(Icons.expand_more_rounded, color: pine),
                    ],
                  ),
                ),
              ),
            ),
            if (months.length > 6) ...[
              IconButton(
                onPressed: first == 0
                    ? null
                    : () => setState(() => selected = first - 1),
                tooltip: 'Раньше',
                icon: const Icon(Icons.chevron_left),
              ),
              IconButton(
                onPressed: end == months.length
                    ? null
                    : () => setState(
                        () => selected = math.min(end + 5, months.length - 1),
                      ),
                tooltip: 'Позже',
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ],
        ),
        if (months.length > 6)
          Text(
            rangeTitle(ReportQuery(slice.first.date, slice.last.date)),
            style: detail,
          ),
        smallGap,
        Wrap(
          spacing: 16,
          runSpacing: 4,
          children: [
            legend(trend.left, greenBar),
            legend(trend.right, apricot),
          ],
        ),
        gap,
        if (slice.every(
          (m) =>
              m.actual[trend.first] == BigInt.zero &&
              m.actual[trend.second] == BigInt.zero,
        ))
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text(
              'За эти месяцы нет движений по выбранным показателям.',
              style: hint,
            ),
          )
        else
          _Bars(
            slice,
            trend,
            scale,
            selected - first,
            (i) => setState(() => selected = i + first),
          ),
        gap,
        Material(
          color: const Color(0xfff3f8f6),
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => widget.onReport(focus),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          monthTitle(focus.date),
                          style: bold.copyWith(fontSize: 16),
                        ),
                      ),
                      const Icon(Icons.chevron_right_rounded, color: pine),
                    ],
                  ),
                  smallGap,
                  Metric(
                    trend.left,
                    rubFromKopecks(focus.actual[trend.first]),
                    color: pine,
                  ),
                  Metric(
                    trend.right,
                    rubFromKopecks(focus.actual[trend.second]),
                    color: orangeInk,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _Bars extends StatelessWidget {
  const _Bars(this.months, this.trend, this.scale, this.selected, this.change);
  final List<ReportMonth> months;
  final Trend trend;
  final _Scale scale;
  final int selected;
  final ValueChanged<int> change;

  @override
  Widget build(BuildContext context) {
    const height = 150.0;
    final textScale = MediaQuery.textScalerOf(context).scale(12) / 12;
    return SizedBox(
      height: height + 12 + 32 * textScale,
      child: Row(
        children: [
          SizedBox(
            width: 44 * textScale.clamp(1, 1.45),
            child: Stack(
              children: [
                for (int i = scale.bottom; i <= scale.top; i++)
                  Positioned(
                    top: (scale.top - i) * height / (scale.top - scale.bottom),
                    left: 0,
                    right: 5,
                    height: 14,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        scale.tick(i),
                        style: const TextStyle(color: muted, fontSize: 11),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: Stack(
              children: [
                for (int i = scale.bottom; i <= scale.top; i++)
                  Positioned(
                    top:
                        7 +
                        (scale.top - i) * height / (scale.top - scale.bottom),
                    left: 0,
                    right: 0,
                    child: ColoredBox(
                      color: i == 0
                          ? const Color(0xffc7dad4)
                          : const Color(0xffe6efeb),
                      child: const SizedBox(height: 1),
                    ),
                  ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (i, m) in months.indexed)
                      Expanded(
                        child: Semantics(
                          button: true,
                          selected: selected == i,
                          excludeSemantics: true,
                          label:
                              '${monthTitle(m.date)}. ${trend.left} ${rubFromKopecks(m.actual[trend.first])}. ${trend.right} ${rubFromKopecks(m.actual[trend.second])}',
                          onTap: () => change(i),
                          child: InkWell(
                            key: ValueKey('bars-${m.period}'),
                            onTap: () => change(i),
                            borderRadius: BorderRadius.circular(10),
                            child: ColoredBox(
                              color: selected == i
                                  ? const Color(0x1214816c)
                                  : Colors.transparent,
                              child: LayoutBuilder(
                                builder: (_, box) {
                                  final barWidth = math.min(
                                    19.0,
                                    box.maxWidth * .31,
                                  );
                                  final mid = box.maxWidth / 2;
                                  Widget bar(
                                    BigInt amount,
                                    Color color,
                                    double left,
                                  ) {
                                    final size = scale.height(amount) * height;
                                    const curve = Radius.circular(5);
                                    return Positioned(
                                      left: left,
                                      width: barWidth,
                                      height: size,
                                      top:
                                          7 +
                                          scale.zero * height -
                                          (amount.isNegative ? 0 : size),
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: color,
                                          borderRadius: amount.isNegative
                                              ? const BorderRadius.vertical(
                                                  bottom: curve,
                                                )
                                              : const BorderRadius.vertical(
                                                  top: curve,
                                                ),
                                        ),
                                      ),
                                    );
                                  }

                                  return Stack(
                                    children: [
                                      bar(
                                        m.actual[trend.first],
                                        greenBar,
                                        mid - barWidth - 1.5,
                                      ),
                                      bar(
                                        m.actual[trend.second],
                                        apricot,
                                        mid + 1.5,
                                      ),
                                      Positioned(
                                        top: height + 14,
                                        left: 1,
                                        right: 1,
                                        bottom: 3,
                                        child: FittedBox(
                                          fit: BoxFit.scaleDown,
                                          child: Text(
                                            shortMonth(m.date),
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: selected == i
                                                  ? pine
                                                  : muted,
                                              fontWeight: selected == i
                                                  ? FontWeight.w800
                                                  : FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
