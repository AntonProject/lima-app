import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:lima/core/db/local_database.dart';
import 'package:lima/core/utils/material_extension.dart';
import 'package:lima/core/utils/swallowed.dart';

/// Downloads drug material files to local storage so they are available offline.
/// Stores the local file path in `drug_materials.cached_path`.
class MaterialCacheService {
  final Dio _dio;
  final String? _authToken;
  final Future<Directory> Function()? _cacheDirectoryProvider;

  MaterialCacheService({
    required Dio dio,
    String? authToken,
    Future<Directory> Function()? cacheDirectoryProvider,
  }) : _dio = dio,
       _authToken = authToken,
       _cacheDirectoryProvider = cacheDirectoryProvider;

  /// Downloads all materials that don't yet have a cached local file.
  /// Safe to call multiple times — skips already-cached files.
  Future<int> downloadPending(LocalDatabase db) async {
    final pending = await db.getMaterialsToCache();
    final pendingImages = await db.getDrugImagesToCache();
    if (pending.isEmpty && pendingImages.isEmpty) return 0;

    final dir = await _cacheDir();
    var cachedCount = 0;

    for (final row in pending) {
      final id = row['id'] as int?;
      if (id == null) continue;
      final rawUrl = (row['local_path'] as String?) ?? '';
      if (rawUrl.isEmpty) continue;

      final fullUrl = rawUrl.startsWith('http')
          ? rawUrl
          : _resolveApiUrl(rawUrl);

      final fileName = materialCacheFileName(
        id,
        rawUrl,
        fileType: row['file_type']?.toString(),
        rawJson: row['raw_json']?.toString(),
      );
      final file = File('${dir.path}/$fileName');

      // Skip if already downloaded (e.g. cached_path was cleared but file exists)
      if (await file.exists()) {
        await db.updateMaterialCachedPath(id, file.path);
        cachedCount++;
        continue;
      }

      try {
        await _dio.download(
          fullUrl,
          file.path,
          options: Options(
            headers: _authToken != null
                ? {'Authorization': 'Bearer $_authToken'}
                : {},
            receiveTimeout: const Duration(seconds: 60),
          ),
        );
        await db.updateMaterialCachedPath(id, file.path);
        cachedCount++;
      } catch (_) {
        // Non-fatal: file stays un-cached, will retry next sync
        if (await file.exists()) {
          try {
            await file.delete();
          } catch (error) {
            logSwallowed(error, 'MaterialCacheService.deletePartialFile');
          }
        }
      }
    }
    for (final row in pendingImages) {
      final id = row['id'] as int?;
      final rawUrl = row['image_url']?.toString().trim() ?? '';
      if (id == null || rawUrl.isEmpty) continue;
      final cachedPath = row['image_cached_path']?.toString().trim();
      if (cachedPath != null &&
          cachedPath.isNotEmpty &&
          await File(cachedPath).exists()) {
        cachedCount++;
        continue;
      }
      final fullUrl = rawUrl.startsWith('http')
          ? rawUrl
          : _resolveApiUrl(rawUrl);
      final file = File('${dir.path}/drug_image_$id${_imageExtension(rawUrl)}');
      if (await file.exists()) {
        await db.updateDrugImageCachedPath(id, file.path);
        cachedCount++;
        continue;
      }
      try {
        await _dio.download(
          fullUrl,
          file.path,
          options: Options(
            headers: _authToken != null
                ? {'Authorization': 'Bearer $_authToken'}
                : {},
            receiveTimeout: const Duration(seconds: 60),
          ),
        );
        await db.updateDrugImageCachedPath(id, file.path);
        cachedCount++;
      } catch (_) {
        if (await file.exists()) {
          try {
            await file.delete();
          } catch (error) {
            logSwallowed(error, 'MaterialCacheService.deletePartialImage');
          }
        }
      }
    }
    return cachedCount;
  }

  /// Deletes all cached material files and clears cached_path in DB.
  Future<void> clearCache(LocalDatabase db) async {
    final dir = await _cacheDir();
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
    await db.db.execute("UPDATE drug_materials SET cached_path = NULL");
    await db.db.execute("UPDATE drugs SET image_cached_path = NULL");
  }

  Future<Directory> _cacheDir() async {
    final provided = _cacheDirectoryProvider;
    if (provided != null) return provided();
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/materials');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// The extension decides how the file opens: a player refuses a video saved
  /// as `.pdf`. Download URLs like `/files/download/<uid>` carry none, so it
  /// comes from the material's file name or type.
  @visibleForTesting
  static String materialCacheFileName(
    int id,
    String url, {
    String? fileType,
    String? rawJson,
  }) {
    String? fileName;
    if (rawJson != null && rawJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawJson);
        if (decoded is Map) fileName = decoded['file_name']?.toString();
      } catch (_) {
        // Metadata is optional; the type and URL still give an extension.
      }
    }
    return 'material_$id.${materialExtension(fileName, url, fileType ?? '')}';
  }

  static String _imageExtension(String url) {
    final extension = url.split('?').first.split('.').last.toLowerCase();
    return RegExp(r'^[a-z0-9]{2,5}$').hasMatch(extension)
        ? '.$extension'
        : '.jpg';
  }

  String _resolveApiUrl(String rawPath) {
    final base = Uri.parse(_dio.options.baseUrl);
    final origin =
        '${base.scheme}://${base.host}${base.hasPort ? ':${base.port}' : ''}';
    if (rawPath.startsWith('/api/')) return '$origin$rawPath';
    if (rawPath.startsWith('/')) return '$origin/api$rawPath';
    return '$origin/api/$rawPath';
  }
}
