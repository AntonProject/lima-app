import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/services/material_cache_service.dart';
import 'package:lima/core/utils/material_extension.dart';

void main() {
  group('materialExtension', () {
    test('a video behind a uid download URL is cached as mp4, not pdf', () {
      expect(
        materialExtension(null, '/files/download/abc-123', 'video'),
        'mp4',
      );
      expect(
        MaterialCacheService.materialCacheFileName(
          7,
          '/files/download/abc-123',
          fileType: 'Видео',
        ),
        'material_7.mp4',
      );
    });

    test('the file name wins over the type and the URL', () {
      expect(
        materialExtension('Обучение.MOV', '/files/download/x', 'video'),
        'mov',
      );
      expect(
        MaterialCacheService.materialCacheFileName(
          8,
          '/files/download/x',
          fileType: 'document',
          rawJson: '{"file_name":"Презентация.pptx"}',
        ),
        'material_8.pptx',
      );
    });

    test('a host name is not mistaken for an extension', () {
      expect(
        materialExtension(null, 'https://crm.lima.uz/files/download/x', ''),
        'bin',
      );
      expect(
        materialExtension(null, 'https://crm.lima.uz/files/a.pdf?t=1', ''),
        'pdf',
      );
    });

    test('extensionOfPath reads only the file part', () {
      expect(extensionOfPath('/tmp/materials/material_7.pdf'), 'pdf');
      expect(extensionOfPath('/tmp/v1.2/material_7'), isNull);
    });
  });
}
