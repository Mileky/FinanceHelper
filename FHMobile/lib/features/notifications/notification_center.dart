import 'dart:async';

import '../../core/ui/paged_list.dart';
import '../settings/notification_settings_screen.dart';
import '../settings/settings_ui.dart';
import 'notice_details.dart';
import 'notice_widgets.dart';

class NotificationBell extends StatefulWidget {
  const NotificationBell(this.api, {required this.open, super.key});
  final FinanceApi api;
  final VoidCallback open;
  @override
  State<NotificationBell> createState() => _NotificationBellState();
}

class _NotificationBellState extends State<NotificationBell>
    with WidgetsBindingObserver {
  int count = 0;
  bool loading = false;
  late final Timer timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    refresh();
    timer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
          ModalRoute.isCurrentOf(context) == true) {
        refresh();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        ModalRoute.isCurrentOf(context) == true) {
      refresh();
    }
  }

  Future<void> refresh() async {
    if (loading) return;
    loading = true;
    try {
      final unread = await widget.api.unreadCount();
      if (mounted) setState(() => count = unread);
    } on ApiError catch (_) {
    } finally {
      loading = false;
    }
  }

  @override
  void dispose() {
    timer.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Уведомления',
    onPressed: widget.open,
    icon: Badge.count(
      count: count,
      isLabelVisible: count > 0,
      child: const Icon(Icons.notifications_none_rounded),
    ),
  );
}

class NotificationCenter extends StatefulWidget {
  const NotificationCenter(this.api, {super.key});
  final FinanceApi api;
  @override
  State<NotificationCenter> createState() => _NotificationCenterState();
}

class _NotificationCenterState extends State<NotificationCenter> {
  bool unread = false;
  int version = 0;
  Future<BusinessCalendar>? calendar;
  Future<int>? count;

  void reload() => setState(() {
    calendar = null;
    count = null;
    version++;
  });

  Future<void> open(Widget screen) async {
    await openPage<void>(context, screen);
    if (mounted) reload();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Уведомления'),
      actions: [
        IconButton(
          tooltip: 'Обновить',
          onPressed: reload,
          icon: const Icon(Icons.refresh_rounded),
        ),
        IconButton(
          tooltip: 'Настройки уведомлений',
          onPressed: () => open(NotificationSettingsScreen(widget.api)),
          icon: const Icon(Icons.tune_rounded),
        ),
        const SizedBox(width: 6),
      ],
    ),
    body: LoadedBody(
      calendar ??= widget.api.calendar(),
      reload,
      (zone) => Body(
        children: [
          FutureBuilder(
            future: count ??= widget.api.unreadCount(),
            builder: (context, snapshot) {
              final n = snapshot.data;
              return Wrap(
                spacing: 9,
                children: [
                  ChoiceChip(
                    label: const Text('Все'),
                    selected: !unread,
                    onSelected: (_) => setState(() => unread = false),
                  ),
                  ChoiceChip(
                    label: Text(
                      n == null ? 'Непрочитанные' : 'Непрочитанные  $n',
                    ),
                    selected: unread,
                    onSelected: (_) => setState(() => unread = true),
                  ),
                ],
              );
            },
          ),
          gap,
          PagedList<InboxItem>(
            key: ValueKey((version, unread)),
            fetch: (cursor) =>
                widget.api.notifications(unreadOnly: unread, cursor: cursor),
            item: (item) => NoticeCard(
              item,
              zone,
              open: () => open(NoticeDetails(widget.api, zone, item.id)),
            ),
            empty: Panel(
              children: [
                const SizedBox(height: 16),
                const Icon(
                  Icons.notifications_active_outlined,
                  size: 38,
                  color: pine,
                ),
                gap,
                Text(
                  unread ? 'Всё прочитано' : 'Здесь пока пусто',
                  style: section,
                  textAlign: TextAlign.center,
                ),
                smallGap,
                Text(
                  unread ? 'Новые уведомления появятся здесь.' : 'Здесь появятся напоминания о платежах, целях и лимитах бюджета.',
                  style: hint,
                  textAlign: TextAlign.center,
                ),
                gap,
                TextButton(
                  onPressed: () => open(NotificationSettingsScreen(widget.api)),
                  child: const Text('Настроить уведомления'),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
