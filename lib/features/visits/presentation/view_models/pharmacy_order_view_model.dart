import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lima/core/models/models.dart';
import 'package:lima/core/providers/app_collections_provider.dart';
import 'package:lima/core/utils/swallowed.dart';
import 'package:lima/features/knowledge/domain/repositories/drug_catalogue_repository.dart';

import '../../domain/entities/pharmacy_order.dart';
import '../../domain/repositories/pharmacy_order_draft_repository.dart';
import '../../domain/use_cases/build_pharmacy_order_lines.dart';
import '../../domain/use_cases/submit_pharmacy_order.dart';

enum PharmacyOrderSubmissionStatus {
  idle,
  loading,
  sent,
  queued,
  rejected,
  noPriceMatrix,
  invalidLines,
  locationRequired,
  failed,
}

class PharmacyOrderSubmissionState {
  final PharmacyOrderSubmissionStatus status;
  final int skippedInvalidItems;
  final String? message;
  final bool remoteError;

  const PharmacyOrderSubmissionState({
    this.status = PharmacyOrderSubmissionStatus.idle,
    this.skippedInvalidItems = 0,
    this.message,
    this.remoteError = false,
  });

  bool get isBusy => status == PharmacyOrderSubmissionStatus.loading;
}

class PharmacyOrderSubmitContext {
  final int orderUserId;
  final String? medicalRepName;
  final int? userCompanyId;
  final int? organizationInn;
  final bool isOffline;
  final String comment;

  const PharmacyOrderSubmitContext({
    required this.orderUserId,
    required this.medicalRepName,
    required this.userCompanyId,
    required this.organizationInn,
    required this.isOffline,
    required this.comment,
  });
}

class PharmacyOrderViewModelConfig {
  final int pharmacyId;
  final String organizationName;
  final bool fromCart;
  final bool offline;
  final int? checkoutCartId;
  final int prepaymentPercent;
  final int buyerType;
  final int? selectedCompanyId;
  final int? paymentVariantId;
  final int? marginId;
  final int? marginPercent;
  final int? contractId;
  final Map<int, int> initialQuantities;
  final Map<int, Drug> initialDrugs;
  final List<CartItemSnapshot> cartItems;
  final int? plannedVisitId;
  final int? sourceVisitId;

  const PharmacyOrderViewModelConfig({
    required this.pharmacyId,
    this.organizationName = '',
    required this.fromCart,
    this.offline = false,
    required this.checkoutCartId,
    required this.prepaymentPercent,
    required this.buyerType,
    this.selectedCompanyId,
    this.paymentVariantId,
    this.marginId,
    this.marginPercent,
    this.contractId,
    required this.initialQuantities,
    required this.initialDrugs,
    required this.cartItems,
    this.plannedVisitId,
    this.sourceVisitId,
  });

  bool cartItemBelongsToCurrentOrder(CartItemSnapshot item) {
    if (checkoutCartId != null && item.cartId != checkoutCartId) return false;
    if (item.pharmacyId != pharmacyId) return false;
    if ((item.prepaymentPercent ?? 100) != prepaymentPercent) return false;
    if ((item.buyerType ?? 0) != buyerType) return false;
    if (contractId != null && item.contractId != contractId) return false;
    return item.plannedVisitId == plannedVisitId;
  }
}

class PharmacyOrderViewState {
  final Map<int, Drug> drugs;
  final Map<int, int> quantities;
  final String query;
  final bool isLoading;
  final bool isConfirming;
  final bool isActionLocked;
  final String? error;
  final PharmacyOrderSubmissionState submission;

  const PharmacyOrderViewState({
    this.drugs = const {},
    this.quantities = const {},
    this.query = '',
    this.isLoading = false,
    this.isConfirming = false,
    this.isActionLocked = false,
    this.error,
    this.submission = const PharmacyOrderSubmissionState(),
  });

  List<int> get selectedIds => quantities.entries
      .where((entry) => entry.value > 0)
      .map((entry) => entry.key)
      .toList(growable: false);

  double get total => selectedIds.fold<double>(0, (sum, id) {
    final drug = drugs[id];
    return sum + (drug?.price ?? 0) * (quantities[id] ?? 0);
  });

  double payableTotal(int prepaymentPercent) {
    final normalizedPercent = prepaymentPercent.clamp(0, 100);
    return total * normalizedPercent / 100;
  }

