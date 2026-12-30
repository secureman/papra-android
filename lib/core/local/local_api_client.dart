import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../network/api_client.dart';
import '../network/api_exception.dart';
import '../network/models.dart';
import 'local_library.dart';

/// Stands in for [ApiClient] so the existing screens work against the
/// on-device library. Nothing here touches the network.
class LocalApiClient implements ApiClient {
  LocalApiClient({Future<LocalLibrary> Function()? open}) : _open = open ?? _openDefault;

  final Future<LocalLibrary> Function() _open;
  Future<LocalLibrary>? _library;

  static Future<LocalLibrary> _openDefault() async {
    final docs = await getApplicationDocumentsDirectory();
    return LocalLibrary.open(Directory('${docs.path}/library'));
  }

  /// Used by the backup screen for operations the server API doesn't have.
  Future<T> withLibrary<T>(Future<T> Function(LocalLibrary library) fn) => _run(fn);

  @override
  Future<List<PapraTaggingRule>> listTaggingRules() => _run((l) => l.listTaggingRules());

  @override
  Future<void> createTaggingRule({
    required String name,
    String? description,
    required bool enabled,
    String conditionMatchMode = 'all',
    required List<PapraTaggingCondition> conditions,
    required List<String> tagIds,
  }) =>
      _run((l) => l.createTaggingRule(
            name: name,
            description: description,
            enabled: enabled,
            matchMode: conditionMatchMode,
            conditions: conditions,
            tagIds: tagIds,
          ));

  @override
  Future<void> updateTaggingRule(
    String ruleId, {
    String? name,
    String? description,
    bool? enabled,
    String? conditionMatchMode,
    List<PapraTaggingCondition>? conditions,
    List<String>? tagIds,
  }) =>
      _run((l) => l.updateTaggingRule(
            ruleId,
            name: name,
            description: description,
            enabled: enabled,
            matchMode: conditionMatchMode,
            conditions: conditions,
            tagIds: tagIds,
          ));

  @override
  Future<void> deleteTaggingRule(String ruleId) => _run((l) => l.deleteTaggingRule(ruleId));

  @override
  Future<String> applyTaggingRuleToExisting(String ruleId) => _run((l) async {
        await l.applyRuleToExisting(ruleId);
        return '';
      });

  Future<T> _run<T>(Future<T> Function(LocalLibrary library) fn) async {
    try {
      return await fn(await (_library ??= _open()));
    } on PapraApiException {
      rethrow;
    } on StateError catch (e) {
      throw PapraApiException(message: e.message);
    } catch (_) {
      throw const PapraApiException(message: 'Could not access the library on this device.');
    }
  }

  @override
  Future<DocumentsResponse> listDocuments({
    String search = '',
    int pageIndex = 0,
    int pageSize = 100,
    String sortField = 'createdAt',
    String sortOrder = 'desc',
  }) =>
      _run((l) => l.listDocuments(
            search: search,
            pageIndex: pageIndex,
            pageSize: pageSize,
            sortField: sortField,
            sortOrder: sortOrder,
          ));

  @override
  Future<DocumentsResponse> listDeletedDocuments({int pageIndex = 0, int pageSize = 100}) =>
      _run((l) => l.listDocuments(deleted: true, pageIndex: pageIndex, pageSize: pageSize));

  @override
  Future<String> uploadDocument({
    required String filePath,
    required String fileName,
    String? folderId,
    void Function(int sent, int total)? onProgress,
  }) =>
      _run((l) async {
        final id = await l.importFile(filePath, fileName,
            folderId: (folderId?.isEmpty ?? true) ? null : folderId);
        final size = await File(filePath).length();
        onProgress?.call(size, size);
        return id;
      });

  @override
  Future<void> downloadDocument({
    required String documentId,
    required String savePath,
    void Function(int received, int total)? onReceiveProgress,
  }) =>
      _run((l) async {
        await l.exportFile(documentId, savePath);
        final size = await File(savePath).length();
        onReceiveProgress?.call(size, size);
      });

  @override
  Future<PapraDocument> getDocument(String documentId) => _run((l) async =>
      await l.getDocument(documentId) ?? (throw StateError('Document not found.')));

  @override
  Future<void> trashDocument(String documentId) => _run((l) => l.trashDocument(documentId));

  @override
  Future<void> restoreDocument(String documentId) => _run((l) => l.restoreDocument(documentId));

  @override
  Future<void> permanentlyDeleteDocument(String documentId) =>
      _run((l) => l.deleteDocument(documentId));

  @override
  Future<void> emptyTrash() => _run((l) => l.emptyTrash());

  @override
  Future<void> renameDocument(String documentId, String newName) =>
      _run((l) => l.renameDocument(documentId, newName));

  @override
  Future<void> moveDocumentToFolder(String documentId, String? folderId) =>
      _run((l) => l.moveDocument(documentId, folderId));

  @override
  Future<List<PapraTag>> listTags() => _run((l) => l.listTags());

  @override
  Future<void> createTag({required String name, required String color, String? description}) =>
      _run((l) => l.createTag(name, color, description));

  @override
  Future<void> updateTag(String tagId, {String? name, String? color, String? description}) =>
      _run((l) => l.updateTag(tagId, name: name, color: color, description: description));

  @override
  Future<void> deleteTag(String tagId) => _run((l) => l.deleteTag(tagId));

  @override
  Future<void> addTagToDocument(String documentId, String tagId) =>
      _run((l) => l.addTag(documentId, tagId));

  @override
  Future<void> removeTagFromDocument(String documentId, String tagId) =>
      _run((l) => l.removeTag(documentId, tagId));

  @override
  Future<List<PapraFolder>> listFolders() => _run((l) => l.listFolders());

  @override
  Future<FolderContentsResponse> getFolderContents({String? folderId}) =>
      _run((l) => l.folderContents((folderId?.isEmpty ?? true) ? null : folderId));

  @override
  Future<void> createFolder({required String name, String? parentId}) =>
      _run((l) => l.createFolder(name, parentId));

  @override
  Future<void> updateFolder(String folderId, {String? name, String? parentId}) =>
      _run((l) => l.updateFolder(folderId, name: name, parentId: parentId));

  @override
  Future<void> deleteFolder(String folderId, {bool force = false}) =>
      _run((l) => l.deleteFolder(folderId, force: force));

  @override
  Future<List<PapraCustomPropertyValue>> getDocumentCustomProperties(String documentId) async =>
      const [];

  @override
  Future<List<PapraCustomProperty>> listCustomProperties() async => const [];

  /// Server-only features (sharing, intake emails, server backups) are hidden from the UI; calling one reports that plainly.
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const PapraApiException(message: 'Not available in the offline app yet.');
}
