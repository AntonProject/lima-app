import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lima/core/providers/connectivity_provider.dart';
import 'package:lima/core/models/models.dart';
import 'package:lima/features/collections/domain/repositories/cart_repository.dart';
import 'package:lima/features/collections/domain/repositories/favorites_repository.dart';
import 'package:lima/features/collections/domain/entities/cart_server_item.dart';
import 'package:lima/features/collections/domain/use_cases/toggle_favorite_pharmacy.dart';
import 'package:lima/features/collections/providers/collections_repository_providers.dart';
import 'package:lima/core/utils/swallowed.dart';

class CartItemSnapshot {
  final int? cartItemId;
  final int drugId;
  final String name;
  final String manufacturer;
  final double price;
  final String? serialNumber;
  final String? expiryDate;
  final int? stock;
  final int quantity;
  final int? pharmacyId;
  final String? pharmacyName;
  final String? addedAt;
  final int? cartId;
  final int? prepaymentPercent;
  final int? buyerType;
  final int? contractId;
  final int? marginId;
  final int? paymentVariantId;
  final int? marginPercent;
  final String? imageUrl;
  final int? plannedVisitId;

  /// Stock position ID (income_detailing_id / current_stock_id from price-list).
  /// Required to create a proper Бронь order on the backend.
  final int? currentStockId;

  /// Binding-level drug ID (drug.id from drug_binding, not dict drug_id).
  final int? bindingDrugId;

  const CartItemSnapshot({
    this.cartItemId,
    required this.drugId,
    required this.name,
    required this.manufacturer,
    required this.price,
    this.serialNumber,
    this.expiryDate,
    this.stock,
    required this.quantity,
    this.pharmacyId,
    this.pharmacyName,
    this.addedAt,
    this.cartId,
    this.prepaymentPercent,
    this.buyerType,
    this.contractId,
    this.marginId,
    this.paymentVariantId,
    this.marginPercent,
    this.imageUrl,
    this.plannedVisitId,
    this.currentStockId,
    this.bindingDrugId,
  });

  double get total => price * quantity;

  CartItemSnapshot copyWith({int? quantity}) {
    return CartItemSnapshot(
      cartItemId: cartItemId,
      drugId: drugId,
      name: name,
      manufacturer: manufacturer,
      price: price,
      serialNumber: serialNumber,
      expiryDate: expiryDate,
      stock: stock,
      quantity: quantity ?? this.quantity,
      pharmacyId: pharmacyId,
      pharmacyName: pharmacyName,
      addedAt: addedAt,
      cartId: cartId,
      prepaymentPercent: prepaymentPercent,
      buyerType: buyerType,
      contractId: contractId,
      marginId: marginId,
      paymentVariantId: paymentVariantId,
      marginPercent: marginPercent,
      imageUrl: imageUrl,
      plannedVisitId: plannedVisitId,
      currentStockId: currentStockId,
      bindingDrugId: bindingDrugId,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      if (cartItemId != null) 'cart_item_id': cartItemId,
      'drug_id': drugId,
      'name': name,
      'manufacturer': manufacturer,
      'price': price,
      'serial_number': serialNumber,
      'expiry_date': expiryDate,
      'stock': stock,
      'quantity': quantity,
      'pharmacy_id': pharmacyId,
      'pharmacy_name': pharmacyName,
      'added_at': addedAt,
      if (cartId != null) 'cart_id': cartId,
      if (prepaymentPercent != null) 'prepayment_percent': prepaymentPercent,
      if (buyerType != null) 'buyer_type': buyerType,
      if (contractId != null) 'contract_id': contractId,
      if (marginId != null) 'margin_id': marginId,
      if (paymentVariantId != null) 'payment_variant_id': paymentVariantId,
      if (marginPercent != null) 'margin_percent': marginPercent,
      if (imageUrl != null) 'image_url': imageUrl,
      if (plannedVisitId != null) 'planned_visit_id': plannedVisitId,
      if (currentStockId != null) 'current_stock_id': currentStockId,
      if (bindingDrugId != null) 'binding_drug_id': bindingDrugId,
    };
  }

