import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/models/models.dart';
import 'package:lima/features/knowledge/domain/repositories/knowledge_repository.dart';
import 'package:lima/features/visits/presentation/view_models/pharmacy_stock_view_model.dart';
import 'package:lima/features/visits/widgets/pharmacy_stock_widgets.dart';

class _FakeKnowledgeRepository implements KnowledgeRepository {
  List<Drug> cachedStock = const [];
  int? cachedOrganizationId;
  int cacheWrites = 0;

  @override
  Future<List<Drug>> getCachedPharmacyStock(int organizationId) async =>
      cachedOrganizationId == organizationId ? cachedStock : const [];

  @override
  Future<void> cachePharmacyStock(int organizationId, List<Drug> drugs) async {
    cachedOrganizationId = organizationId;
    cachedStock = drugs;
    cacheWrites++;
  }

  @override
  Stream<Set<String>> get changes => const Stream.empty();

  @override
  Future<List<Drug>> getKnowledgeDrugs({
    String? query,
    bool onlyWithPositivePrice = true,
    bool onlyWithDocuments = false,
    bool onlyCatalogueBindings = false,
  }) async => const [
    Drug(
      id: 1,
      name: 'Drug',
      manufacturer: 'Factory',
      price: 10,
      stock: 5,
      remainsStock: 5,
    ),
  ];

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
  test('tracks separate stock lots for the same drug binding', () async {
    final model = PharmacyStockViewModel(
      _FakeKnowledgeRepository(),
      fetchPharmacyStock: (_, {query}) async => [
        Drug(
          id: 7,
          name: 'Drug',
          manufacturer: 'Maker',
          price: 100,
          stock: 5,
          currentStockId: 701,
          bindingDrugId: 7,
        ),
        Drug(
          id: 7,
          name: 'Drug',
          manufacturer: 'Maker',
          price: 120,
          stock: 8,
          currentStockId: 702,
          bindingDrugId: 7,
        ),
      ],
    );
    addTearDown(model.dispose);

    await model.load(organizationId: 458);
    model.setQuantity(701, 4);
    model.setQuantity(702, 6);

    expect(model.state.quantities, {701: 4, 702: 6});
    expect(model.state.hasInvalidSelectedQty, isFalse);
  });

  test('formats stock expiry dates without a time or timezone shift', () {
    expect(formatStockExpiryDate('2026-11-25T22:00:00Z'), '25.11.2026');
  });

  test('keeps quantity validation in immutable stock state', () async {
    final viewModel = PharmacyStockViewModel(_FakeKnowledgeRepository());
    addTearDown(viewModel.dispose);

    await viewModel.load(organizationId: 458);
    viewModel.setQuantity(1, 6);
    expect(viewModel.state.selectedCount, 6);
    expect(viewModel.state.hasInvalidSelectedQty, isTrue);

    viewModel.setQuantity(1, 5);
    expect(viewModel.state.hasInvalidSelectedQty, isFalse);
    viewModel.setQuery('drug');
    expect(viewModel.state.filteredDrugs.single.id, 1);
  });

  test('loads pharmacy inventory and forwards search to the server', () async {
    final requests = <(int, String?)>[];
    final repository = _FakeKnowledgeRepository();
    final viewModel = PharmacyStockViewModel(
      repository,
      fetchPharmacyStock: (organizationId, {query}) async {
        requests.add((organizationId, query));
        return const [
          Drug(
            id: 9,
            name: 'Server result',
            manufacturer: 'Factory',
            price: 20,
          ),
        ];
      },
      isOffline: () => false,
    );
    addTearDown(viewModel.dispose);

    await viewModel.load(organizationId: 458);
    expect(requests, [(458, null)]);
    expect(viewModel.state.filteredDrugs.single.id, 9);
    expect(repository.cacheWrites, 1);
    expect(repository.cachedStock.single.id, 9);

    viewModel.setQuery('DINDROL');
    await Future<void>.delayed(const Duration(milliseconds: 350));

    expect(requests.last, (458, 'DINDROL'));
    // Online search mirrors the server's result, even if it doesn't contain
    // the exact local substring.
    expect(viewModel.state.filteredDrugs.single.id, 9);
    expect(repository.cacheWrites, 1);
  });

  test('uses the pharmacy specific lot cache when offline', () async {
    final repository = _FakeKnowledgeRepository()
      ..cachedOrganizationId = 458
      ..cachedStock = [
        const Drug(
          id: 7,
          name: 'Lot one',
          manufacturer: 'Factory',
          price: 100,
          currentStockId: 701,
          bindingDrugId: 7,
        ),
        const Drug(
          id: 7,
          name: 'Lot two',
          manufacturer: 'Factory',
          price: 120,
          currentStockId: 702,
          bindingDrugId: 7,
        ),
      ];
    final viewModel = PharmacyStockViewModel(
      repository,
      fetchPharmacyStock: (_, {query}) async => throw StateError('offline'),
      isOffline: () => true,
    );
    addTearDown(viewModel.dispose);

    await viewModel.load(organizationId: 458);

    expect(viewModel.state.drugs.map((drug) => drug.currentStockId), [
      701,
      702,
    ]);
  });
}
