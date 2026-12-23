part of 'api.dart';

extension ImportsApi on FinanceApi {
  Future<Inspection> inspectStatement(StatementFile file, Json options) =>
      _read(
        _authorized(
          '/imports/inspect',
          method: 'POST',
          statement: file,
          body: options,
        ),
        Inspection.fromJson,
      );
  Future<ImportBatch> uploadStatement(
    StatementFile file,
    Json input,
    String key,
  ) => _read(
    _authorized(
      '/imports',
      method: 'POST',
      statement: file,
      body: input,
      key: key,
    ),
    ImportBatch.fromJson,
  );
  Future<Page<ImportBatch>> imports(String? cursor) =>
      _list('/imports', ImportBatch.fromJson, cursor: cursor);
  Future<ImportBatch> batch(String id) =>
      _read(_authorized('/imports/$id'), ImportBatch.fromJson);
  Future<Page<ImportRow>> importRows(
    String id, {
    String? status,
    String? cursor,
    int limit = 50,
    int? transferFor,
  }) => _list(
    '/imports/$id/rows',
    ImportRow.fromJson,
    cursor: cursor,
    filters: {
      'status': ?status,
      'limit': '$limit',
      'transfer_for': ?transferFor?.toString(),
    },
  );
  Future<ImportRow?> importRow(String id, int number) async {
    final page = await importRows(
      id,
      cursor: number > 1 ? '${number - 1}' : null,
      limit: 1,
    );
    return page.items.where((r) => r.number == number).firstOrNull;
  }

  Future<ImportBatch> decideImport(
    ImportBatch batch,
    List<Json> items,
    String key,
  ) => _read(
    _authorized(
      '/imports/${batch.id}/decisions',
      method: 'POST',
      body: {'expected_revision': batch.revision, 'items': items},
      key: key,
    ),
    ImportBatch.fromJson,
  );
  Future<ImportBatch> commandImport(
    ImportBatch batch,
    ImportCommand command,
    String key, {
    List<int>? numbers,
    bool confirmRebase = false,
    String? previewToken,
  }) => _read(
    _authorized(
      '/imports/${batch.id}/${command.name}',
      method: 'POST',
      body: {
        'expected_revision': batch.revision,
        'confirm': true,
        'numbers': ?numbers,
        'preview_token': ?previewToken,
        if (confirmRebase) 'confirm_rebase': true,
      },
      key: key,
    ),
    ImportBatch.fromJson,
  );
  Future<List<ImportTemplate>> importTemplates() => _all(
    (cursor) =>
        _list('/import-templates', ImportTemplate.fromJson, cursor: cursor),
  );
  Future<ImportTemplate> saveImportTemplate(
    Json input,
    String key, {
    ImportTemplate? replace,
  }) => _read(
    _authorized(
      replace == null ? '/import-templates' : '/import-templates/${replace.id}',
      method: replace == null ? 'POST' : 'PUT',
      body: {...input, 'expected_revision': ?replace?.revision},
      key: key,
    ),
    ImportTemplate.fromJson,
  );
  Future<void> deleteImportTemplate(ImportTemplate t, String key) =>
      _authorized(
        '/import-templates/${t.id}/delete',
        method: 'POST',
        body: {'expected_revision': t.revision},
        key: key,
      );
}