  factory CartItemSnapshot.fromJson(Map<String, dynamic> json) {
    final isWholesaler = _toBool(json['is_wholesaler']);
    return CartItemSnapshot(
      cartItemId: _toInt(json['cart_item_id']),
      drugId: json['drug_id'] as int,
      name: json['name'] as String,
      manufacturer: json['manufacturer'] as String,
      price: (json['price'] as num).toDouble(),
      serialNumber: json['serial_number'] as String?,
      expiryDate: json['expiry_date'] as String?,
      stock: json['stock'] as int?,
      quantity: json['quantity'] as int? ?? 1,
      pharmacyId: json['pharmacy_id'] as int?,
      pharmacyName: json['pharmacy_name'] as String?,
      addedAt: json['added_at'] as String?,
      cartId: json['cart_id'] as int?,
      prepaymentPercent:
          _toInt(json['prepayment_percent']) ?? _toInt(json['prepayment']),
      buyerType:
          _toInt(json['buyer_type']) ??
          (isWholesaler == null ? null : (isWholesaler ? 1 : 0)),
      contractId: _toInt(json['contract_id']),
      marginId: _toInt(json['margin_id']),
      paymentVariantId: _toInt(json['payment_variant_id']),
      marginPercent: _toInt(json['margin_percent']),
      currentStockId: json['current_stock_id'] as int?,
      bindingDrugId: json['binding_drug_id'] as int?,
      imageUrl: json['image_url'] as String?,
      plannedVisitId: _toInt(json['planned_visit_id']),
    );
  }

  factory CartItemSnapshot.fromDrug(
    Drug drug, {
    int quantity = 1,
    int? pharmacyId,
    String? pharmacyName,
    String? addedAt,
    int? cartId,
    int? prepaymentPercent,
    int? buyerType,
    int? contractId,
    int? marginId,
    int? paymentVariantId,
    int? marginPercent,
    int? plannedVisitId,
  }) {
    return CartItemSnapshot(
      drugId: drug.id,
      name: drug.name,
      manufacturer: drug.manufacturer,
      price: drug.price,
      serialNumber: drug.serialNumber,
      expiryDate: drug.expiryDate,
      stock: drug.stock,
      quantity: quantity,
      pharmacyId: pharmacyId,
      pharmacyName: pharmacyName,
      addedAt: addedAt,
      cartId: cartId,
      prepaymentPercent: prepaymentPercent,
      buyerType: buyerType,
      contractId: contractId,
      marginId: marginId,
      paymentVariantId: paymentVariantId,
      marginPercent: marginPercent,
      imageUrl: drug.imageUrl,
      plannedVisitId: plannedVisitId,
      currentStockId: drug.currentStockId,
      bindingDrugId: drug.bindingDrugId,
    );
  }

  static int? _toInt(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value.toString());
  }

  static bool? _toBool(dynamic value) {
    if (value == null) return null;
    if (value is bool) return value;
    if (value is num) return value != 0;
    final s = value.toString().toLowerCase();
    if (s == 'true' || s == '1') return true;
    if (s == 'false' || s == '0') return false;
    return null;
  }
}

class AppCollectionsState {
  final Set<int> favoritePharmacyIds;
  final List<CartItemSnapshot> cartItems;
  final bool isReady;

  /// Server-side cart ID (from GET /api/Cart response). Used to delete the
  /// server cart when the user submits or clears the order.
  final int? serverCartId;

  const AppCollectionsState({
    this.favoritePharmacyIds = const {},
    this.cartItems = const [],
    this.isReady = false,
    this.serverCartId,
  });

  int get cartCount => cartItems.fold(0, (sum, item) => sum + item.quantity);
  double get cartTotal => cartItems.fold(0, (sum, item) => sum + item.total);

