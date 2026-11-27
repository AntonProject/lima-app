import 'dart:io';

import 'package:dio/dio.dart';
// iOS 26 simulators can fail while path_provider loads its Objective-C native
// asset. Material downloads only need a sandboxed temporary directory, which
// dart:io provides without a platform channel.

import '../../../core/models/models.dart';
import '../../../core/utils/material_extension.dart';
import '../../../core/network/api_client.dart';
import '../domain/services/material_access_service.dart';

class MaterialAccessServiceImpl implements MaterialAccessService {
  final ApiClient _api;

  const MaterialAccessServiceImpl(this._api);

  @override
  Future<String> ensureLocal(
    DrugMaterial material, {
    required String cacheName,
    bool forceRefresh = false,
  }) async {
    final rawPath = material.url;
    final extension = materialExtension(
      material.fileName,
      rawPath,
      material.fileType,
    );
    final cached = material.cachedPath ?? '';
    // Older offline caches saved every file as `.pdf`; a video under that
    // name never plays, so such a copy is downloaded again.
    final cachedMatches =
        extension == 'bin' || extensionOfPath(cached) == extension;
    if (!forceRefresh &&
        cached.isNotEmpty &&
        cachedMatches &&
        await _hasContent(File(cached))) {
      return cached;
    }

    if (rawPath.isEmpty) throw StateError('Material URL is empty');
    final directory = Directory.systemTemp;
    if (!await directory.exists()) await directory.create(recursive: true);
    final refreshSuffix = forceRefresh
        ? '_refresh_${DateTime.now().microsecondsSinceEpoch}'
        : '';
    final savePath = '${directory.path}/$cacheName$refreshSuffix.$extension';
    final target = File(savePath);
    if (!forceRefresh && await _hasContent(target)) return savePath;

    final partialPath = '$savePath.part';
    final partial = File(partialPath);
    if (await partial.exists()) await partial.delete();
    try {
      // Video files can take considerably longer than the 15-second timeout
      // used for ordinary API JSON requests.
      await _api.dio.download(
        _resolveUrl(rawPath),
        partialPath,
        options: Options(receiveTimeout: const Duration(minutes: 3)),
      );
      if (!await _hasContent(partial)) {
        throw StateError('Downloaded material is empty');
      }
      if (await target.exists()) await target.delete();
      await partial.rename(savePath);
    } catch (_) {
      if (await partial.exists()) await partial.delete();
      if (await target.exists() && !await _hasContent(target)) {
        await target.delete();
      }
      rethrow;
    }
    return savePath;
  }

  static Future<bool> _hasContent(File file) async {
    if (!await file.exists()) return false;
    return (await file.length()) > 0;
  }

  String _resolveUrl(String rawPath) {
    if (rawPath.startsWith('http')) return rawPath;
    final base = Uri.parse(_api.dio.options.baseUrl);
    final origin =
        '${base.scheme}://${base.host}${base.hasPort ? ':${base.port}' : ''}';
    if (rawPath.startsWith('/api/')) return '$origin$rawPath';
    if (rawPath.startsWith('/')) return '$origin/api$rawPath';
    return '$origin/api/$rawPath';
  }
}