  bool get hasInvalidQuantities => selectedIds.any(isOverStock);

  bool isOverStock(int id) {
    final drug = drugs[id];
    if (drug == null) return false;
    return (quantities[id] ?? 0) > availableStock(drug);
  }

  bool canIncrease(int id) {
    final drug = drugs[id];
    if (drug == null) return false;
    return (quantities[id] ?? 0) < availableStock(drug);
  }

  static int availableStock(Drug drug) => drug.remainsStock ?? drug.stock ?? 0;

  PharmacyOrderViewState copyWith({
    Map<int, Drug>? drugs,
    Map<int, int>? quantities,
    String? query,
    bool? isLoading,
    bool? isConfirming,
    bool? isActionLocked,
    String? error,
    bool clearError = false,
    PharmacyOrderSubmissionState? submission,
  }) {
    return PharmacyOrderViewState(
      drugs: drugs ?? this.drugs,
      quantities: quantities ?? this.quantities,
      query: query ?? this.query,
      isLoading: isLoading ?? this.isLoading,
      isConfirming: isConfirming ?? this.isConfirming,
      isActionLocked: isActionLocked ?? this.isActionLocked,
      error: clearError ? null : (error ?? this.error),
      submission: submission ?? this.submission,
    );
  }
}

class PharmacyOrderViewModel extends StateNotifier<PharmacyOrderViewState> {
  final DrugCatalogueRepository _repository;
  final SubmitPharmacyOrder _submitPharmacyOrder;
  final PharmacyOrderDraftRepository _draftRepository;
  final PharmacyOrderViewModelConfig config;
  int _priceRefreshGeneration = 0;

  static int _selectionKey(Drug drug) => drug.currentStockId ?? drug.id;

  PharmacyOrderViewModel(
    this._repository,
    this._submitPharmacyOrder,
    this._draftRepository,
    this.config, {
    bool autoLoad = true,
  }) : super(
         PharmacyOrderViewState(
           drugs: Map.unmodifiable(config.initialDrugs),
           quantities: Map.unmodifiable(config.initialQuantities),
         ),
       ) {
    if (autoLoad) unawaited(load());
  }

  Future<void> load() async {
    state = state.copyWith(isLoading: true, clearError: true);
    final merged = {...state.drugs};

    if (config.fromCart) {
      for (final item in config.cartItems) {
        final selectionKey = item.currentStockId ?? item.drugId;
        if (!config.cartItemBelongsToCurrentOrder(item) ||
            !state.quantities.containsKey(selectionKey)) {
          continue;
        }
        merged[selectionKey] = Drug(
          id: item.drugId,
          name: item.name,
          manufacturer: item.manufacturer,
          price: item.price,
          serialNumber: item.serialNumber,
          expiryDate: item.expiryDate,
          stock: item.stock,
          currentStockId: item.currentStockId,
          bindingDrugId: item.bindingDrugId,
          imageUrl: item.imageUrl,
        );
      }
    }
    state = state.copyWith(drugs: Map.unmodifiable(merged));

    try {
      final loaded = await _repository.getOrderDrugs(
        organizationId: config.pharmacyId,
        offline: config.offline,
      );
      if (!mounted) return;
      final lotsByBinding = <int, int>{};
      for (final drug in loaded) {
        final bindingId = drug.bindingDrugId ?? drug.id;
        lotsByBinding.update(
          bindingId,
          (count) => count + 1,
          ifAbsent: () => 1,
        );
      }
      for (final incoming in loaded) {
        final belongsToCatalog =
            !config.fromCart &&
            incoming.currentStockId != null &&
            incoming.bindingDrugId != null;
        var selectionKey = _selectionKey(incoming);
        var belongsToCart =
            config.fromCart && state.quantities.containsKey(selectionKey);
        if (config.fromCart && !belongsToCart) {
          final bindingId = incoming.bindingDrugId ?? incoming.id;
          final selectedMatches = state.selectedIds
              .where((key) => state.drugs[key]?.id == incoming.id)
              .toList(growable: false);
          if (lotsByBinding[bindingId] == 1 && selectedMatches.length == 1) {
            selectionKey = selectedMatches.single;
            belongsToCart = true;
          }
        }
        if (!belongsToCatalog && !belongsToCart) continue;
        final existing = merged[selectionKey];
        merged[selectionKey] = _mergeDrug(
          incoming,
          existing,
          preserveExistingPrice: config.fromCart || config.marginId != null,
        );
      }
      state = state.copyWith(drugs: Map.unmodifiable(merged), isLoading: false);
      if (!config.offline && state.selectedIds.isNotEmpty) {
        await refreshCalculatedPrices(companyId: config.selectedCompanyId);
      }
    } catch (error) {
      if (!mounted) return;
      state = state.copyWith(isLoading: false, error: '$error');
    }
  }

