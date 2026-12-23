import 'settings_ui.dart';

class NotificationSettingsScreen extends StatefulWidget {
  const NotificationSettingsScreen(this.api, {super.key});
  final FinanceApi api;
  @override
  State<NotificationSettingsScreen> createState() =>
      _NotificationSettingsScreenState();
}

class _NotificationSettingsScreenState
    extends State<NotificationSettingsScreen> {
  Future<NotificationSettings>? settings;
  void reload() => setState(() => settings = null);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Настройки уведомлений')),
    body: LoadedBody(
      settings ??= widget.api.notificationSettings(),
      reload,
      (data) =>
          _Preferences(widget.api, data, reload, key: ValueKey(data.revision)),
    ),
  );
}

class _Preferences extends StatefulWidget {
  const _Preferences(this.api, this.data, this.reload, {super.key});
  final FinanceApi api;
  final NotificationSettings data;
  final VoidCallback reload;
  @override
  State<_Preferences> createState() => _PreferencesState();
}

class _PreferencesState extends State<_Preferences> {
  late final channels = Map.of(widget.data.channels);
  late final days = TextEditingController(
    text: widget.data.leadDays.toString(),
  );
  bool busy = false, stale = false;
  String? error;

  int? get lead {
    final value = days.text.trim();
    if (!RegExp(r'^\d{1,3}$').hasMatch(value)) return null;
    final n = int.parse(value);
    return n <= 365 ? n : null;
  }

  @override
  void dispose() {
    days.dispose();
    super.dispose();
  }

  Future<void> save() async {
    final n = lead;
    if (n == null || busy || stale) return;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.api.updateNotifications(widget.data, n, channels);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Настройки сохранены')));
      Navigator.pop(context);
    } on ApiError catch (e) {
      stale = e.code == 'NOTIFICATION_CONFLICT' || e.uncertain;
      error = stale
          ? 'Сверьте настройки с сервером перед повторным сохранением.'
          : e.message;
      if (e.code == 'NOTIFICATION_CONFLICT') {
        error = 'Настройки изменились на другом устройстве. Загрузите их и проверьте ещё раз.';
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget row(NoticeCategory c) {
    final choice = channels[c]!;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  c.name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    color: ink,
                    fontSize: 15,
                  ),
                ),
                Text(
                  c.description,
                  style: const TextStyle(color: muted, fontSize: 12),
                ),
              ],
            ),
          ),
          SizedBox(
            width: 66,
            child: Semantics(
              label: '${c.name} в приложении',
              child: Switch(
                key: ValueKey('in-${c.code}'),
                value: choice.inApp,
                onChanged: (v) => setState(
                  () => channels[c] = (inApp: v, push: v && choice.push),
                ),
              ),
            ),
          ),
          SizedBox(
            width: 60,
            child: Semantics(
              label: '${c.name} через push',
              child: Switch(
                key: ValueKey('push-${c.code}'),
                value: choice.push,
                onChanged: !choice.inApp
                    ? null
                    : (v) =>
                          setState(() => channels[c] = (inApp: true, push: v)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final n = lead;
    final dirty = n != null && widget.data.changes(n, channels).isNotEmpty;
    return PopScope(
      canPop: !busy,
      child: Column(
        children: [
          Expanded(
            child: Body(
              children: [
                AbsorbPointer(
                  absorbing: busy || stale,
                  child: Panel(
                    children: [
                      const Text('Напомнить заранее', style: section),
                      smallGap,
                      const Text(
                        'За сколько дней до платежа или взноса',
                        style: hint,
                      ),
                      gap,
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final compact =
                              constraints.maxWidth < 285 ||
                              MediaQuery.textScalerOf(context).scale(14) > 16;
                          final field = TextFormField(
                            controller: days,
                            keyboardType: TextInputType.number,
                            onChanged: (_) => setState(() {}),
                            decoration: const InputDecoration(
                              labelText: 'Дней',
                              isDense: true,
                              contentPadding: EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 13,
                              ),
                            ),
                          );
                          final presets = Wrap(
                            spacing: 6,
                            children: [
                              for (final number in [0, 1, 3, 7])
                                ChoiceChip(
                                  label: Text('$number'),
                                  showCheckmark: false,
                                  selected: n == number,
                                  onSelected: (_) =>
                                      setState(() => days.text = '$number'),
                                ),
                            ],
                          );
                          if (compact) {
                            return Column(children: [field, smallGap, presets]);
                          }
                          return Row(
                            children: [
                              Expanded(child: field),
                              const SizedBox(width: 8),
                              presets,
                            ],
                          );
                        },
                      ),
                      smallGap,
                      if (n == null)
                        const Text(
                          'Введите целое число от 0 до 365.',
                          style: TextStyle(color: danger),
                        )
                      else
                        const Text(
                          'При значении 0 останутся напоминания в день срока и при просрочке.',
                          style: TextStyle(fontSize: 13, color: muted),
                        ),
                    ],
                  ),
                ),
                gap,
                AbsorbPointer(
                  absorbing: busy || stale,
                  child: Panel(
                    children: [
                      const Row(
                        children: [
                          Expanded(child: Text('Категории', style: section)),
                          SizedBox(
                            width: 66,
                            child: Text(
                              'В центре',
                              textAlign: TextAlign.center,
                              style: hint,
                            ),
                          ),
                          SizedBox(
                            width: 60,
                            child: Text(
                              'Push',
                              textAlign: TextAlign.center,
                              style: hint,
                            ),
                          ),
                        ],
                      ),
                      smallGap,
                      for (final category in NoticeCategory.values) ...[
                        const Divider(height: 1, color: mist),
                        row(category),
                      ],
                    ],
                  ),
                ),
                gap,
                const Text(
                  'Push на этом стенде имитируется. При отключении категории её сообщения закроются и останутся в истории.',
                  style: hint,
                ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (error != null) ...[Notice(error!), smallGap],
                    if (stale)
                      Primary('Загрузить настройки', widget.reload)
                    else
                      Primary(
                        'Сохранить настройки',
                        dirty ? save : null,
                        busy: busy,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
