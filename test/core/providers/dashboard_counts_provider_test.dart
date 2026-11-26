import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/providers/dashboard_counts_provider.dart';

void main() {
  test('counts pharmacy circles with pharmacy visits, not LPU visits', () {
    final counts = countLocalVisitCategories([
      {'visit_type': 'lpu'},
      {'visit_type': 'circle'},
      {'visit_type': 'pharmacy'},
      {'visit_type': 'order'},
      {'visit_type': ''},
    ]);

    expect(counts.lpu, 1);
    expect(counts.pharmacy, 3);
  });

  group('parseDailySalesTotal', () {
    test('reads the daily total returned by the API', () {
      expect(parseDailySalesTotal({'total_orders_sum': 235200}), 235200.0);
    });

    test('accepts a numeric string from cached JSON', () {
      expect(parseDailySalesTotal({'total_orders_sum': '235200.5'}), 235200.5);
    });

    test('returns null when the daily total is unavailable', () {
      expect(parseDailySalesTotal({'total': 2}), isNull);
    });
  });
}
