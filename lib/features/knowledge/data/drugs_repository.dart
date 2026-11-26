import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/db/local_database.dart';
import '../../../core/models/models.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/remote_api_service.dart';
import '../../../core/services/material_cache_service.dart';
import '../domain/repositories/drug_catalogue_repository.dart';
import '../domain/repositories/knowledge_repository.dart';

/// Drug catalogue + materials. Owned by the knowledge feature, but visit
/// screens (orders, detailing, фармкружок) read the same local drug list
/// through this repository too.
class DrugsRepositoryImpl
    implements DrugCatalogueRepository, KnowledgeRepository {
  final LocalDatabase _db;
  final ApiClient _apiClient;
  final RemoteApiService _remoteApi;

  DrugsRepositoryImpl(this._db, this._apiClient, this._remoteApi);

  @override
  Stream<Set<String>> get changes => _db.changes;

  Future<List<Map<String, dynamic>>> getDrugs({
    String? query,
    bool onlyWithPositivePrice = true,
    bool onlyWithDocuments = false,
    bool onlyCatalogueBindings = false,
  }) => _db.getDrugs(
    query: query,
    onlyWithPositivePrice: onlyWithPositivePrice,
    onlyWithDocuments: onlyWithDocuments,
    onlyCatalogueBindings: onlyCatalogueBindings,
  );

  @override
  Future<List<Drug>> getOrderDrugs({
    int? organizationId,
    bool offline = false,
  }) async {
    if (!offline) {
      try {
        final loaded = await _remoteApi.getStockPriceListDrugs(
          organizationId: organizationId,
        );
        if (organizationId != null) {
          try {
            await cachePharmacyStock(organizationId, loaded);
          } catch (_) {
            // A local cache write failure must not hide a successful live list.
          }
        }
        return loaded;
      } catch (_) {
        // Keep the cached order catalogue available when the server cannot be
        // reached; online responses remain authoritative, including an empty one.
      }
    }
    if (organizationId != null) {
      final cached = await getCachedPharmacyStock(organizationId);
      if (cached.isNotEmpty) return cached;
    }
    final rows = await getDrugs();
    return rows.map(_mapOrderDrug).whereType<Drug>().toList(growable: false);
  }

  @override
  Future<List<Drug>> getCachedPharmacyStock(int organizationId) async {
    final rows = await _db.getPharmacyPriceLots(organizationId);
    return rows
        .map(
          (row) => _mapOrderDrug({
            ...row,
            'id': row['drug_id'],
            'current_stock_id': row['stock_id'],
          }),
        )
        .whereType<Drug>()
        .toList(growable: false);
  }

  @override
  Future<void> cachePharmacyStock(int organizationId, List<Drug> drugs) =>
      _db.replacePharmacyPriceLots(
        organizationId: organizationId,
        lots: drugs
            .map(
              (drug) => <String, dynamic>{
                'id': drug.id,
                'binding_drug_id': drug.bindingDrugId,
                'dictionary_drug_id': drug.dictionaryDrugId,
                'name': drug.name,
                'manufacturer': drug.manufacturer,
                'price': drug.price,
                'serial_number': drug.serialNumber,
                'expiry_date': drug.expiryDate,
                'main_stock': drug.mainStock,
                'stock': drug.stock,
                'remains_stock': drug.remainsStock,
                'current_stock_id': drug.currentStockId,
                'units_per_package': drug.unitsPerPackage,
                'has_list_price': drug.hasListPrice,
                'image_url': drug.imageUrl,
              },
            )
            .toList(growable: false),
      );

  @override
  Future<List<Drug>> getKnowledgeDrugs({
    String? query,
    bool onlyWithPositivePrice = true,
    bool onlyWithDocuments = false,
    bool onlyCatalogueBindings = false,
  }) async {
    final rows = await getDrugs(
      query: query,
      onlyWithPositivePrice: onlyWithPositivePrice,
      onlyWithDocuments: onlyWithDocuments,
      onlyCatalogueBindings: onlyCatalogueBindings,
    );
    return rows.map(_mapOrderDrug).whereType<Drug>().toList(growable: false);
  }

  @override
  Future<Drug?> getDrugModel(
    int drugId, {
    bool onlyWithPositivePrice = false,
  }) async {
    final drugs = await getKnowledgeDrugs(
      onlyWithPositivePrice: onlyWithPositivePrice,
    );
    for (final drug in drugs) {
      if (drug.id == drugId) return drug;
    }
    return null;
  }

  static Drug? _mapOrderDrug(Map<String, dynamic> row) {
    final id = _toInt(row['id']);
    if (id == null) return null;
    return Drug(
      id: id,
      name: row['name']?.toString() ?? '—',
      manufacturer: row['manufacturer']?.toString() ?? '',
      serialNumber: row['serial_number']?.toString(),
      expiryDate: row['expiry_date']?.toString(),
      price: _toDouble(row['price']),
      mainStock: _toInt(row['main_stock']),
      stock: _toInt(row['stock']),
      remainsStock: _toInt(row['remains_stock']),
      documentsCount: _toInt(row['documents_count']) ?? 0,
      currentStockId: _toInt(row['current_stock_id']),
      bindingDrugId: _toInt(row['binding_drug_id']),
      dictionaryDrugId: _toInt(row['dictionary_drug_id']),
      imageUrl: _localImagePath(row),
      cachedImagePath: row['image_cached_path']?.toString(),
      unitsPerPackage: _toInt(row['units_per_package']),
      hasListPrice: _toInt(row['has_list_price']) == 1,
    );
  }

  static int? _toInt(dynamic value) {
    if (value is num) return value.toInt();
    return int.tryParse('$value');
  }

  static double _toDouble(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse('$value') ?? 0;
  }

  static String? _localImagePath(Map<String, dynamic> row) {
    final cached = row['image_cached_path']?.toString().trim();
    if (cached != null && cached.isNotEmpty && File(cached).existsSync()) {
      return cached;
    }
    return row['image_url']?.toString();
  }

  static bool? _toBool(dynamic value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value == null) return null;
    final normalized = value.toString().toLowerCase();
    if (normalized == 'true' || normalized == '1') return true;
    if (normalized == 'false' || normalized == '0') return false;
    return null;
  }

  Future<List<Map<String, dynamic>>> getDrugMaterials(int drugId) =>
      _db.getDrugMaterials(drugId);

  @override
  Future<List<DrugMaterial>> getDrugMaterialModels(int drugId) async {
    final rows = await getDrugMaterials(drugId);
    return rows.map(_mapMaterial).toList(growable: false);
  }

  @override
  Future<void> updateMaterialCachedPath(int materialId, String localPath) =>
      _db.updateMaterialCachedPath(materialId, localPath);

  @override
  Future<void> clearMaterialsCache() async {
    final cacheService = MaterialCacheService(
      dio: _apiClient.dio,
      authToken: _apiClient.token,
    );
    await cacheService.clearCache(_db);
    await _db.clearCachedStats();
  }

  static DrugMaterial _mapMaterial(Map<String, dynamic> row) {
    String? fileName;
    String? fileUid;
    int? documentId = _toInt(row['document_id'] ?? row['remote_id']);
    String? documentTypeName = row['document_type_name']?.toString();
    final raw = row['raw_json'];
    if (raw is String && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          fileName ??= decoded['file_name']?.toString();
          fileUid ??= decoded['file_uid']?.toString();
          documentId ??= _toInt(
            decoded['id'] ?? decoded['document_id'] ?? decoded['remote_id'],
          );
          documentTypeName ??= decoded['document_type_name']?.toString();
        }
      } catch (_) {
        // Optional metadata must not hide an otherwise valid material.
      }
    }
    final downloadUrl = fileUid != null && fileUid.isNotEmpty
        ? '/files/download/${Uri.encodeComponent(fileUid)}'
        : null;
    return DrugMaterial(
      id: _toInt(row['id']) ?? 0,
      drugId: _toInt(row['drug_id']),
      documentId: documentId,
      title: row['title']?.toString() ?? '',
      description: row['description']?.toString(),
      fileType: row['file_type']?.toString() ?? '',
      documentTypeName: documentTypeName,
      // Old offline rows may still contain file_url. Prefer the UID kept in
      // raw_json, so the corrected download endpoint works before next sync.
      url: downloadUrl ?? row['local_path']?.toString() ?? '',
      fileName: fileName,
      cachedPath: row['cached_path']?.toString(),
      uploadedAt: row['uploaded_at']?.toString(),
      isMandatory: _toBool(row['is_mandatory']) ?? false,
    );
  }
}

final drugsRepositoryProvider = Provider<DrugsRepositoryImpl>((ref) {
  return DrugsRepositoryImpl(
    ref.watch(localDatabaseProvider),
    ref.watch(apiClientProvider),
    ref.watch(remoteApiServiceProvider),
  );
});

final drugCatalogueRepositoryProvider = Provider<DrugCatalogueRepository>(
  (ref) => ref.watch(drugsRepositoryProvider),
);
