import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/models/models.dart';
import 'package:lima/features/knowledge/domain/repositories/knowledge_repository.dart';
import 'package:lima/features/visits/presentation/view_models/pharma_circle_view_model.dart';

class _FakeKnowledgeRepository implements KnowledgeRepository {
  final List<Drug> drugs;
  final changesController = StreamController<Set<String>>.broadcast();
  int calls = 0;
  Object? error;

  _FakeKnowledgeRepository(this.drugs);

  @override
  Future<List<Drug>> getCachedPharmacyStock(int organizationId) async =>
      const [];

  @override
  Future<void> cachePharmacyStock(int organizationId, List<Drug> drugs) async {}

  @override
  Stream<Set<String>> get changes => changesController.stream;

  @override
  Future<List<Drug>> getKnowledgeDrugs({
    String? query,
    bool onlyWithPositivePrice = true,
    bool onlyWithDocuments = false,
    bool onlyCatalogueBindings = false,
  }) async {
    calls++;
    final currentError = error;
    if (currentError != null) throw currentError;
    return drugs.where((drug) {
      return (!onlyWithPositivePrice || drug.price > 0) &&
          (!onlyWithDocuments || drug.documentsCount > 0);
    }).toList();
  }

  @override
  Future<Drug?> getDrugModel(
    int drugId, {
    bool onlyWithPositivePrice = false,
  }) async => null;

  @override
  Future<List<DrugMaterial>> getDrugMaterialModels(int drugId) async => [];

  @override
  Future<void> updateMaterialCachedPath(
    int materialId,
    String localPath,
  ) async {}

  @override
  Future<void> clearMaterialsCache() async {}
}

void main() {
  test(
    'loads the full catalogue, including drugs without documents or price',
    () async {
      final repository = _FakeKnowledgeRepository([
        const Drug(
          id: 1,
          name: 'Aspirin',
          manufacturer: 'Factory',
          price: 1,
          documentsCount: 1,
        ),
        const Drug(
          id: 2,
          name: 'Amoxicillin',
          manufacturer: 'MedLab',
          price: 0,
        ),
      ]);
      final viewModel = PharmaCircleViewModel(repository);
      addTearDown(viewModel.dispose);
      addTearDown(repository.changesController.close);

      await Future.wait([viewModel.load(), viewModel.load()]);

      expect(repository.calls, 1);
      expect(viewModel.state.filteredDrugs, hasLength(2));
      viewModel.setQuery('a');
      expect(viewModel.state.filteredDrugs, hasLength(2));

      viewModel.setQuery('factory');
      expect(viewModel.state.filteredDrugs, hasLength(1));
      expect(viewModel.state.filteredDrugs.single.id, 1);

      viewModel.setQuery('amox');
      expect(viewModel.state.filteredDrugs.single.id, 2);

      viewModel.setQuery('fact');
      expect(viewModel.state.filteredDrugs.single.id, 1);

      viewModel.markMaterialShown(
        drugId: 2,
        drugName: 'Amoxicillin',
        documentId: 9,
      );
      expect(viewModel.state.shownMaterialsCount, 1);
      expect(viewModel.state.shownDrugNamesByDrug[2], 'Amoxicillin');
      expect(viewModel.state.shownDrugDescriptions, ['Amoxicillin · MedLab']);

      viewModel.clearShownMaterials(2);
      expect(viewModel.state.shownMaterialsCount, 0);
      expect(viewModel.state.shownDrugNamesByDrug, isEmpty);
    },
  );

  test('catalogue load failure can be retried successfully', () async {
    final repository = _FakeKnowledgeRepository(const [])
      ..error = StateError('offline');
    final viewModel = PharmaCircleViewModel(repository);
    addTearDown(viewModel.dispose);
    addTearDown(repository.changesController.close);

    await viewModel.load();
    expect(viewModel.state.isLoading, isFalse);
    expect(viewModel.state.error, contains('offline'));

    repository.error = null;
    await viewModel.load();
    expect(viewModel.state.isLoading, isFalse);
    expect(viewModel.state.error, isNull);
  });

  test('reloads the catalogue when local sync changes drugs', () async {
    final repository = _FakeKnowledgeRepository([
      const Drug(id: 3, name: 'Existing', manufacturer: 'Factory', price: 0),
    ]);
    final viewModel = PharmaCircleViewModel(repository);
    addTearDown(viewModel.dispose);
    addTearDown(repository.changesController.close);

    await viewModel.load();
    repository.drugs.add(
      const Drug(
        id: 4,
        name: 'Synced later',
        manufacturer: 'Factory',
        price: 0,
      ),
    );
    repository.changesController.add({'drugs'});
    await Future<void>.delayed(Duration.zero);

    expect(repository.calls, 2);
    expect(viewModel.state.drugs.map((drug) => drug.name), [
      'Existing',
      'Synced later',
    ]);
  });
}