  void increment(int id) {
    if (!state.canIncrease(id)) return;
    final quantities = {...state.quantities};
    quantities[id] = (quantities[id] ?? 0) + 1;
    state = state.copyWith(quantities: Map.unmodifiable(quantities));
  }

  void setQuery(String query) => state = state.copyWith(query: query);

  void setConfirming(bool value) => state = state.copyWith(isConfirming: value);

  void setActionLocked(bool value) =>
      state = state.copyWith(isActionLocked: value);

  void setQuantity(int id, int quantity) {
    final next = {...state.quantities};
    if (quantity <= 0) {
      next.remove(id);
    } else {
      next[id] = quantity;
    }
    state = state.copyWith(quantities: Map.unmodifiable(next));
  }

  void decrement(int id) {
    final current = state.quantities[id] ?? 0;
    final quantities = {...state.quantities};
    if (current <= 1) {
      quantities.remove(id);
    } else {
      quantities[id] = current - 1;
    }
    state = state.copyWith(quantities: Map.unmodifiable(quantities));
  }

  PharmacyOrderLinesResult buildSelectedLines() {
    final lineInputs = state.selectedIds.map((id) {
      final drug = state.drugs[id];
      if (drug == null) return null;
      final quantity = state.quantities[id] ?? 0;
      if (quantity <= 0) return null;
      return PharmacyOrderLineInput(
        drugId: drug.id,
        drugName: drug.name,
        quantity: quantity,
        salePrice: drug.price,
        incomeDetailingId: drug.currentStockId,
        bindingDrugId: drug.bindingDrugId,
        dictionaryDrugId: drug.dictionaryDrugId,
        serialNumber: drug.serialNumber,
        expiryDate: drug.expiryDate,
      );
    }).whereType<PharmacyOrderLineInput>();
    return const BuildPharmacyOrderLines()(lineInputs);
  }

  Future<PharmacyOrderPricingPreview?> calculateSelectedPricing({
    int? companyId,
  }) async {
    final lines = buildSelectedLines();
    if (lines.lines.isEmpty) return null;
    final preview = await _submitPharmacyOrder.calculatePricing(
      prepaymentPercent: config.prepaymentPercent,
      isWholesaler: config.buyerType == 1,
      companyId: companyId,
      contractId: config.contractId,
      orderTotal: state.total,
      lines: lines.lines,
    );
    return preview == null ? null : _keepListPrices(preview);
  }

  /// Same rule as the web: a price-list `sale_price` stays on the line and the
  /// calculation only prices the lines without one.
  PharmacyOrderPricingPreview _keepListPrices(
    PharmacyOrderPricingPreview preview,
  ) {
    final listPriced = {
      for (final drug in state.drugs.values)
        if (drug.hasListPrice && drug.currentStockId != null)
          drug.currentStockId!: drug.price,
    };
    return PharmacyOrderPricingPreview(
      terms: preview.terms,
      lines: List.unmodifiable(
        preview.lines.map((line) {
          final price = listPriced[line.incomeDetailingId];
          return price == null ? line : line.copyWith(salePrice: price);
        }),
      ),
    );
  }

  /// Puts calculated prices on selected lines the price list left unpriced.
  /// Only the latest request applies: markup depends on the order sum, so an
  /// older response describes quantities that no longer exist.
  Future<void> refreshCalculatedPrices({int? companyId}) async {
    final selected = state.selectedIds.map((id) => state.drugs[id]);
    if (selected.every((drug) => drug?.hasListPrice ?? true)) return;
    final generation = ++_priceRefreshGeneration;
    setActionLocked(true);
    try {
      final preview = await calculateSelectedPricing(companyId: companyId);
      if (!mounted || generation != _priceRefreshGeneration) return;
      if (preview == null) return;
      final byStockId = {
        for (final line in preview.lines) line.incomeDetailingId: line,
      };
      final drugs = {...state.drugs};
      for (final id in state.selectedIds) {
        final drug = drugs[id];
        final line = byStockId[drug?.currentStockId];
        if (drug == null || line == null) continue;
        drugs[id] = drug.withPrice(line.salePrice);
      }
      state = state.copyWith(drugs: Map.unmodifiable(drugs));
    } catch (error) {
      logSwallowed(error, 'PharmacyOrderViewModel.refreshCalculatedPrices');
    } finally {
      if (mounted && generation == _priceRefreshGeneration) {
        setActionLocked(false);
      }
    }
  }

