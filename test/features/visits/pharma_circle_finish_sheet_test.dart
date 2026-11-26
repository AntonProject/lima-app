import 'package:flutter_test/flutter_test.dart';
import 'package:lima/features/visits/widgets/pharma_circle_finish_sheet.dart';

void main() {
  group('clampPharmaCircleParticipants', () {
    test('keeps values inside the supported range', () {
      expect(clampPharmaCircleParticipants(1), 1);
      expect(clampPharmaCircleParticipants(100), 100);
    });

    test('clamps values to the supported range', () {
      expect(clampPharmaCircleParticipants(0), 1);
      expect(clampPharmaCircleParticipants(101), 100);
    });
  });
}