  AppCollectionsState copyWith({
    Set<int>? favoritePharmacyIds,
    List<CartItemSnapshot>? cartItems,
    bool? isReady,
    int? serverCartId,
    bool clearServerCartId = false,
  }) {
    return AppCollectionsState(
      favoritePharmacyIds: favoritePharmacyIds ?? this.favoritePharmacyIds,
      cartItems: cartItems ?? this.cartItems,
      isReady: isReady ?? this.isReady,
      serverCartId: clearServerCartId
          ? null
          : (serverCartId ?? this.serverCartId),
    );
  }
}

class AppCollectionsNotifier extends StateNotifier<AppCollectionsState> {
  final Ref _ref;
  final FavoritesRepository _favorites;
  final CartRepository _cart;
  late final ToggleFavoritePharmacy _toggleFavorite = ToggleFavoritePharmacy(
    _favorites,
  );

  AppCollectionsNotifier(this._ref, this._favorites, this._cart)
    : super(const AppCollectionsState()) {
    _load();
  }

  Future<void> _load() async {
    final favoritePharmacyIds = _favorites.readLocal();

    final storedCartItems = _cart.readLocalItems();
    final cartItems = storedCartItems
        .map((item) => CartItemSnapshot.fromJson(item.toMap()))
        .toList(growable: false);
    final visibleCartItems = retainCartDraftsForDisplay(cartItems);

    state = state.copyWith(
      favoritePharmacyIds: favoritePharmacyIds,
      cartItems: visibleCartItems,
      isReady: true,
    );

    try {
      final remoteIds = await _favorites.getRemoteFavoriteOrgIds();
      await _favorites.clearOrgFavoritesLocal();
      for (final id in remoteIds) {
        await _favorites.setOrgFavoriteLocal(id, true);
      }
      state = state.copyWith(favoritePharmacyIds: remoteIds);
      await _persistFavorites(remoteIds);
    } catch (_) {
      // Keep local favorites when API is unavailable.
    }

    // A successful server response is authoritative for server-backed drafts,
    // including an empty response. Keep only local-only drafts that have not
    // received server identifiers yet.
    try {
      final serverItems = await _cart.getServerCart();
      final merged = mergeServerCartSnapshot(cartItems, serverItems);
      state = state.copyWith(
        cartItems: merged.items,
        serverCartId: merged.serverCartId,
        clearServerCartId: merged.serverCartId == null,
      );
      await _persistCart(merged.items);
    } catch (_) {
      // Keep local cart when API is unavailable (offline mode).
    }
  }

  Future<void> _persistFavorites(Set<int> ids) => _favorites.persist(ids);

  Future<void> _persistCart(List<CartItemSnapshot> items) =>
      _cart.persistLocalItems(
        items
            .map((item) => CartServerItem.fromMap(item.toJson()))
            .toList(growable: false),
      );

  Future<bool?> toggleFavoritePharmacy(int pharmacyId) async {
    final next = {...state.favoritePharmacyIds};
    final had = next.contains(pharmacyId);
    if (had) {
      next.remove(pharmacyId);
    } else {
      next.add(pharmacyId);
    }
    state = state.copyWith(favoritePharmacyIds: next);
    await _persistFavorites(next);

    try {
      final result = await _toggleFavorite(
        pharmacyId: pharmacyId,
        currentlyFavorite: had,
        isOffline: _ref.read(isOfflineProvider),
      );
      if (result.isFavorite != !had) {
        state = state.copyWith(
          favoritePharmacyIds: {...state.favoritePharmacyIds}
            ..remove(pharmacyId),
        );
        if (had) {
          state = state.copyWith(
            favoritePharmacyIds: {...state.favoritePharmacyIds, pharmacyId},
          );
        }
        await _persistFavorites(state.favoritePharmacyIds);
        return null;
      }
      if (result.queued) {
        pulseOfflineBanner(_ref);
      }
    } catch (error, stackTrace) {
      debugPrint('Favorite mutation failed: $error\n$stackTrace');
      final restored = {...state.favoritePharmacyIds};
      if (had) {
        restored.add(pharmacyId);
      } else {
        restored.remove(pharmacyId);
      }
      state = state.copyWith(favoritePharmacyIds: restored);
      await _persistFavorites(restored);
      return null;
    }
    return !had;
  }

