import '../entities/cart_server_item.dart';

abstract interface class CartRepository {
  List<CartServerItem> readLocalItems();

  Future<void> persistLocalItems(List<CartServerItem> items);

  Future<List<CartServerItem>> getServerCart();

  Future<void> saveServerCart(CartServerDraft draft);

  Future<void> clearServerCart(int cartId);

  Future<void> deleteServerCartItem(int cartItemId);
}