  Future<PharmacyOrderSubmissionState> submitOrder(
    PharmacyOrderSubmitContext context,
  ) async {
    if (state.submission.isBusy) return state.submission;
    _setSubmission(
      const PharmacyOrderSubmissionState(
        status: PharmacyOrderSubmissionStatus.loading,
      ),
    );

    final orderLinesResult = buildSelectedLines();
    if (orderLinesResult.lines.isEmpty ||
        orderLinesResult.skippedInvalidItems > 0) {
      return _finishSubmission(
        PharmacyOrderSubmissionState(
          status: PharmacyOrderSubmissionStatus.invalidLines,
          skippedInvalidItems: orderLinesResult.skippedInvalidItems,
        ),
      );
    }

    var orderLines = orderLinesResult.lines;
    PharmacyOrderPricingTerms? pricingTerms = config.marginId == null
        ? null
        : PharmacyOrderPricingTerms(
            companyId: config.selectedCompanyId ?? context.userCompanyId,
            paymentVariantId: config.paymentVariantId ?? 1,
            marginId: config.marginId!,
            marginPercent: config.marginPercent,
            contractId: config.contractId,
            prepaymentPercent: config.prepaymentPercent,
            isWholesaler: config.buyerType == 1,
          );
    var pricesAlreadyCalculated = config.marginId != null;
    if (!context.isOffline) {
      if (pricingTerms == null) {
        try {
          final pricingPreview = await _submitPharmacyOrder.calculatePricing(
            prepaymentPercent: config.prepaymentPercent,
            isWholesaler: config.buyerType == 1,
            companyId: context.userCompanyId,
            contractId: config.contractId,
            orderTotal: state.total,
            lines: orderLines,
          );
          pricingTerms = pricingPreview?.terms;
          if (pricingPreview != null) {
            orderLines = _keepListPrices(pricingPreview).lines;
            pricesAlreadyCalculated = true;
          }
        } catch (error) {
          logSwallowed(error, 'PharmacyOrderViewModel.calculatePricing');
        }
      }
      if (pricingTerms == null) {
        return _finishSubmission(
          const PharmacyOrderSubmissionState(
            status: PharmacyOrderSubmissionStatus.noPriceMatrix,
          ),
        );
      }
    }

    final location = await _submitPharmacyOrder.resolveLocation(
      isOffline: context.isOffline,
    );
    if (location.isMissingRequired) {
      return _finishSubmission(
        const PharmacyOrderSubmissionState(
          status: PharmacyOrderSubmissionStatus.locationRequired,
        ),
      );
    }

    try {
      final draft = PharmacyOrderDraft(
        plannedVisitId: config.plannedVisitId,
        sourceVisitId: config.sourceVisitId,
        organizationId: config.pharmacyId,
        organizationName: config.organizationName,
        organizationInn: context.organizationInn,
        orderUserId: context.orderUserId,
        medicalRepName: context.medicalRepName,
        createdAt: DateTime.now(),
        comment: context.comment,
        prepaymentPercent: config.prepaymentPercent,
        buyerType: config.buyerType,
        isWholesaler: config.buyerType == 1,
        pricingTerms: pricingTerms,
        lines: orderLines,
        latitude: location.latitude,
        longitude: location.longitude,
      );
      final localId = await _draftRepository.saveDraft(draft);

      if (context.isOffline) {
        return _finishSubmission(
          PharmacyOrderSubmissionState(
            status: PharmacyOrderSubmissionStatus.queued,
            skippedInvalidItems: orderLinesResult.skippedInvalidItems,
          ),
        );
      }

      try {
        final submissionResult = await _submitPharmacyOrder.submitResult(
          orderUserId: context.orderUserId,
          organizationId: config.pharmacyId,
          plannedVisitId: config.plannedVisitId,
          sourceVisitId: config.sourceVisitId,
          pricingTerms: pricingTerms!,
          isWholesaler: config.buyerType == 1,
          orderComment: context.comment,
          lines: orderLines,
          pricesAlreadyCalculated: pricesAlreadyCalculated,
          latitude: location.latitude,
          longitude: location.longitude,
        );
        if (submissionResult.isFailure) {
          final original =
              submissionResult.failure is PharmacyOrderSubmissionFailure
              ? submissionResult.failure
              : submissionResult.failure?.cause;
          if (original is PharmacyOrderSubmissionFailure) {
            await _draftRepository.recordSubmissionFailure(
              localVisitId: localId,
              failure: original,
            );
            return _finishSubmission(
              PharmacyOrderSubmissionState(
                status: original.isPermanent
                    ? PharmacyOrderSubmissionStatus.rejected
                    : PharmacyOrderSubmissionStatus.queued,
                skippedInvalidItems: orderLinesResult.skippedInvalidItems,
                message: original.message,
                remoteError: !original.isPermanent,
              ),
            );
          }
          throw submissionResult.failure!;
        }
        final submission = submissionResult.requireValue;
        await _draftRepository.markSubmitted(
          localVisitId: localId,
          plannedVisitId: config.plannedVisitId,
          submission: submission,
          pricingTerms: pricingTerms,
          prepaymentPercent: config.prepaymentPercent,
          buyerType: config.buyerType,
          isWholesaler: config.buyerType == 1,
        );
        return _finishSubmission(
          PharmacyOrderSubmissionState(
            status: PharmacyOrderSubmissionStatus.sent,
            skippedInvalidItems: orderLinesResult.skippedInvalidItems,
          ),
        );
      } on PharmacyOrderSubmissionFailure catch (failure) {
        await _draftRepository.recordSubmissionFailure(
          localVisitId: localId,
          failure: failure,
        );
        return _finishSubmission(
          PharmacyOrderSubmissionState(
            status: failure.isPermanent
                ? PharmacyOrderSubmissionStatus.rejected
                : PharmacyOrderSubmissionStatus.queued,
            skippedInvalidItems: orderLinesResult.skippedInvalidItems,
            message: failure.message,
            remoteError: !failure.isPermanent,
          ),
        );
      }
    } catch (error) {
      return _finishSubmission(
        PharmacyOrderSubmissionState(
          status: PharmacyOrderSubmissionStatus.failed,
          message: '$error',
        ),
      );
    }
  }

