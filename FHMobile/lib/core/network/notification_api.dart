part of 'api.dart';

extension NotificationApi on FinanceApi {
  Future<int> unreadCount() => _read(
    _authorized('/notifications/unread-count'),
    (data) => data['unread_count'] as int,
  );

  Future<Page<InboxItem>> notifications({
    bool unreadOnly = false,
    String? cursor,
  }) => _list(
    '/notifications',
    InboxItem.fromJson,
    cursor: cursor,
    filters: {'limit': '20', if (unreadOnly) 'unread_only': 'true'},
  );

  Future<InboxItem> notification(String id) => _read(
    _authorized('/notifications/${Uri.encodeComponent(id)}'),
    InboxItem.fromJson,
  );

  Future<InboxItem> markRead(String id) => _read(
    _authorized(
      '/notifications/${Uri.encodeComponent(id)}/read',
      method: 'POST',
    ),
    InboxItem.fromJson,
  );

  Future<NotificationSettings> notificationSettings() => _read(
    _authorized('/notification-settings'),
    NotificationSettings.fromJson,
  );

  Future<NotificationSettings> updateNotifications(
    NotificationSettings base,
    int days,
    Map<NoticeCategory, Channel> channels,
  ) {
    final changes = base.changes(days, channels);
    if (changes.isEmpty) return Future.value(base);
    return _read(
      _authorized(
        '/notification-settings',
        method: 'PATCH',
        body: {'expected_revision': base.revision, ...changes},
      ),
      NotificationSettings.fromJson,
    );
  }
}
