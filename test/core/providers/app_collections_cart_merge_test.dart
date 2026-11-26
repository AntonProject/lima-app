import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/providers/app_collections_provider.dart';
import 'package:lima/features/collections/domain/entities/cart_server_item.dart';

void main() {
  const localOnly = CartItemSnapshot(
    drugId: 7,
    name: 'Offline drug',
    manufacturer: 'Factory',
    price: 10,
    quantity: 2,
  );
  const serverBacked = CartItemSnapshot(
    cartItemId: 31,
    cartId: 12,
    drugId: 8,
    name: 'Removed remotely',
    manufacturer: 'Factory',
    price: 20,
    quantity: 1,
  );

  test('empty successful server cart removes stale remote rows only', () {
    final merged = mergeServerCartSnapshot(const [
      localOnly,
      serverBacked,
    ], const []);

    expect(merged.items, [localOnly]);
    expect(merged.serverCartId, isNull);
  });

  test(
    'server refresh retains unmatched local-only draft alongside server',
    () {
      final merged = mergeServerCartSnapshot(
        const [localOnly, serverBacked],
        const [
          CartServerItem(
            cartItemId: 55,
            cartId: 20,
            drugId: 9,
            name: 'Server drug',
            manufacturer: 'Factory',
            price: 30,
            quantity: 1,
          ),
        ],
      );

      expect(merged.items.map((item) => item.name), [
        'Server drug',
        'Offline drug',
      ]);
      expect(merged.serverCartId, 20);
    },
  );

  test('does not guess terms when local drafts share a product', () {
    const firstDraft = CartItemSnapshot(
      drugId: 10,
      name: 'Same drug',
      manufacturer: 'Factory',
      price: 30,
      quantity: 1,
      pharmacyId: 4,
      marginId: 11,
      prepaymentPercent: 0,
    );
    const secondDraft = CartItemSnapshot(
      drugId: 10,
      name: 'Same drug',
      manufacturer: 'Factory',
      price: 30,
      quantity: 1,
      pharmacyId: 4,
      marginId: 22,
      prepaymentPercent: 50,
    );
    final merged = mergeServerCartSnapshot(
      const [firstDraft, secondDraft],
      const [
        CartServerItem(
          drugId: 10,
          name: 'Same drug',
          manufacturer: 'Factory',
          price: 30,
          quantity: 1,
          pharmacyId: 4,
        ),
      ],
    );

    expect(merged.items.first.marginId, isNull);
    expect(merged.items.map((item) => item.marginId), [null, 11, 22]);
  });

  test('expired cart draft remains distinguishable and is not removed', () {
    final now = DateTime.utc(2026, 11, 25, 12);
    final expiredAt = now.subtract(const Duration(hours: 13)).toIso8601String();
    final activeAt = now.subtract(const Duration(hours: 11)).toIso8601String();
    final expiredDraft = CartItemSnapshot.fromJson({
      ...localOnly.toJson(),
      'added_at': expiredAt,
    });

    expect(isCartItemExpired(expiredAt, now: now), isTrue);
    expect(isCartItemExpired(activeAt, now: now), isFalse);
    expect(isCartItemNearExpiry(activeAt, now: now), isTrue);
    expect(isCartItemNearExpiry(expiredAt, now: now), isFalse);
    expect(isCartItemExpired(null, now: now), isFalse);
    expect(isCartItemExpired('invalid', now: now), isFalse);
    expect(retainCartDraftsForDisplay([expiredDraft]), [expiredDraft]);
  });

  test(
    'cart stock warning distinguishes empty, short, and sufficient stock',
    () {
      expect(cartStockWarningKey(0, 2), 'cartStockEmpty');
      expect(cartStockWarningKey(1, 2), 'cartStockInsufficient');
      expect(cartStockWarningKey(2, 2), isNull);
      expect(cartStockWarningKey(null, 2), isNull);
    },
  );
}
