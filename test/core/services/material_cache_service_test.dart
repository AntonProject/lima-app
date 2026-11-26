import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/db/local_database.dart';
import 'package:lima/core/network/api_client.dart';
import 'package:lima/core/network/remote_api_service.dart';
import 'package:lima/core/services/material_cache_service.dart';
import 'package:lima/features/knowledge/data/drugs_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _ImageAdapter implements HttpClientAdapter {
  final Uint8List bytes;
  int requests = 0;

  _ImageAdapter(this.bytes);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests++;
    return ResponseBody.fromBytes(
      bytes,
      200,
      headers: {
        Headers.contentTypeHeader: ['image/png'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late LocalDatabase db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = LocalDatabase();
    await db.initForTesting(inMemoryDatabasePath);
  });

  tearDown(() => db.db.close());

  test('downloads drug image once and serves the real file offline', () async {
    final cacheDirectory = await Directory.systemTemp.createTemp(
      'lima-drug-image-cache-',
    );
    addTearDown(() => cacheDirectory.delete(recursive: true));
    const imageBytes = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
    final adapter = _ImageAdapter(Uint8List.fromList(imageBytes));
    final dio = Dio(BaseOptions(baseUrl: 'https://lima.invalid/api'))
      ..httpClientAdapter = adapter;
    final cache = MaterialCacheService(
      dio: dio,
      cacheDirectoryProvider: () async => cacheDirectory,
    );
    await db.upsertDrugs([
      {
        'id': 41,
        'name': 'TESTIUS',
        'price': 100,
        'image_url': 'https://cdn.invalid/testius.png',
      },
    ]);

    expect(await cache.downloadPending(db), 1);
    final cachedPath =
        (await db.db.query(
              'drugs',
              columns: ['image_cached_path'],
              where: 'id = ?',
              whereArgs: [41],
            )).single['image_cached_path']!
            as String;
    final cachedFile = File(cachedPath);
    expect(await cachedFile.exists(), isTrue);
    expect(await cachedFile.readAsBytes(), imageBytes);

    final preferences = await SharedPreferences.getInstance();
    final api = ApiClient(preferences);
    final repository = DrugsRepositoryImpl(db, api, RemoteApiService(api));
    final offlineDrug = (await repository.getOrderDrugs(offline: true)).single;
    expect(offlineDrug.imageUrl, cachedPath);
    expect(offlineDrug.cachedImagePath, cachedPath);

    expect(await cache.downloadPending(db), 1);
    expect(adapter.requests, 1);

    await cachedFile.delete();
    final missingFileDrug = (await repository.getOrderDrugs(
      offline: true,
    )).single;
    expect(missingFileDrug.imageUrl, 'https://cdn.invalid/testius.png');
  });
}
