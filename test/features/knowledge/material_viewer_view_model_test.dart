import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/models/models.dart';
import 'package:lima/features/knowledge/domain/repositories/knowledge_repository.dart';
import 'package:lima/features/knowledge/domain/services/material_access_service.dart';
import 'package:lima/features/knowledge/presentation/view_models/material_viewer_view_model.dart';

class _KnowledgeRepository implements KnowledgeRepository {
  final Map<int, String> cachedPaths = {};
  @override
  Future<List<Drug>> getCachedPharmacyStock(int organizationId) async =>
      const [];

  @override
  Future<void> cachePharmacyStock(int organizationId, List<Drug> drugs) async {}

  @override
  Stream<Set<String>> get changes => const Stream.empty();

  @override
  Future<List<Drug>> getKnowledgeDrugs({
    String? query,
    bool onlyWithPositivePrice = true,
    bool onlyWithDocuments = false,
    bool onlyCatalogueBindings = false,
  }) async => const [];

  @override
  Future<Drug?> getDrugModel(
    int drugId, {
    bool onlyWithPositivePrice = false,
  }) async => const Drug(id: 1, name: 'Drug', manufacturer: '', price: 0);

  @override
  Future<List<DrugMaterial>> getDrugMaterialModels(int drugId) async => const [
    DrugMaterial(
      id: 10,
      drugId: 1,
      title: 'Document',
      fileType: 'pdf',
      url: '/files/10',
    ),
  ];

  @override
  Future<void> updateMaterialCachedPath(
    int materialId,
    String localPath,
  ) async {
    cachedPaths[materialId] = localPath;
  }

  @override
  Future<void> clearMaterialsCache() async {}
}

class _MaterialAccess implements MaterialAccessService {
  final List<Completer<String>> results = [
    Completer<String>(),
    Completer<String>(),
  ];
  final List<bool> forceRefreshCalls = [];
  int calls = 0;

  Completer<String> get result => results.first;

  @override
  Future<String> ensureLocal(
    DrugMaterial material, {
    required String cacheName,
    bool forceRefresh = false,
  }) {
    calls++;
    forceRefreshCalls.add(forceRefresh);
    return results[calls - 1].future;
  }
}

void main() {
  test('concurrent preview and export share one material download', () async {
    final access = _MaterialAccess();
    final viewModel = MaterialViewerViewModel(
      _KnowledgeRepository(),
      access,
      drugId: 1,
      initialIndex: 0,
    );
    addTearDown(viewModel.dispose);
    await viewModel.load();

    final preview = viewModel.ensureLocal(0, cacheName: 'preview.pdf');
    final export = viewModel.ensureLocal(0, cacheName: 'export.pdf');
    expect(access.calls, 1);

    access.result.complete('/tmp/document.pdf');
    expect(await preview, '/tmp/document.pdf');
    expect(await export, '/tmp/document.pdf');
    expect(viewModel.state.localPaths[0], '/tmp/document.pdf');
  });

  test(
    'video player failure forces a fresh download and stores its path',
    () async {
      final repository = _KnowledgeRepository();
      final access = _MaterialAccess();
      final viewModel = MaterialViewerViewModel(
        repository,
        access,
        drugId: 1,
        initialIndex: 0,
      );
      addTearDown(viewModel.dispose);
      await viewModel.load();
      final download = viewModel.ensureLocal(0, cacheName: 'video.mp4');
      access.result.complete('/tmp/broken.mp4');
      await download;

      viewModel.markFailed(0);

      expect(viewModel.state.hasFailed(0), isTrue);
      expect(viewModel.state.localPaths, isEmpty);
      expect(viewModel.state.isDownloading(0), isFalse);

      viewModel.retry(0);
      final retry = viewModel.ensureLocal(0, cacheName: 'video.mp4');
      expect(access.calls, 2);
      expect(access.forceRefreshCalls, [false, true]);
      access.results[1].complete('/tmp/video_refresh.mp4');
      expect(await retry, '/tmp/video_refresh.mp4');
      expect(viewModel.state.localPaths[0], '/tmp/video_refresh.mp4');
      expect(repository.cachedPaths[10], '/tmp/video_refresh.mp4');
    },
  );
}