  Future<void> addToCart(
    Drug drug, {
    int quantity = 1,
    int? pharmacyId,
    String? pharmacyName,
    int? prepaymentPercent,
    int? buyerType,
    int? contractId,
    int? marginId,
    int? paymentVariantId,
    int? marginPercent,
    int? plannedVisitId,
  }) async {
    final items = [...state.cartItems];
    final index = items.indexWhere(
      (item) =>
          item.drugId == drug.id &&
          item.currentStockId == drug.currentStockId &&
          item.pharmacyId == pharmacyId &&
          (item.prepaymentPercent ?? 100) == (prepaymentPercent ?? 100) &&
          (item.buyerType ?? 0) == (buyerType ?? 0) &&
          item.contractId == contractId &&
          item.marginId == marginId &&
          item.paymentVariantId == paymentVariantId &&
          item.marginPercent == marginPercent &&
          item.plannedVisitId == plannedVisitId,
    );
    if (index == -1) {
      items.add(
        CartItemSnapshot.fromDrug(
          drug,
          quantity: quantity,
          pharmacyId: pharmacyId,
          pharmacyName: pharmacyName,
          addedAt: DateTime.now().toIso8601String(),
          prepaymentPercent: prepaymentPercent,
          buyerType: buyerType,
          contractId: contractId,
          marginId: marginId,
          paymentVariantId: paymentVariantId,
          marginPercent: marginPercent,
          plannedVisitId: plannedVisitId,
        ),
      );
    } else {
      final current = items[index];
      items[index] = current.copyWith(quantity: current.quantity + quantity);
    }
    state = state.copyWith(cartItems: items);
    await _persistCart(items);
    if (_ref.read(isOfflineProvider)) {
      pulseOfflineBanner(_ref);
    }
  }

  Future<void> saveServerCart(CartServerDraft draft) =>
      _cart.saveServerCart(draft);

  Future<void> updateCartQuantity(
    int drugId,
    int quantity, {
    int? pharmacyId,
    int? cartId,
    int? currentStockId,
    int? prepaymentPercent,
    int? buyerType,
    int? contractId,
    int? plannedVisitId,
  }) async {
    final items = [...state.cartItems];
    final index = items.indexWhere((item) {
      if (item.drugId != drugId) return false;
      if (currentStockId != null && item.currentStockId != currentStockId) {
        return false;
      }
      if (cartId != null && item.cartId != cartId) return false;
      if (pharmacyId != null && item.pharmacyId != pharmacyId) return false;
      if (prepaymentPercent != null) {
        if ((item.prepaymentPercent ?? 100) != prepaymentPercent) return false;
      }
      if (buyerType != null && (item.buyerType ?? 0) != buyerType) {
        return false;
      }
      if (contractId != null && item.contractId != contractId) return false;
      if (item.plannedVisitId != plannedVisitId) return false;
      return true;
    });
    if (index == -1) return;
    final removedItem = quantity <= 0 ? items[index] : null;
    final cartItemId = removedItem?.cartItemId;
    if (quantity <= 0) {
      items.removeAt(index);
    } else {
      items[index] = items[index].copyWith(quantity: quantity);
    }
    state = state.copyWith(cartItems: items);
    await _persistCart(items);
    if (_ref.read(isOfflineProvider)) {
      pulseOfflineBanner(_ref);
    } else if (cartItemId != null) {
      try {
        await _cart.deleteServerCartItem(cartItemId);
      } catch (error) {
        logSwallowed(error, 'AppCollectionsNotifier.deleteServerCartItem');
        final restoredItems = [...state.cartItems]..insert(index, removedItem!);
        state = state.copyWith(cartItems: restoredItems);
        await _persistCart(restoredItems);
      }
    }
  }

