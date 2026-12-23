import 'package:material_ui/material_ui.dart';

import '../network/errors.dart';
import '../network/validation.dart';
import 'style.dart';

mixin FieldFeedback<T extends StatefulWidget> on State<T> {
  List<FieldIssue> _issues = const [];
  final _first = GlobalKey();

  void showIssues(List<FieldIssue> issues) {
    if (!mounted) return;
    setState(() => _issues = issues);
    if (issues.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _first.currentContext;
      if (mounted && target != null) {
        Scrollable.ensureVisible(
          target,
          alignment: .45,
          duration: const Duration(milliseconds: 220),
        );
      }
    });
  }

  String? formError(ApiError error, Set<String> visible) {
    final issues = error.fields;
    showIssues(issues);
    if (issues.isEmpty) return error.message;
    final rest = issues.where((e) => !visible.contains(e.path));
    return rest.isEmpty ? null : rest.map((e) => e.summary).join('\n');
  }

  void changeField(VoidCallback update) {
    setState(() {
      _issues = const [];
      update();
    });
  }

  void clearIssues() {
    if (_issues.isNotEmpty) showIssues(const []);
  }

  Widget? fieldHint(String path, {bool nested = false}) {
    final matches = _issues.where(
      (e) =>
          e.path == path ||
          (nested &&
              (e.path.startsWith('$path.') || e.path.startsWith('$path['))),
    );
    if (matches.isEmpty) return null;
    return Semantics(
      key: matches.first == _issues.first ? _first : null,
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Text(
          matches.map((e) => e.path == path ? e.message : e.summary).join('\n'),
          style: const TextStyle(color: danger, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}
