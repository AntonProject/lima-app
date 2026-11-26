import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lima/core/models/models.dart';
import 'package:lima/features/knowledge/domain/repositories/knowledge_repository.dart';

typedef PharmacyStockFetcher =
    Future<List<Drug>> Function(int organizationId, {String? query});

class PharmacyStockViewState {
  final List<Drug> drugs;
  final bool isLoading;
  final String query;
  final Map<int, int> quantities;
  final bool isActionLocked;
  final bool hasServerFilteredResults;

  const PharmacyStockViewState({
    this.drugs = const [],
    this.isLoading = true,
    this.query = '',
    this.quantities = const {},
    this.isActionLocked = false,
    this.hasServerFilteredResults = false,
  });

  List<Drug> get filteredDrugs {
    if (hasServerFilteredResults) return drugs;
    final normalized = query.trim().toLowerCase();
    if (normalized.isEmpty) return drugs;
    return drugs
        .where((drug) => drug.name.toLowerCase().contains(normalized))
        .toList(growable: false);
  }

  int get selectedCount =>
      quantities.values.fold(0, (sum, value) => sum + value);

  int availableStock(Drug drug) => drug.remainsStock ?? drug.stock ?? 0;

  bool isOverStock(Drug drug, int quantity) => quantity > availableStock(drug);

  bool get hasInvalidSelectedQty => quantities.entries.any((entry) {
    final drug = drugs
        .where((item) => (item.currentStockId ?? item.id) == entry.key)
        .firstOrNull;
    return drug != null && isOverStock(drug, entry.value);
  });

  PharmacyStockViewState copyWith({
    List<Drug>? drugs,
    bool? isLoading,
    String? query,
    Map<int, int>? quantities,
    bool? isActionLocked,
    bool? hasServerFilteredResults,
  }) => PharmacyStockViewState(
    drugs: drugs ?? this.drugs,
    isLoading: isLoading ?? this.isLoading,
    query: query ?? this.query,
    quantities: quantities ?? this.quantities,
    isActionLocked: isActionLocked ?? this.isActionLocked,
    hasServerFilteredResults:
        hasServerFilteredResults ?? this.hasServerFilteredResults,
  );
}

class PharmacyStockViewModel extends StateNotifier<PharmacyStockViewState> {
  final KnowledgeRepository _repository;
  final PharmacyStockFetcher? _fetchPharmacyStock;
  final bool Function() _isOffline;
  Timer? _queryDebounce;
  int? _organizationId;
  int _requestId = 0;

  PharmacyStockViewModel(
    this._repository, {
    PharmacyStockFetcher? fetchPharmacyStock,
    bool Function()? isOffline,
  }) : _fetchPharmacyStock = fetchPharmacyStock,
       _isOffline = isOffline ?? _defaultOnline,
       super(const PharmacyStockViewState());

  static bool _defaultOnline() => false;

  /*
   * Pharmacy inventory is organization-specific online. The local catalogue
   * remains the fallback so an offline visit can still be completed.
   */
  Future<void> load({required int organizationId}) async {
    _organizationId = organizationId;
    await _load(query: state.query);
  }

  Future<void> _load({required String query}) async {
    final requestId = ++_requestId;
    state = state.copyWith(isLoading: true);
    try {
      if (_fetchPharmacyStock != null &&
          _organizationId != null &&
          !_isOffline()) {
        final loaded = await _fetchPharmacyStock(
          _organizationId!,
          query: query.trim().isEmpty ? null : query.trim(),
        );
        if (!mounted || requestId != _requestId) return;
        if (query.trim().isEmpty) {
          await _repository.cachePharmacyStock(_organizationId!, loaded);
          if (!mounted || requestId != _requestId) return;
        }
        state = state.copyWith(
          drugs: List.unmodifiable(loaded),
          isLoading: false,
          hasServerFilteredResults: true,
        );
        return;
      }
    } catch (_) {
      // Keep inventory usable from SQLite when the API is unavailable.
    }
    final cached = _organizationId == null
        ? const <Drug>[]
        : await _repository.getCachedPharmacyStock(_organizationId!);
    final loaded = cached.isNotEmpty
        ? cached
        : await _repository.getKnowledgeDrugs();
    if (!mounted || requestId != _requestId) return;
    state = state.copyWith(
      drugs: List.unmodifiable(loaded),
      isLoading: false,
      hasServerFilteredResults: false,
    );
  }

  void setQuery(String query) {
    state = state.copyWith(query: query);
    _queryDebounce?.cancel();
    if (_organizationId == null || _fetchPharmacyStock == null) return;
    _queryDebounce = Timer(const Duration(milliseconds: 300), () {
      unawaited(_load(query: query));
    });
  }

  void setQuantity(int drugId, int quantity) {
    final updated = Map<int, int>.from(state.quantities)..[drugId] = quantity;
    state = state.copyWith(quantities: Map.unmodifiable(updated));
  }

  void replaceQuantities(Map<int, int> quantities) {
    state = state.copyWith(quantities: Map.unmodifiable(quantities));
  }

  void lockAction() => state = state.copyWith(isActionLocked: true);

  void unlockAction() => state = state.copyWith(isActionLocked: false);

  @override
  void dispose() {
    _queryDebounce?.cancel();
    super.dispose();
  }
}