  Future<void> clearCartGroup({
    int? pharmacyId,
    String? pharmacyName,
    int? cartId,
    int? prepaymentPercent,
    int? buyerType,
    int? contractId,
    int? plannedVisitId,
  }) async {
    final items = [...state.cartItems];
    final removedCartIds = <int>{};
    items.removeWhere((item) {
      var matches = cartId != null
          ? item.cartId == cartId
          : pharmacyId != null
          ? item.pharmacyId == pharmacyId
          : item.pharmacyName == pharmacyName;
      if (matches && prepaymentPercent != null) {
        matches = (item.prepaymentPercent ?? 100) == prepaymentPercent;
      }
      if (matches && buyerType != null) {
        matches = (item.buyerType ?? 0) == buyerType;
      }
      if (matches && contractId != null) {
        matches = item.contractId == contractId;
      }
      if (matches) {
        matches = item.plannedVisitId == plannedVisitId;
      }
      if (matches && item.cartId != null) {
        removedCartIds.add(item.cartId!);
      }
      return matches;
    });
    state = state.copyWith(cartItems: items);
    await _persistCart(items);
    if (_ref.read(isOfflineProvider)) {
      pulseOfflineBanner(_ref);
    }
    for (final id in removedCartIds) {
      try {
        await _cart.clearServerCart(id);
      } catch (error) {
        logSwallowed(error, 'AppCollectionsNotifier.removeExpiredCart');
      }
    }
  }

  Future<void> clearCart() async {
    final cartIds = {
      if (state.serverCartId != null) state.serverCartId!,
      ...state.cartItems.map((e) => e.cartId).whereType<int>(),
    };
    state = state.copyWith(cartItems: const [], clearServerCartId: true);
    await _persistCart(const []);
    if (_ref.read(isOfflineProvider)) {
      pulseOfflineBanner(_ref);
    }
    for (final cartId in cartIds) {
      try {
        await _cart.clearServerCart(cartId);
      } catch (_) {
        // Best-effort: server cart deletion failures are non-blocking.
      }
    }
  }

  Future<void> clearExpiredCartItems() async {
    // Web keeps expired drafts visible with an "Expired" label. Keep this
    // method as a no-op for existing callers; expiry is presentation only.
  }
}

bool isCartItemExpired(String? addedAt, {DateTime? now}) {
  if (addedAt == null || addedAt.isEmpty) return false;
  final created = DateTime.tryParse(addedAt);
  if (created == null) return false;
  return !created.add(const Duration(hours: 12)).isAfter(now ?? DateTime.now());
}

bool isCartItemNearExpiry(String? addedAt, {DateTime? now}) {
  if (isCartItemExpired(addedAt, now: now)) return false;
  final created = DateTime.tryParse(addedAt ?? '');
  if (created == null) return false;
  final remaining = created
      .add(const Duration(hours: 12))
      .difference(now ?? DateTime.now());
  return remaining <= const Duration(hours: 3);
}

String? cartStockWarningKey(int? available, int quantity) {
  if (available == null || available >= quantity) return null;
  return available <= 0 ? 'cartStockEmpty' : 'cartStockInsufficient';
}

@visibleForTesting
List<CartItemSnapshot> retainCartDraftsForDisplay(
  List<CartItemSnapshot> items,
) => items;

