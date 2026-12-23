import 'dart:async';
import 'dart:js_interop';

@JS('navigator.locks')
external JSObject? get _locks;
@JS('navigator.locks.request')
external JSPromise<JSAny?> _request(JSString name, JSFunction callback);

Future<void> withSessionLock(Future<void> Function() task) async {
  if (_locks == null) return task();
  Object? failure;
  StackTrace? trace;
  final run = Zone.current.bindCallback<Future<JSAny?>>(() async {
    try {
      await task();
    } catch (e, stack) {
      failure = e;
      trace = stack;
    }
    return null;
  });

  await _request(
    'finance-session'.toJS,
    ((JSAny? lock) => run().toJS).toJS,
  ).toDart;
  if (failure != null) Error.throwWithStackTrace(failure!, trace!);
}
