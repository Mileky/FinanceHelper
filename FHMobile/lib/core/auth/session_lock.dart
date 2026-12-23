Future<void> withSessionLock(Future<void> Function() task) => task();
