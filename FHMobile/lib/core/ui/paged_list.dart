import 'package:material_ui/material_ui.dart' hide Page;

import '../network/errors.dart';
import '../network/models.dart';
import 'style.dart';

class PagedList<T> extends StatefulWidget {
  const PagedList({
    required this.fetch,
    required this.item,
    required this.empty,
    super.key,
  });
  final Future<Page<T>> Function(String? cursor) fetch;
  final Widget Function(T) item;
  final Widget empty;

  @override
  State<PagedList<T>> createState() => _PagedListState<T>();
}

class _PagedListState<T> extends State<PagedList<T>> {
  final items = <T>[];
  String? next, error;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() {
      error = null;
      busy = true;
    });
    try {
      final result = await widget.fetch(next);
      if (!mounted) return;
      items.addAll(result.items);
      next = result.next;
    } on ApiError catch (e) {
      error = e.message;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ...items.map(widget.item),
      if (busy)
        const Padding(
          padding: EdgeInsets.all(20),
          child: Center(child: CircularProgressIndicator()),
        )
      else if (error != null)
        Notice(error!, retry: load)
      else if (next != null)
        TextButton(onPressed: load, child: const Text('Показать ещё'))
      else if (items.isEmpty)
        widget.empty,
    ],
  );
}