  PharmacyOrderSubmissionState _finishSubmission(
    PharmacyOrderSubmissionState next,
  ) {
    _setSubmission(next);
    return next;
  }

  void _setSubmission(PharmacyOrderSubmissionState submission) {
    if (mounted) state = state.copyWith(submission: submission);
  }

  static Drug _mergeDrug(
    Drug incoming,
    Drug? existing, {
    required bool preserveExistingPrice,
  }) {
    return Drug(
      id: incoming.id,
      name: incoming.name,
      manufacturer: incoming.manufacturer,
      serialNumber: incoming.serialNumber ?? existing?.serialNumber,
      expiryDate: incoming.expiryDate ?? existing?.expiryDate,
      price: preserveExistingPrice && (existing?.price ?? 0) > 0
          ? existing!.price
          : (incoming.price > 0 ? incoming.price : (existing?.price ?? 0)),
      mainStock: incoming.mainStock ?? existing?.mainStock,
      stock: incoming.stock ?? existing?.stock,
      remainsStock: incoming.remainsStock ?? existing?.remainsStock,
      documentsCount: incoming.documentsCount,
      currentStockId: incoming.currentStockId ?? existing?.currentStockId,
      bindingDrugId: incoming.bindingDrugId ?? existing?.bindingDrugId,
      dictionaryDrugId: incoming.dictionaryDrugId ?? existing?.dictionaryDrugId,
      imageUrl: incoming.imageUrl ?? existing?.imageUrl,
      unitsPerPackage: incoming.unitsPerPackage ?? existing?.unitsPerPackage,
      hasListPrice: preserveExistingPrice
          ? incoming.hasListPrice || (existing?.hasListPrice ?? false)
          : incoming.hasListPrice,
    );
  }
}