@visibleForTesting
CartSnapshotMerge mergeServerCartSnapshot(
  List<CartItemSnapshot> localItems,
  List<CartServerItem> serverItems,
) {
  final consumedLocalIndexes = <int>{};
  final merged = <CartItemSnapshot>[];
  for (final serverItem in serverItems) {
    var localIndex = -1;
    final sameProductIndexes = <int>[];
    for (var i = 0; i < localItems.length; i++) {
      if (consumedLocalIndexes.contains(i)) continue;
      final local = localItems[i];
      if (serverItem.cartItemId != null &&
          local.cartItemId == serverItem.cartItemId) {
        localIndex = i;
        break;
      }
      final sameProduct =
          local.pharmacyId == serverItem.pharmacyId &&
          ((local.currentStockId != null && serverItem.currentStockId != null)
              ? local.currentStockId == serverItem.currentStockId
              : local.drugId == serverItem.drugId);
      final canFallbackMatch =
          serverItem.cartItemId == null || local.cartItemId == null;
      final compatibleTerms =
          _sameKnownValue(
            local.prepaymentPercent,
            serverItem.prepaymentPercent,
          ) &&
          _sameKnownValue(local.buyerType, serverItem.buyerType) &&
          _sameKnownValue(local.contractId, serverItem.contractId) &&
          _sameKnownValue(local.marginId, serverItem.marginId) &&
          _sameKnownValue(
            local.paymentVariantId,
            serverItem.paymentVariantId,
          ) &&
          _sameKnownValue(local.marginPercent, serverItem.marginPercent);
      if (sameProduct && canFallbackMatch && compatibleTerms) {
        sameProductIndexes.add(i);
      }
    }
    // A product-only match is safe only when it identifies one local row.
    // Separate drafts can contain the same product with different terms.
    if (localIndex < 0 && sameProductIndexes.length == 1) {
      localIndex = sameProductIndexes.single;
    }
    final localMatch = localIndex < 0 ? null : localItems[localIndex];
    if (localIndex >= 0) consumedLocalIndexes.add(localIndex);
    final mapped = CartItemSnapshot.fromJson(serverItem.toMap());
    merged.add(
      localMatch == null
          ? mapped
          : CartItemSnapshot(
              cartItemId: mapped.cartItemId,
              drugId: mapped.drugId,
              name: mapped.name,
              manufacturer: mapped.manufacturer,
              price: mapped.price,
              serialNumber: mapped.serialNumber,
              expiryDate: mapped.expiryDate,
              stock: mapped.stock,
              quantity: mapped.quantity,
              pharmacyId: mapped.pharmacyId,
              pharmacyName: mapped.pharmacyName,
              addedAt: mapped.addedAt,
              cartId: mapped.cartId,
              prepaymentPercent:
                  mapped.prepaymentPercent ?? localMatch.prepaymentPercent,
              buyerType: mapped.buyerType ?? localMatch.buyerType,
              contractId: mapped.contractId ?? localMatch.contractId,
              marginId: mapped.marginId ?? localMatch.marginId,
              paymentVariantId:
                  mapped.paymentVariantId ?? localMatch.paymentVariantId,
              marginPercent: mapped.marginPercent ?? localMatch.marginPercent,
              imageUrl: mapped.imageUrl ?? localMatch.imageUrl,
              plannedVisitId: localMatch.plannedVisitId,
              currentStockId: mapped.currentStockId,
              bindingDrugId: mapped.bindingDrugId,
            ),
    );
  }

  for (var i = 0; i < localItems.length; i++) {
    final local = localItems[i];
    if (consumedLocalIndexes.contains(i)) continue;
    if (local.cartItemId == null && local.cartId == null) merged.add(local);
  }
  return CartSnapshotMerge(
    items: List.unmodifiable(merged),
    serverCartId: serverItems.firstOrNull?.cartId,
  );
}

bool _sameKnownValue(int? localValue, int? serverValue) =>
    localValue == null || serverValue == null || localValue == serverValue;

class CartSnapshotMerge {
  final List<CartItemSnapshot> items;
  final int? serverCartId;

  const CartSnapshotMerge({required this.items, required this.serverCartId});
}

final appCollectionsProvider =
    StateNotifierProvider<AppCollectionsNotifier, AppCollectionsState>((ref) {
      return AppCollectionsNotifier(
        ref,
        ref.watch(favoritesRepositoryProvider),
        ref.watch(cartRepositoryProvider),
      );
    });
