import 'package:flutter_test/flutter_test.dart';
import 'package:lima/features/visits/domain/use_cases/build_pharmacy_order_lines.dart';

void main() {
  const builder = BuildPharmacyOrderLines();

  test(
    'uses binding ID for booking and dictionary ID for price calculation',
    () {
      final result = builder([
        const PharmacyOrderLineInput(
          drugId: 2666,
          drugName: 'Тестовый препарат',
          quantity: 2,
          salePrice: 67200,
          incomeDetailingId: 2194,
          bindingDrugId: 4299,
          dictionaryDrugId: 2666,
        ),
      ]);

      expect(result.skippedInvalidItems, 0);
      expect(result.lines, hasLength(1));
      expect(result.lines.single.incomeDetailingId, 2194);
      expect(result.lines.single.drugId, 4299);
      expect(result.lines.single.dictionaryDrugId, 2666);
      expect(result.lines.single.salePriceWithoutNds, 60000);
      expect(result.lines.single.toApiMap(), {
        'income_detailing_id': 2194,
        'drug_id': 4299,
        'pricing_drug_id': 2666,
        'drug_name': 'Тестовый препарат',
        'package': 2,
        'quantity': 2,
        'sale_price': 67200,
        'sale_price_without_nds': 60000,
        'price': 67200,
        'serial_no': null,
        'expire_date': null,
      });
    },
  );

  test('does not require the material binding ID for an order line', () {
    final result = builder([
      const PharmacyOrderLineInput(
        drugId: 109,
        drugName: 'Тестовый препарат',
        quantity: 1,
        salePrice: 64400,
        incomeDetailingId: 2194,
      ),
    ]);

    expect(result.lines, hasLength(1));
    expect(result.lines.single.drugId, 109);
    expect(result.skippedInvalidItems, 0);
  });

  test('skips a line without stock binding and reports it', () {
    final result = builder([
      const PharmacyOrderLineInput(
        drugId: 109,
        drugName: 'Без остатка',
        quantity: 1,
        salePrice: 64400,
      ),
    ]);

    expect(result.lines, isEmpty);
    expect(result.skippedInvalidItems, 1);
  });

  test('does not create a line for a zero quantity', () {
    final result = builder([
      const PharmacyOrderLineInput(
        drugId: 109,
        drugName: 'Нулевое количество',
        quantity: 0,
        salePrice: 64400,
        incomeDetailingId: 2194,
      ),
    ]);

    expect(result.lines, isEmpty);
    expect(result.skippedInvalidItems, 0);
  });

  test('keeps the server markup on a priced line', () {
    const line = PharmacyOrderLine(
      incomeDetailingId: 1,
      drugId: 2,
      drugName: 'ЭССЕНИКС',
      quantity: 5,
      salePrice: 100,
      salePriceWithoutNds: 89.29,
    );

    final priced = line.copyWith(salePrice: 150528, marginPercent: 12);

    expect(priced.marginPercent, 12);
    expect(priced.toApiMap()['margin_percent'], 12);
    expect(line.toApiMap().containsKey('margin_percent'), isFalse);
  });
}
