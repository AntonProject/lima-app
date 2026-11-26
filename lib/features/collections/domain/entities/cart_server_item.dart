class CartServerItem {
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
  final int? currentStockId;
  final int? bindingDrugId;
  final String? imageUrl;
  final int? plannedVisitId;

  const CartServerItem({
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
    this.currentStockId,
    this.bindingDrugId,
    this.imageUrl,
    this.plannedVisitId,
  });

  factory CartServerItem.fromMap(Map<String, dynamic> json) {
    final isWholesaler = _toBool(json['is_wholesaler']);
    return CartServerItem(
      cartItemId: _toInt(json['cart_item_id'] ?? json['id']),
      drugId: _toInt(json['drug_id']) ?? 0,
      name: json['name']?.toString() ?? '',
      manufacturer: json['manufacturer']?.toString() ?? '',
      price: _toDouble(json['price']),
      serialNumber: json['serial_number']?.toString(),
      expiryDate: json['expiry_date']?.toString(),
      stock: _toInt(json['stock']),
      quantity: _toInt(json['quantity']) ?? 1,
      pharmacyId: _toInt(json['pharmacy_id']),
      pharmacyName: json['pharmacy_name']?.toString(),
      addedAt: json['added_at']?.toString(),
      cartId: _toInt(json['cart_id']),
      prepaymentPercent:
          _toInt(json['prepayment_percent']) ?? _toInt(json['prepayment']),
      buyerType:
          _toInt(json['buyer_type']) ??
          (isWholesaler == null ? null : (isWholesaler ? 1 : 0)),
      contractId: _toInt(json['contract_id']),
      marginId: _toInt(json['margin_id']),
      paymentVariantId: _toInt(json['payment_variant_id']),
      marginPercent: _toInt(json['margin_percent']),
      currentStockId: _toInt(json['current_stock_id']),
      bindingDrugId: _toInt(json['binding_drug_id']),
      imageUrl: json['image_url']?.toString(),
      plannedVisitId: _toInt(json['planned_visit_id']),
    );
  }

  Map<String, dynamic> toMap() => {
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
    if (currentStockId != null) 'current_stock_id': currentStockId,
    if (bindingDrugId != null) 'binding_drug_id': bindingDrugId,
    if (imageUrl != null) 'image_url': imageUrl,
    if (plannedVisitId != null) 'planned_visit_id': plannedVisitId,
  };

  static int? _toInt(Object? value) {
    if (value is num) return value.toInt();
    return int.tryParse('$value');
  }

  static double _toDouble(Object? value) {
    if (value is num) return value.toDouble();
    return double.tryParse('$value') ?? 0;
  }

  static bool? _toBool(Object? value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value == null) return null;
    final normalized = value.toString().toLowerCase();
    if (normalized == 'true' || normalized == '1') return true;
    if (normalized == 'false' || normalized == '0') return false;
    return null;
  }
}

class CartServerDraftLine {
  final int currentStockId;
  final int amount;
  final double salePrice;

  const CartServerDraftLine({
    required this.currentStockId,
    required this.amount,
    required this.salePrice,
  });

  Map<String, dynamic> toMap() => {
    'amount': amount,
    'current_stock_id': currentStockId,
    'sale_price': salePrice,
  };
}

class CartServerDraft {
  final int organizationId;
  final int? marginId;
  final int? paymentVariantId;
  final int? contractId;
  final List<CartServerDraftLine> items;

  const CartServerDraft({
    required this.organizationId,
    this.marginId,
    this.paymentVariantId,
    this.contractId,
    required this.items,
  });

  Map<String, dynamic> toMap() => {
    'organization_id': organizationId,
    'margin_id': marginId,
    'payment_variant_id': paymentVariantId,
    'contract_id': contractId,
    'items': items.map((item) => item.toMap()).toList(growable: false),
  };
}
