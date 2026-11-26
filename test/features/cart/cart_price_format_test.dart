import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/widgets/app_widgets.dart';

void main() {
  test('formats cart prices to the same two decimal places as the web', () {
    expect(formatUzsPrecise(933333.33), '933 333.33 UZS');
    expect(formatUzsPrecise(120000), '120 000.00 UZS');
  });
}
