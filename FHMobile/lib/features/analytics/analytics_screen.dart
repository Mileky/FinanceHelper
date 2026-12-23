import 'package:material_ui/material_ui.dart';

import 'analytics_ui.dart';
import 'indicators.dart';
import 'report_filters.dart';
import 'reports.dart';
import 'spending_chart.dart';
import 'trend_chart.dart';
import 'upcoming.dart';

enum _Section {
  summary('Обзор'),
  categories('Расходы'),
  kpis('Показатели');

  const _Section(this.label);
  final String label;
}

class AnalyticsScreen extends StatefulWidget {
  const AnalyticsScreen(this.api, this.calendar, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  @override
  State<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends State<AnalyticsScreen> {
  late final today = addMonths(widget.calendar.today, 0);
  late ReportQuery query = ReportQuery(addMonths(today, -5), today);
  late DateTime focus = query.to;
  _Section tab = _Section.summary;
  bool get indicators => tab == _Section.kpis;
  Future<List<ReportMonth>>? months;
  Future<MonthlyOverview>? overview;
  final scroll = ScrollController();
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  void top() {
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  void apply(ReportQuery next) {
    if (!next.valid) return;
    top();
    setState(() {
      query = next;
      focus = query.to;
      months = null;
    });
  }

  void showIndicators(DateTime month) {
    if (month.year < 1 || month.year > 9999) return;
    top();
    setState(() {
      focus = month;
      tab = _Section.kpis;
      overview = null;
    });
  }

  void refresh() {
    if (indicators) {
      showIndicators(focus);
    } else {
      apply(query);
    }
  }

  void switchTab(_Section next) {
    if (tab == next) return;
    if (next == _Section.kpis) {
      showIndicators(focus);
      return;
    }
    top();
    setState(() {
      tab = next;
    });
  }

  Future<void> filters() async {
    if (indicators) {
      final month = await selectMonth(context, focus);
      if (mounted && month != null) showIndicators(month);
      return;
    }
    final result = await openPage<ReportQuery>(
      context,
      ReportFilters(widget.api, query, today),
    );
    if (mounted && result != null) apply(result);
  }

  Future<void> upcoming() async {
    await openPage<void>(context, UpcomingReport(widget.api, widget.calendar));
    if (!mounted) return;
    months = null;
    refresh();
  }

  void report(ReportMonth m) {
    openPage<void>(
      context,
      Scaffold(
        appBar: AppBar(title: const Text('Отчёт за месяц')),
        body: Body(
          children: [
            Text(monthTitle(m.date), style: section),
            if (query.filtered) Text(filtersLabel(query), style: hint),
            gap,
            BalanceSummary(m.actual),
            gap,
            ReportDetails(m.actual),
            gap,
            SpendingChart(Actuals.sum([m.actual])),
            SourceInfo([m]),
          ],
        ),
      ),
    );
  }

  void move(int direction) {
    if (indicators) {
      showIndicators(addMonths(focus, direction));
      return;
    }
    final offset = direction * query.length;
    apply(
      query.range(addMonths(query.from, offset), addMonths(query.to, offset)),
    );
  }

  Widget tabs() => DecoratedBox(
    decoration: BoxDecoration(
      color: const Color(0xffe6efeb),
      borderRadius: BorderRadius.circular(15),
    ),
    child: Padding(
      padding: const EdgeInsets.all(4),
      child: Row(
        children: [
          for (final item in _Section.values)
            Expanded(
              child: Semantics(
                selected: tab == item,
                button: true,
                child: Material(
                  color: tab == item ? Colors.white : Colors.transparent,
                  elevation: tab == item ? 1 : 0,
                  shadowColor: const Color(0x33153632),
                  borderRadius: BorderRadius.circular(12),
                  child: InkWell(
                    onTap: () => switchTab(item),
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(
                        vertical: 11,
                        horizontal: 2,
                      ),
                      child: Text(
                        item.label,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: tab == item ? pine : muted,
                          fontWeight: FontWeight.w800,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );

  Widget load<T>(Future<T> future, Widget Function(T) result) =>
      FutureBuilder<T>(
        future: future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Padding(
              padding: EdgeInsets.only(top: 32),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          if (snapshot.hasError) {
            final error = snapshot.error;
            return Notice(
              (error is ApiError ? error : const ApiError('INVALID_RESPONSE'))
                  .message,
              retry: refresh,
            );
          }
          return result(snapshot.requireData);
        },
      );

  Widget facts(List<ReportMonth> items) {
    final sum = Actuals.sum(items.map((m) => m.actual));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (tab == _Section.summary) ...[
          BalanceSummary(sum),
          gap,
          if (sum.empty) ...[
            const Panel(
              children: [
                Text('За выбранный период операций нет.', style: hint),
              ],
            ),
            gap,
          ],
          if (items.length > 1 && !sum.empty) ...[
            TrendChart(items, report, key: ObjectKey(items)),
            gap,
          ],
          ReportDetails(sum),
          if (items.length > 1) ...[gap, MonthlyTable(items, report)],
        ] else
          SpendingChart(sum),
        SourceInfo(items),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final first = indicators ? focus : query.from,
        last = indicators ? focus : query.to;
    final step = indicators ? 1 : query.length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Аналитика'),
        actions: [
          IconButton(
            onPressed: upcoming,
            tooltip: 'Предстоящие события',
            icon: const Icon(Icons.event_outlined),
          ),
          if (!indicators)
            IconButton(
              onPressed: filters,
              tooltip: 'Период и фильтры',
              icon: const Icon(Icons.tune_rounded),
            ),
          IconButton(
            onPressed: refresh,
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              controller: scroll,
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 36),
              children: [
                tabs(),
                smallGap,
                PeriodBar(
                  indicators ? monthTitle(focus) : rangeTitle(query),
                  filters,
                  back: addMonths(first, -step).year < 1
                      ? null
                      : () => move(-1),
                  forward: addMonths(last, step).year > 9999
                      ? null
                      : () => move(1),
                ),
                if (query.filtered && !indicators)
                  Row(
                    children: [
                      Expanded(
                        child: TextButton(
                          onPressed: filters,
                          child: Text(filtersLabel(query)),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Убрать фильтры',
                        icon: const Icon(Icons.close),
                        onPressed: () =>
                            apply(ReportQuery(query.from, query.to)),
                      ),
                    ],
                  ),
                if (query.filtered && indicators)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 10),
                    child: Text(
                      'Фильтры отчёта не применяются к показателям.',
                      style: detail,
                    ),
                  ),
                smallGap,
                if (indicators)
                  load(
                    overview ??= widget.api.analyticsOverview(monthKey(focus)),
                    (k) => Indicators(widget.api, k),
                  )
                else
                  load(months ??= widget.api.monthlyReports(query), facts),
                TextButton.icon(
                  onPressed: upcoming,
                  icon: const Icon(Icons.event_outlined),
                  label: const Text('Предстоящие события'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
