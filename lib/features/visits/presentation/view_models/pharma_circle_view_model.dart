import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lima/core/models/models.dart';
import 'package:lima/features/knowledge/domain/repositories/knowledge_repository.dart';

class PharmaCircleViewState {
  final List<Drug> drugs;
  final bool isLoading;
  final String? error;
  final String query;
  final Map<int, Set<int>> shownDocumentIdsByDrug;
  final Map<int, String> shownDrugNamesByDrug;

  const PharmaCircleViewState({
    this.drugs = const [],
    this.isLoading = true,
    this.error,
    this.query = '',
    this.shownDocumentIdsByDrug = const {},
    this.shownDrugNamesByDrug = const {},
  });

  List<Drug> get filteredDrugs {
    final normalized = query.trim().toLowerCase();
    if (normalized.length < 2) return drugs;
    return drugs
        .where(
          (drug) =>
              drug.name.toLowerCase().contains(normalized) ||
              drug.manufacturer.toLowerCase().contains(normalized),
        )
        .toList(growable: false);
  }

  int get shownMaterialsCount =>
      shownDocumentIdsByDrug.values.fold(0, (sum, ids) => sum + ids.length);

  List<String> get shownDrugDescriptions => [
    for (final entry in shownDrugNamesByDrug.entries)
      _descriptionFor(entry.key, entry.value),
  ];

  String _descriptionFor(int drugId, String name) {
    final manufacturer = drugs
        .where((drug) => drug.id == drugId)
        .map((drug) => drug.manufacturer.trim())
        .firstOrNull;
    return manufacturer == null || manufacturer.isEmpty || manufacturer == '—'
        ? name
        : '$name · $manufacturer';
  }

  PharmaCircleViewState copyWith({
    List<Drug>? drugs,
    bool? isLoading,
    String? error,
    bool clearError = false,
    String? query,
    Map<int, Set<int>>? shownDocumentIdsByDrug,
    Map<int, String>? shownDrugNamesByDrug,
  }) => PharmaCircleViewState(
    drugs: drugs ?? this.drugs,
    isLoading: isLoading ?? this.isLoading,
    error: clearError ? null : (error ?? this.error),
    query: query ?? this.query,
    shownDocumentIdsByDrug:
        shownDocumentIdsByDrug ?? this.shownDocumentIdsByDrug,
    shownDrugNamesByDrug: shownDrugNamesByDrug ?? this.shownDrugNamesByDrug,
  );
}

class PharmaCircleViewModel extends StateNotifier<PharmaCircleViewState> {
  final KnowledgeRepository _repository;
  late final StreamSubscription<Set<String>> _changesSubscription;
  Future<void>? _activeLoad;
  bool _reloadAfterLoad = false;

  PharmaCircleViewModel(this._repository)
    : super(const PharmaCircleViewState()) {
    _changesSubscription = _repository.changes.listen((tables) {
      if (tables.contains('drugs') || tables.contains('drug_materials')) {
        if (_activeLoad != null) {
          _reloadAfterLoad = true;
        } else {
          unawaited(load());
        }
      }
    });
  }

  Future<void> load() async {
    final active = _activeLoad;
    if (active != null) return active;
    final future = _loadInternal();
    _activeLoad = future;
    unawaited(
      future.whenComplete(() {
        if (identical(_activeLoad, future)) _activeLoad = null;
      }),
    );
    return future;
  }

  Future<void> _loadInternal() async {
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final loaded = await _repository.getKnowledgeDrugs(
        onlyWithPositivePrice: false,
        onlyCatalogueBindings: true,
      );
      if (!mounted) return;
      state = state.copyWith(
        drugs: List.unmodifiable(loaded),
        isLoading: false,
      );
    } catch (error) {
      if (!mounted) return;
      state = state.copyWith(isLoading: false, error: '$error');
    } finally {
      if (mounted && _reloadAfterLoad) {
        _reloadAfterLoad = false;
        unawaited(load());
      }
    }
  }

  void setQuery(String query) {
    state = state.copyWith(query: query);
  }

  void clearShownMaterials(int drugId) {
    final documents = _copyDocumentSelections();
    documents.remove(drugId);
    final names = Map<int, String>.from(state.shownDrugNamesByDrug)
      ..remove(drugId);
    state = state.copyWith(
      shownDocumentIdsByDrug: _freezeDocuments(documents),
      shownDrugNamesByDrug: Map.unmodifiable(names),
    );
  }

  void markMaterialShown({
    required int drugId,
    required String drugName,
    required int documentId,
  }) {
    final documents = _copyDocumentSelections();
    documents.putIfAbsent(drugId, () => <int>{}).add(documentId);
    final names = Map<int, String>.from(state.shownDrugNamesByDrug)
      ..[drugId] = drugName;
    state = state.copyWith(
      shownDocumentIdsByDrug: _freezeDocuments(documents),
      shownDrugNamesByDrug: Map.unmodifiable(names),
    );
  }

  Map<int, Set<int>> _copyDocumentSelections() => {
    for (final entry in state.shownDocumentIdsByDrug.entries)
      entry.key: Set<int>.from(entry.value),
  };

  static Map<int, Set<int>> _freezeDocuments(Map<int, Set<int>> source) =>
      Map.unmodifiable({
        for (final entry in source.entries)
          entry.key: Set<int>.unmodifiable(entry.value),
      });

  @override
  void dispose() {
    _changesSubscription.cancel();
    super.dispose();
  }
}
