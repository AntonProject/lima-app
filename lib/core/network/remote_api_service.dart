import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:flutter/foundation.dart';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lima/core/i18n/app_i18n.dart';
import 'package:lima/core/models/client_contract.dart';
import 'package:lima/core/models/models.dart';
import 'package:lima/core/models/local_visit.dart';
import 'package:lima/core/models/order_term_option.dart';
import 'package:lima/core/utils/swallowed.dart';
import 'api_client.dart';

final remoteApiServiceProvider = Provider<RemoteApiService>((ref) {
  return RemoteApiService(ref.watch(apiClientProvider));
});

class RemotePushException implements Exception {
  final String message;
  final Map<String, dynamic>? request;
  final Map<String, dynamic> response;

  const RemotePushException({
    required this.message,
    this.request,
    required this.response,
  });

  String get displayMessage {
    final data = response['data'];
    if (data is Map) {
      final serverMessage = data['message'];
      if (serverMessage is String && serverMessage.trim().isNotEmpty) {
        return serverMessage.trim();
      }
    }
    final responseMessage = response['message'];
    if (responseMessage is String && responseMessage.trim().isNotEmpty) {
      return responseMessage.trim();
    }
    return message;
  }

  int? get statusCode {
    final status = response['status'];
    if (status is int) return status;
    if (status is num) return status.toInt();
    if (status is String) return int.tryParse(status);
    return null;
  }

  bool get isValidationFailure {
    if (_responseExplicitlyRejects(response)) return true;
    final status = statusCode;
    return status == 400 || status == 404 || status == 422;
  }

  @override
  String toString() => displayMessage;
}

bool _responseExplicitlyRejects(dynamic value) {
  if (value is! Map) return false;
  for (final key in const ['ok', 'success', 'accepted', 'is_success']) {
    final status = value[key];
    if (status == false || status == 0) return true;
    if (status is String &&
        (status.trim().toLowerCase() == 'false' || status.trim() == '0')) {
      return true;
    }
  }
  final tag = value['tag']?.toString().trim().toUpperCase();
  if (tag == 'VALIDATION_ERROR') return true;
  for (final key in const ['data', 'result', 'response']) {
    if (_responseExplicitlyRejects(value[key])) return true;
  }
  return false;
}

bool isPermanentVisitPushFailure(Object error) {
  if (error is FormatException) return true;
  if (error is RemotePushException) return error.isValidationFailure;
  return false;
}

class NearbySearchDebugResult {
  final List<Map<String, dynamic>> organizations;
  final Map<String, dynamic> getResponse;
  final Map<String, dynamic> postResponse;

  const NearbySearchDebugResult({
    required this.organizations,
    required this.getResponse,
    required this.postResponse,
  });
}

class SearchOrganizationsDebugResult {
  final List<Map<String, dynamic>> organizations;
  final Map<String, dynamic> debug;

  const SearchOrganizationsDebugResult({
    required this.organizations,
    required this.debug,
  });
}

class RemoteApiService {
  final ApiClient _api;

  RemoteApiService(this._api);

  Future<String> authorize({
    required String login,
    required String password,
  }) async {
    final response = await _api.dio.post(
      '/api/Account/authorize',
      data: {'login': login, 'password': password},
    );

    final token = _extractToken(response.data);
    if (token == null || token.isEmpty) {
      throw const FormatException('Token not found in authorize response');
    }
    return token;
  }

  Future<Map<String, dynamic>> getCurrentUser() async {
    final response = await _api.dio.get('/api/Users/me');
    return _extractMap(response.data);
  }

  Future<Map<String, dynamic>> getDailyVisitStatistics() async {
    final response = await _api.dio.get('/api/Visits/statistics/daily');
    return _extractMap(response.data);
  }

  Future<Map<String, dynamic>> getMyPlan({required int year}) async {
    final response = await _api.dio.get(
      '/api/planning/my-plan',
      queryParameters: {'year': year},
    );
    dynamic data = response.data;
    if (data is String) {
      final trimmed = data.trim();
      if (trimmed.startsWith('<')) {
        throw const FormatException('Expected JSON but received HTML');
      }
      data = jsonDecode(trimmed);
    }
    return _extractMap(data);
  }

  Future<RemoteSeedBundle> fetchOfflineSeed({
    int? regionId,
    int? companyId,
    bool includeDoctors = true,
    void Function(String message, {int? current, int? total})? onProgress,
  }) async {
    onProgress?.call(AppI18n.tr('apiLoadingOrgs'));
    final orgsRaw = await _getList(
      '/api/dict/Organizations',
      queryParameters: {'_no_limit': true},
    );
    final orgs = orgsRaw
        .map(_mapOrg)
        .whereType<Map<String, dynamic>>()
        .toList();
    final orgIds = orgs
        .map((e) => (e['id'] as num?)?.toInt())
        .whereType<int>()
        .toSet();
    var doctorOrgLinks = <Map<String, dynamic>>[];
    var scopedDoctors = <Map<String, dynamic>>[];
    if (includeDoctors) {
      final relationRows = await getDoctorOrganisationRelations(syncId: 0);
      doctorOrgLinks = relationRows.where((row) {
        final orgId = (row['organisation_id'] as num?)?.toInt();
        return orgId != null && orgIds.contains(orgId);
      }).toList();
      final doctors = await getDoctorsDictionary(
        onPage: (currentPage, totalPages, loaded, totalCount) {
          final progressCurrent = totalCount == null ? currentPage : loaded;
          final progressTotal = totalCount ?? totalPages;
          final percent = _progressPercent(progressCurrent, progressTotal);
          onProgress?.call(
            percent == null
                ? AppI18n.tr('syncLoadingDoctors')
                : AppI18n.tr(
                    'syncLoadingDoctorsPct',
                    args: {'percent': '$percent'},
                  ),
            current: progressCurrent,
            total: progressTotal,
          );
        },
      );
      scopedDoctors = doctors;
    }

    onProgress?.call(AppI18n.tr('apiLoadingDrugs'));
    // Use the stock price-list endpoint so drugs have real price/stock data.
    final stockDrugs = await getStockPriceListDrugs();
    // Use the bulk Documents endpoint to get all materials + counts efficiently.
    final docsResult = await getDrugDocuments(companyId: companyId);

    final now = DateTime.now().toIso8601String();
    final stockDrugIds = <int>{};
    final drugs = stockDrugs.map((d) {
      stockDrugIds.add(d.id);
      return <String, dynamic>{
        'id': d.id,
        'name': d.name,
        'manufacturer': d.manufacturer,
        'price': d.price,
        'serial_number': d.serialNumber ?? '',
        'expiry_date': d.expiryDate ?? '',
        'main_stock': d.mainStock ?? d.stock ?? 0,
        'stock': d.stock ?? 0,
        'remains_stock': d.remainsStock ?? d.stock ?? 0,
        'current_stock_id': d.currentStockId,
        'binding_drug_id': d.bindingDrugId,
        'dictionary_drug_id': d.dictionaryDrugId,
        'image_url': d.imageUrl,
        'documents_count': docsResult.counts[d.id] ?? 0,
        'updated_at': now,
      };
    }).toList();
    for (final entry in docsResult.counts.entries) {
      if (stockDrugIds.contains(entry.key)) continue;
      drugs.add({
        'id': entry.key,
        'name':
            docsResult.drugNames[entry.key] ??
            AppI18n.tr('drugNumbered', args: {'n': '${entry.key}'}),
        'manufacturer': '',
        'price': 0,
        'serial_number': '',
        'expiry_date': '',
        'main_stock': 0,
        'stock': 0,
        'remains_stock': 0,
        'current_stock_id': null,
        'binding_drug_id': entry.key,
        'documents_count': entry.value,
        'updated_at': now,
      });
    }

    // ── Visit history (all types) ──────────────────────────────────────────
    final allVisitsRaw = <dynamic>[];
    for (final endpoint in [
      '/api/Visits/history',
      '/api/Visits/history/orders',
      '/api/Visits/history/remnant',
    ]) {
      try {
        allVisitsRaw.addAll(
          await _getList(endpoint, queryParameters: {'_no_limit': true}),
        );
      } catch (_) {
        try {
          allVisitsRaw.addAll(await _getList(endpoint));
        } catch (e) {
          logSwallowed(e, 'RemoteApi.fetchOfflineSeed');
        }
      }
    }
    final visits = allVisitsRaw
        .map(_mapVisit)
        .whereType<Map<String, dynamic>>()
        .toList();

    // ── Planned visits ─────────────────────────────────────────────────────
    final plannedVisits = <Map<String, dynamic>>[];
    try {
      final rawCurrent = await _getList(
        '/api/Visits/plans/current',
        queryParameters: {'date': DateTime.now().toIso8601String()},
      );
      for (final raw in rawCurrent) {
        final pv = mapPlannedVisitToLocal(raw);
        if (pv != null) plannedVisits.add(pv);
      }
    } catch (e) {
      logSwallowed(e, 'RemoteApi.fetchOfflineSeed');
    }
    try {
      final rawAll = await _getListAny(['/visits/plans', '/api/Visits/plans']);
      for (final raw in rawAll) {
        final pv = mapPlannedVisitToLocal(raw);
        if (pv != null) {
          final key = pv['remote_id'];
          if (key == null || !plannedVisits.any((e) => e['remote_id'] == key)) {
            plannedVisits.add(pv);
          }
        }
      }
    } catch (e) {
      logSwallowed(e, 'RemoteApi.fetchOfflineSeed');
    }

    // ── Favourite organisations ────────────────────────────────────────────
    final favOrgIds = <Map<String, dynamic>>[];
    try {
      final favOrgs = await getFavoriteOrganizations();
      for (final o in favOrgs) {
        final id = o['id'];
        if (id != null) favOrgIds.add({'id': id});
      }
    } catch (e) {
      logSwallowed(e, 'RemoteApi.fetchOfflineSeed');
    }

    // ── Managers ───────────────────────────────────────────────────────────
    final managersRaw = <Map<String, dynamic>>[];
    try {
      final options = await getManagers();
      for (final m in options) {
        managersRaw.add({
          'full_name': m.name,
          'role': m.role,
          'initials': m.initials,
          'raw_json': jsonEncode({'name': m.name, 'role': m.role}),
        });
      }
    } catch (e) {
      logSwallowed(e, 'RemoteApi.fetchOfflineSeed');
    }

    // ── Day types ──────────────────────────────────────────────────────────
    final dayTypesRaw = <Map<String, dynamic>>[];
    try {
      final dts = await getDayTypes();
      dayTypesRaw.addAll(
        dts.map(
          (e) => {
            'id': e['id'],
            'name': e['name'] ?? e['title'] ?? '${e['id']}',
            'raw_json': jsonEncode(e),
          },
        ),
      );
    } catch (e) {
      logSwallowed(e, 'RemoteApi.fetchOfflineSeed');
    }

    // ── Daily stats ────────────────────────────────────────────────────────
    Map<String, dynamic>? dailyStats;
    try {
      dailyStats = await getDailyVisitStatistics();
    } catch (e) {
      logSwallowed(e, 'RemoteApi.fetchOfflineSeed');
    }

    return RemoteSeedBundle(
      orgs: orgs,
      doctors: scopedDoctors,
      doctorOrgLinks: doctorOrgLinks,
      drugs: drugs,
      materials: docsResult.materials,
      visits: visits,
      plannedVisits: plannedVisits,
      favOrgIds: favOrgIds,
      managers: managersRaw,
      dayTypes: dayTypesRaw,
      dailyStats: dailyStats,
    );
  }

  /// Maps a raw planned-visit API object to a flat row for [planned_visits] table.
  static List<int> _plannedDoctorIds(Map<String, dynamic> plan) {
    final ids = <int>{};

    void addId(Object? value) {
      final id = _toInt(value);
      if (id != null && id > 0) ids.add(id);
    }

    final rawIds = plan['doctor_ids'] ?? plan['doctorIds'];
    if (rawIds is List) {
      for (final value in rawIds) {
        addId(value);
      }
    }
    addId(plan['doctor_id']);

    final doctors = plan['doctors'];
    if (doctors is List) {
      for (final doctor in doctors.whereType<Map>()) {
        addId(doctor['id'] ?? doctor['doctor_id']);
      }
    }

    final doctor = plan['doctor'];
    if (doctor is Map) addId(doctor['id'] ?? doctor['doctor_id']);

    return List<int>.unmodifiable(ids);
  }

  static String? _plannedDoctorNames(Map<String, dynamic> plan) {
    final names = <String>{};

    void addName(Object? value) {
      final name = _toString(value)?.trim();
      if (name != null && name.isNotEmpty) names.add(name);
    }

    final doctors = plan['doctors'];
    if (doctors is List) {
      for (final doctor in doctors.whereType<Map>()) {
        addName(doctor['doctor_name'] ?? doctor['full_name'] ?? doctor['name']);
      }
    }

    final doctor = plan['doctor'];
    if (doctor is Map) {
      addName(doctor['doctor_name'] ?? doctor['full_name'] ?? doctor['name']);
    }

    if (names.isEmpty) {
      addName(plan['doctor_name'] ?? plan['doctor_full_name']);
    }
    return names.isEmpty ? null : names.join(', ');
  }

  static Map<String, dynamic>? mapPlannedVisitToLocal(dynamic raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);
    final id = _toInt(m['id'] ?? m['visit_id']);

    // GET /api/visits/plans returns nested objects
    final orgObj = m['organization'] is Map
        ? Map<String, dynamic>.from(m['organization'] as Map)
        : const <String, dynamic>{};
    final medRepObj = m['medrep'] is Map
        ? Map<String, dynamic>.from(m['medrep'] as Map)
        : const <String, dynamic>{};

    final orgName = _toString(
      orgObj['organization_name'] ??
          orgObj['name'] ??
          m['organization_name'] ??
          m['organisation_name'] ??
          m['org_name'],
    );
    if (id == null || orgName == null || orgName.isEmpty) return null;

    final orgTypeId = _toInt(
      orgObj['type_id'] ?? m['organization_type_id'] ?? m['type_id'],
    );
    final orgTypeRaw = _toString(
      orgObj['organization_type'] ??
          orgObj['type'] ??
          m['organization_type'] ??
          m['org_type'],
    )?.toLowerCase();
    final orgType = (orgTypeId == 1 || orgTypeRaw == 'pharmacy')
        ? 'pharmacy'
        : 'lpu';

    // Doctors: nested array (GET) or flat field (older endpoints)
    final doctorIds = _plannedDoctorIds(m);
    final doctorNamesCsv = _plannedDoctorNames(m);

    final assignedBy =
        _toString(
          medRepObj['name'] ??
              m['medrep_name'] ??
              m['assigned_by'] ??
              m['manager_name'],
        ) ??
        '';

    final city = _toString(
      orgObj['region_name'] ?? orgObj['city'] ?? m['city'],
    );
    final district = _toString(
      orgObj['area_name'] ??
          orgObj['district'] ??
          m['district'] ??
          m['area'] ??
          m['area_name'],
    );

    final dateRaw = _toString(m['start_date'] ?? m['date'] ?? m['visit_date']);
    final date =
        (dateRaw != null ? DateTime.tryParse(dateRaw) : null) ?? DateTime.now();

    // visit_status: 1=planned, 2=completed; also support `complete` bool
    final visitStatus = _toInt(m['visit_status']);
    final isCompleted =
        _toBool(m['complete']) ??
        (visitStatus != null && visitStatus != 1 && visitStatus != 0);

    final visitFormatId = _toInt(
      m['visit_format'] ?? m['visit_format_id'] ?? m['format_id'],
    );

    return {
      'remote_id': id,
      'org_id': _toInt(
        orgObj['organization_id'] ??
            orgObj['id'] ??
            m['organization_id'] ??
            m['org_id'],
      ),
      'org_name': orgName,
      'org_type': orgType,
      'doctor_id': doctorIds.isEmpty ? null : doctorIds.first,
      'doctor_name': (doctorNamesCsv?.isEmpty ?? true) ? null : doctorNamesCsv,
      'assigned_by': assignedBy,
      'city': city,
      'district': district,
      'visit_date': date.toIso8601String(),
      'status': isCompleted ? 'completed' : 'planned',
      'comment': _toString(m['comment']),
      'raw_json': jsonEncode(m),
      'visit_format': _resolveServerVisitFormat(m, orgType, visitFormatId),
    };
  }

  static String? _resolveServerVisitFormat(
    Map<String, dynamic> m,
    String orgType, [
    int? preResolvedFmtId,
  ]) {
    final fmtName = _toString(
      m['visit_format_name'] ?? m['format_name'] ?? m['visit_type_name'],
    )?.toLowerCase();
    if (fmtName != null) {
      if (fmtName.contains('фармкруж') || fmtName.contains('pharm')) {
        return 'circle';
      }
      if (fmtName.contains('остат') || fmtName.contains('stock')) {
        return 'stock';
      }
      if (fmtName.contains('груп') || fmtName.contains('group')) return 'group';
      if (fmtName.contains('двойн') || fmtName.contains('double')) {
        return 'double';
      }
    }
    final fmtId =
        preResolvedFmtId ??
        _toInt(m['visit_format_id'] ?? m['format_id'] ?? m['visit_format']);
    if (fmtId != null) {
      if (fmtId == 1) return 'circle';
      if (fmtId == 2) return 'double';
      if (fmtId == 3) return 'group';
      if (fmtId == 4) return 'group_double';
    }
    return null;
  }

  Future<void> pushUnsyncedVisit(LocalVisit visit) async {
    await pushUnsyncedVisitDebug(visit);
  }

  Future<Map<String, dynamic>> pushUnsyncedVisitDebug(LocalVisit visit) async {
    if (visit.visitType == 'order') {
      final visitPayload = await _buildOrderVisitPayloadFromLocalVisit(visit);
      if (visitPayload == null) {
        throw const FormatException('В API нет ценовой матрицы для заказа');
      }
      return _postVisitAddDebug(visitPayload);
    }

    final extraPayload = _extractVisitPayloadFromRawJson(visit.rawJson);
    final doctorIds = extraPayload['doctor_ids'] is List
        ? (extraPayload['doctor_ids'] as List)
              .map(_toInt)
              .whereType<int>()
              .toList(growable: false)
        : const <int>[];

    // Group/double LPU visits store all selected doctors in raw_json. Allow
    // those arrays even when the legacy single-doctor column is empty.
    if (visit.visitType == 'lpu' &&
        visit.doctorId == null &&
        doctorIds.isEmpty) {
      throw const FormatException(
        'LPU visit requires doctor_id for remote sync',
      );
    }

    final body = <String, dynamic>{
      if (visit.remoteId != null) 'visit_id': visit.remoteId,
      'organization_id': visit.orgId,
      'doctor_ids': doctorIds.isNotEmpty
          ? doctorIds
          : (visit.doctorId == null ? <int>[] : <int>[visit.doctorId!]),
      'visit_type': _toVisitTypeCode(visit.visitType),
      'complete': visit.status == 'completed',
      'comment': visit.notes,
      'start_date': visit.createdAt.toIso8601String(),
      'end_date': visit.updatedAt.toIso8601String(),
      'is_planned': false,
    };
    if (extraPayload.isNotEmpty) {
      body.addAll(extraPayload);
    }
    return _postVisitAddDebug(body);
  }

  Future<Map<String, dynamic>> _postVisitAddDebug(
    Map<String, dynamic> body,
  ) async {
    final paths = ['/api/Visits/add', '/Visits/add', '/visits/add'];
    Object? lastError;
    Map<String, dynamic>? lastResponse;
    for (final path in paths) {
      try {
        final response = await _api.dio.post(path, data: body);
        if (_responseExplicitlyRejects(response.data)) {
          throw RemotePushException(
            message: 'Visit push was rejected by the server',
            request: body,
            response: {
              'path': path,
              'status': response.statusCode,
              'data': response.data,
            },
          );
        }
        return {
          'ok': true,
          'path': path,
          'status': response.statusCode,
          'request': body,
          'response': response.data,
        };
      } catch (e) {
        if (e is RemotePushException) rethrow;
        lastError = e;
        if (e is DioException) {
          lastResponse = {
            'path': path,
            'status': e.response?.statusCode,
            'data': e.response?.data,
            'message': e.message,
          };
        } else {
          lastResponse = {'path': path, 'error': '$e'};
        }
      }
    }
    if (lastError != null) {
      throw RemotePushException(
        message: 'Visit push failed',
        request: body,
        response:
            lastResponse ??
            {'error': '$lastError', 'message': 'Unknown visit push error'},
      );
    }
    return {'ok': false, 'request': body, 'error': 'Unknown visit push error'};
  }

  /// POST /api/visits/plans — schedule a planned visit.
  /// Returns the parsed response map (server should echo the new plan with id).
  Future<Map<String, dynamic>> pushPlannedVisit({
    required int organizationId,
    required List<int> doctorIds,
    required int? visitFormatId,
    required DateTime startDate,
    DateTime? endDate,
    String? comment,
  }) async {
    final body = <String, dynamic>{
      'start_date': _ymd(startDate),
      'end_date': _ymd(endDate ?? startDate),
      'organization_id': organizationId,
      'doctor_ids': doctorIds,
      'visit_format_id': visitFormatId,
      'comment': comment ?? '',
    };
    const path = '/api/visits/plans';
    if (kDebugMode) {
      debugPrint('[PLAN PUSH] POST $path body=${jsonEncode(body)}');
    }
    try {
      final response = await _api.dio.post(path, data: body);
      if (kDebugMode) {
        debugPrint(
          '[PLAN PUSH] ← ${response.statusCode} ${jsonEncode(response.data)}',
        );
      }
      return {
        'ok': true,
        'path': path,
        'status': response.statusCode,
        'request': body,
        'response': response.data,
      };
    } catch (e) {
      Map<String, dynamic> errResponse;
      if (e is DioException) {
        errResponse = {
          'path': path,
          'status': e.response?.statusCode,
          'data': e.response?.data,
          'message': e.message,
        };
        if (kDebugMode) {
          debugPrint(
            '[PLAN PUSH] ← ${e.response?.statusCode} ${jsonEncode(e.response?.data)}',
          );
        }
      } else {
        errResponse = {'path': path, 'error': '$e'};
        if (kDebugMode) {
          debugPrint('[PLAN PUSH] ← ERROR $e');
        }
      }
      throw RemotePushException(
        message: 'Plan push failed',
        request: body,
        response: errResponse,
      );
    }
  }

  static String _ymd(DateTime d) {
    final y = d.year.toString().padLeft(4, '0');
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '$y-$m-$day';
  }

  Future<Uint8List> fetchVisitSpecification(
    int visitId, {
    required String format,
  }) async {
    final response = await _api.dio.get<List<int>>(
      '/api/Visits/$visitId/specification',
      queryParameters: {'format': format},
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(response.data ?? const <int>[]);
  }

  Future<Uint8List> buildVisitSpecification(
    Map<String, dynamic> body, {
    required String format,
  }) async {
    final response = await _api.dio.post<List<int>>(
      '/api/Visits/specification',
      data: body,
      queryParameters: {'format': format},
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(response.data ?? const <int>[]);
  }

  Future<List<Map<String, dynamic>>> getCompanyMarkups() async {
    List<dynamic> rows;
    try {
      rows = await _getListAny(['/api/Company/markups', '/Company/markups']);
    } catch (_) {
      rows = await _getListAny(['/api/Markups/sync', '/Markups/sync']);
    }
    return rows
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .where((e) => _toBool(e['is_deleted']) != true)
        .toList();
  }

  /// Returns the exact booking combinations accepted by the server.
  ///
  /// `/Markups/short` is intentionally separate from the legacy company
  /// markup endpoints: it already contains the buyer flags for each margin,
  /// so callers must not infer wholesale availability from another response.
  Future<List<OrderTermOption>> getOrderTermOptions({int? companyId}) async {
    final rows = await _getListAny(['/api/Markups/short', '/Markups/short']);
    final options = <OrderTermOption>[];
    for (final row in rows.whereType<Map>()) {
      try {
        final option = OrderTermOption.fromMap(Map<String, dynamic>.from(row));
        final rowCompanyId = _toInt(row['company_id']);
        if (companyId != null &&
            rowCompanyId != null &&
            rowCompanyId != companyId) {
          continue;
        }
        options.add(option);
      } on FormatException {
        // Ignore malformed rows, but never synthesize a usable option.
      }
    }
    return List.unmodifiable(options);
  }

  Future<bool?> getPrepaymentFeatureFlag() =>
      getGlobalBoolean('behavior.prepayment.percent.enable');

  Future<List<ClientContract>> getClientContracts(int clientInn) async {
    if (clientInn <= 0) return const <ClientContract>[];
    final rows = await _getListAny([
      '/api/Contracts/client/$clientInn',
      '/Contracts/client/$clientInn',
    ]);
    final contracts = <ClientContract>[];
    for (final row in rows.whereType<Map>()) {
      try {
        contracts.add(ClientContract.fromMap(Map<String, dynamic>.from(row)));
      } on FormatException {
        // A malformed contract must not make the booking screen invent one.
      }
    }
    return List.unmodifiable(contracts);
  }

  Future<Set<String>> getSupportedOrderTermKeys({int? companyId}) async {
    final keys = <String>{};
    for (final option in await getOrderTermOptions(companyId: companyId)) {
      if (option.retail) keys.add('${option.prepaymentPercent}:0');
      if (option.wholesaler) keys.add('${option.prepaymentPercent}:1');
    }
    return keys;
  }

  Future<bool> supportsWholesaleOrders({int? companyId}) async {
    return (await getOrderTermOptions(
      companyId: companyId,
    )).any((option) => option.wholesaler);
  }

  Future<Map<String, dynamic>?> resolveOrderPricingTerms({
    required int prepaymentPercent,
    required bool isWholesaler,
    double orderTotal = 0,
    int paymentVariantId = 1,
    int? companyId,
    int? contractId,
  }) async {
    // The short endpoint is the server's authoritative matrix.  Do not
    // infer a nearby prepayment percentage or buyer type from legacy markup
    // responses: that creates a payload the UI never actually selected.
    final matches = (await getOrderTermOptions(companyId: companyId))
        .where(
          (option) =>
              option.prepaymentPercent == prepaymentPercent &&
              option.supportsBuyer(isWholesaler),
        )
        .toList(growable: false);
    if (matches.length != 1) return null;
    final option = matches.single;
    return {
      'company_id': companyId,
      'payment_variant_id': paymentVariantId,
      'margin_id': option.marginId,
      'margin_percent': null,
      'prepayment_percent': option.prepaymentPercent,
      'requested_prepayment_percent': prepaymentPercent,
      'is_wholesaler': isWholesaler,
      'contract_id': contractId,
    };
  }

  Future<Map<String, dynamic>> createOrderDebug({
    required int orderUserId,
    required int organizationId,
    int? organizationInn,
    int? companyId,
    int? paymentVariantId,
    int? marginId,
    int? marginPercent,
    int? prepaymentPercent,
    required bool isWholesaler,
    String? orderComment,
    String? orderExpireDate,
    required List<Map<String, dynamic>> drugs,
  }) async {
    final sanitizedDrugs = _sanitizeOrderDrugs(
      drugs,
      defaultMarginPercent: marginPercent,
    );
    if (sanitizedDrugs.isEmpty) {
      throw const FormatException('Order requires at least one valid drug');
    }

    final body = <String, dynamic>{
      'company_id': ?companyId,
      'payment_variant_id': ?paymentVariantId,
      'margin_id': ?marginId,
      'margin_percent': ?marginPercent,
      'prepayment_percent': ?prepaymentPercent,
      'is_wholesaler': isWholesaler,
      'order_user_id': orderUserId,
      'organization_id': organizationId,
      'organization_inn': ?organizationInn,
      'order_expire_date': ?orderExpireDate,
      'order_comment': orderComment ?? '',
      'drugs': sanitizedDrugs,
    };
    return _postCreateOrderDebug(body);
  }

  Future<Map<String, dynamic>> createOrderVisitDebug({
    required int orderUserId,
    required int organizationId,
    int? visitId,
    int? companyId,
    int? paymentVariantId,
    int? marginId,
    int? marginPercent,
    int? prepaymentPercent,
    required bool isWholesaler,
    String? orderComment,
    String? orderExpireDate,
    int? contractId,
    required List<Map<String, dynamic>> drugs,
    bool pricesAlreadyCalculated = false,
    double latitude = 0,
    double longitude = 0,
  }) async {
    final sanitizedDrugs = _sanitizeOrderDrugs(
      drugs,
      defaultMarginPercent: marginPercent,
    );
    if (sanitizedDrugs.isEmpty) {
      throw const FormatException('Order visit requires at least one drug');
    }

    var resolvedPaymentVariantId = paymentVariantId ?? 1;
    var resolvedMarginId = marginId;
    if (resolvedMarginId == null && prepaymentPercent != null) {
      final orderTotal = sanitizedDrugs.fold<double>(0, (sum, item) {
        final price = _toDouble(item['sale_price']) ?? 0;
        final qty = _toInt(item['package']) ?? 0;
        return sum + price * qty;
      });
      final terms = await resolveOrderPricingTerms(
        prepaymentPercent: prepaymentPercent,
        isWholesaler: isWholesaler,
        orderTotal: orderTotal,
        paymentVariantId: resolvedPaymentVariantId,
        companyId: companyId,
        contractId: contractId,
      );
      if (terms != null) {
        resolvedPaymentVariantId =
            _toInt(terms['payment_variant_id']) ?? resolvedPaymentVariantId;
        resolvedMarginId = _toInt(terms['margin_id']);
      }
    }
    if (resolvedMarginId == null) {
      throw const FormatException('Order visit requires margin_id');
    }

    final calculatedDrugs = pricesAlreadyCalculated
        ? sanitizedDrugs
        : await _applyServerPricingToOrderDrugs(
            sanitizedDrugs,
            marginId: resolvedMarginId,
            paymentVariantId: resolvedPaymentVariantId,
            isWholesaler: isWholesaler,
            contractId: contractId,
          );

    final body = <String, dynamic>{
      'visit_id': ?visitId,
      'complete': true,
      'organization_id': organizationId,
      'visit_type': 1,
      'latitude': latitude,
      'longitude': longitude,
      'payment_variant_id': resolvedPaymentVariantId,
      'margin_id': resolvedMarginId,
      'is_wholesaler': isWholesaler,
      'contract_id': contractId,
      'comment': orderComment ?? '',
      'drugs': calculatedDrugs
          .map(
            (drug) => <String, dynamic>{
              'income_detailing_id': _toInt(drug['income_detailing_id']),
              'drug_id': _toInt(drug['drug_id']),
              'package': _toInt(drug['package']) ?? 0,
              'sale_price': _toDouble(drug['sale_price']) ?? 0,
            },
          )
          .toList(),
    };
    return _postVisitAddDebug(body);
  }

  Future<Map<String, dynamic>?> prepareOrderVisitDraft({
    required int prepaymentPercent,
    required bool isWholesaler,
    required List<Map<String, dynamic>> drugs,
    int? companyId,
    int paymentVariantId = 1,
    int? contractId,
    double? orderTotal,
  }) async {
    final sanitizedDrugs = _sanitizeOrderDrugs(drugs);
    if (sanitizedDrugs.isEmpty) return null;
    final effectiveOrderTotal =
        orderTotal ??
        sanitizedDrugs.fold<double>(0, (sum, item) {
          final price = _toDouble(item['sale_price']) ?? 0;
          final qty = _toInt(item['package']) ?? 0;
          return sum + price * qty;
        });
    final pricingTerms = await resolveOrderPricingTerms(
      prepaymentPercent: prepaymentPercent,
      isWholesaler: isWholesaler,
      orderTotal: effectiveOrderTotal,
      paymentVariantId: paymentVariantId,
      companyId: companyId,
      contractId: contractId,
    );
    if (pricingTerms == null) return null;
    final resolvedPaymentVariantId =
        _toInt(pricingTerms['payment_variant_id']) ?? paymentVariantId;
    final resolvedMarginId = _toInt(pricingTerms['margin_id']);
    if (resolvedMarginId == null) return null;
    final pricedDrugs = await _applyServerPricingToOrderDrugs(
      sanitizedDrugs,
      marginId: resolvedMarginId,
      paymentVariantId: resolvedPaymentVariantId,
      isWholesaler: isWholesaler,
      contractId: contractId,
    );
    return {
      'company_id': pricingTerms['company_id'],
      'payment_variant_id': resolvedPaymentVariantId,
      'margin_id': resolvedMarginId,
      'margin_percent': pricingTerms['margin_percent'],
      'prepayment_percent': prepaymentPercent,
      'is_wholesaler': isWholesaler,
      'contract_id': contractId,
      'drugs': pricedDrugs,
    };
  }

  Future<Map<String, dynamic>> _postCreateOrderDebug(
    Map<String, dynamic> body,
  ) async {
    final paths = ['/api/Orders/add', '/Orders/add'];
    Object? lastError;
    Map<String, dynamic>? lastResponse;
    for (final path in paths) {
      try {
        final response = await _api.dio.post(path, data: body);
        return {
          'ok': true,
          'path': path,
          'status': response.statusCode,
          'request': body,
          'response': response.data,
        };
      } catch (e) {
        lastError = e;
        if (e is DioException) {
          lastResponse = {
            'path': path,
            'status': e.response?.statusCode,
            'data': e.response?.data,
            'message': e.message,
          };
        } else {
          lastResponse = {'path': path, 'error': '$e'};
        }
      }
    }
    if (lastError != null) {
      throw RemotePushException(
        message: 'Order push failed',
        request: body,
        response:
            lastResponse ??
            {'error': '$lastError', 'message': 'Unknown order push error'},
      );
    }
    return {'ok': false, 'request': body, 'error': 'Unknown order push error'};
  }

  Future<List<Map<String, dynamic>>> _applyServerPricingToOrderDrugs(
    List<Map<String, dynamic>> drugs, {
    required int marginId,
    required int paymentVariantId,
    required bool isWholesaler,
    int? contractId,
  }) async {
    if (drugs.isEmpty) return drugs;
    final pricing = await _postPricingCalculateDebug({
      'margin_id': marginId,
      'payment_variant_id': paymentVariantId,
      'is_wholesaler': isWholesaler,
      'contract_id': contractId,
      'calculate_sale_price_details': drugs
          .map(
            (drug) => <String, dynamic>{
              'income_detail_id': _toInt(drug['income_detailing_id']),
              'drug_id':
                  _toInt(drug['pricing_drug_id']) ?? _toInt(drug['drug_id']),
              'package': _toInt(drug['package']) ?? 0,
            },
          )
          .toList(),
    });

    final responseMap = _coerceMap(pricing['response']);
    final responseMarginPercent = _toDouble(responseMap['margin_percent']);
    final rawPrices = responseMap['prices'];
    if (rawPrices is! List || rawPrices.isEmpty) return drugs;

    final byIncomeDetailingId = <int, Map<String, dynamic>>{};
    final byDrugId = <int, Map<String, dynamic>>{};
    for (final row in rawPrices.whereType<Map>()) {
      final priceRow = Map<String, dynamic>.from(row);
      final incomeDetailingId = _toInt(
        priceRow['income_detailing_id'] ?? priceRow['income_detail_id'],
      );
      final drugId = _toInt(priceRow['drug_id']);
      if (incomeDetailingId != null) {
        byIncomeDetailingId[incomeDetailingId] = priceRow;
      }
      if (drugId != null) {
        byDrugId[drugId] = priceRow;
      }
    }

    return drugs.map((drug) {
      final incomeDetailingId = _toInt(drug['income_detailing_id']);
      final drugId = _toInt(drug['drug_id']);
      final calculated =
          (incomeDetailingId != null
              ? byIncomeDetailingId[incomeDetailingId]
              : null) ??
          (drugId != null ? byDrugId[drugId] : null);
      if (calculated == null) return drug;
      return {
        ...drug,
        'sale_price':
            _toDouble(calculated['sale_price']) ??
            _toDouble(drug['sale_price']) ??
            0,
        'sale_price_without_nds':
            _toDouble(calculated['sale_price_without_nds']) ??
            _toDouble(drug['sale_price_without_nds']),
        'margin_percent':
            _toDouble(calculated['margin_percent']) ??
            responseMarginPercent ??
            _toDouble(drug['margin_percent']),
      };
    }).toList();
  }

  Future<Map<String, dynamic>> _postPricingCalculateDebug(
    Map<String, dynamic> body,
  ) async {
    final paths = [
      '/api/pricing/calculate',
      '/pricing/calculate',
      '/api/Pricing/calculate',
      '/Pricing/calculate',
    ];
    Object? lastError;
    Map<String, dynamic>? lastResponse;
    for (final path in paths) {
      try {
        final response = await _api.dio.post(path, data: body);
        return {
          'ok': true,
          'path': path,
          'status': response.statusCode,
          'request': body,
          'response': response.data,
        };
      } catch (e) {
        lastError = e;
        if (e is DioException) {
          lastResponse = {
            'path': path,
            'status': e.response?.statusCode,
            'data': e.response?.data,
            'message': e.message,
          };
        } else {
          lastResponse = {'path': path, 'error': '$e'};
        }
      }
    }
    if (lastError != null) {
      throw RemotePushException(
        message: 'Pricing calculate failed',
        request: body,
        response:
            lastResponse ??
            {
              'error': '$lastError',
              'message': 'Unknown pricing calculate error',
            },
      );
    }
    return {
      'ok': false,
      'request': body,
      'error': 'Unknown pricing calculate error',
    };
  }

  Future<Map<String, dynamic>?> _buildOrderVisitPayloadFromLocalVisit(
    LocalVisit visit,
  ) async {
    final raw = _decodeJsonMap(visit.rawJson);
    if (raw == null) return null;
    final drugs = _sanitizeOrderDrugs(raw['drugs'] ?? raw['items']);
    if (drugs.isEmpty) return null;

    final isWholesaler = _toBool(raw['is_wholesaler']) ?? false;
    var paymentVariantId = _toInt(raw['payment_variant_id']) ?? 1;
    var marginId = _toInt(raw['margin_id']);
    final contractId = _toInt(raw['contract_id']);
    final prepayment = _toInt(raw['prepayment_percent'] ?? raw['prepayment']);
    var companyId = _toInt(raw['company_id']);
    companyId ??= await _getCurrentCompanyIdSafe();

    if (prepayment != null && marginId == null) {
      final orderTotal = drugs.fold<double>(0, (sum, item) {
        final price = _toDouble(item['sale_price']) ?? 0;
        final qty = _toInt(item['package']) ?? 0;
        return sum + price * qty;
      });
      try {
        final terms = await resolveOrderPricingTerms(
          prepaymentPercent: prepayment,
          isWholesaler: isWholesaler,
          orderTotal: orderTotal,
          paymentVariantId: paymentVariantId,
          companyId: companyId,
          contractId: contractId,
        );
        if (terms != null) {
          paymentVariantId =
              _toInt(terms['payment_variant_id']) ?? paymentVariantId;
          marginId = _toInt(terms['margin_id']);
        }
      } catch (e) {
        logSwallowed(e, 'RemoteApi._buildOrderVisitPayloadFromLocalVisit');
      }
    }

    if (marginId == null) return null;

    final calculatedDrugs = await _applyServerPricingToOrderDrugs(
      drugs,
      marginId: marginId,
      paymentVariantId: paymentVariantId,
      isWholesaler: isWholesaler,
      contractId: contractId,
    );

    return {
      if (visit.remoteId != null) 'visit_id': visit.remoteId,
      'complete': true,
      'organization_id': visit.orgId,
      'visit_type': 1,
      'latitude': _toDouble(raw['latitude']) ?? 0,
      'longitude': _toDouble(raw['longitude']) ?? 0,
      'margin_id': marginId,
      'contract_id': contractId,
      'is_wholesaler': isWholesaler,
      'payment_variant_id': paymentVariantId,
      'comment': _toString(raw['order_comment'] ?? raw['comment']) ?? '',
      'drugs': calculatedDrugs
          .map(
            (drug) => <String, dynamic>{
              'income_detailing_id': _toInt(drug['income_detailing_id']),
              'drug_id': _toInt(drug['drug_id']),
              'package': _toInt(drug['package']) ?? 0,
              'sale_price': _toDouble(drug['sale_price']) ?? 0,
            },
          )
          .toList(),
    };
  }

  Future<int?> _getCurrentCompanyIdSafe() async {
    try {
      final user = await getCurrentUser();
      final rawCompany = user['company_id'] ?? user['companyId'];
      final id = _toInt(rawCompany);
      if (id != null) return id;
      final company = user['company'];
      if (company is Map) {
        final companyMap = Map<String, dynamic>.from(company);
        return _toInt(companyMap['id'] ?? companyMap['company_id']);
      }
    } catch (e) {
      logSwallowed(e, 'RemoteApi._getCurrentCompanyIdSafe');
    }
    return null;
  }

  static Map<String, dynamic>? _decodeJsonMap(String? rawJson) {
    if (rawJson == null || rawJson.isEmpty) return null;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (e) {
      logSwallowed(e, 'RemoteApi._decodeJsonMap');
    }
    return null;
  }

  static Map<String, dynamic> _coerceMap(dynamic data) {
    if (data is Map<String, dynamic>) return _extractMap(data);
    if (data is String) {
      final decoded = jsonDecode(data);
      if (decoded is Map<String, dynamic>) return _extractMap(decoded);
    }
    throw const FormatException('Expected JSON object response');
  }

  static List<Map<String, dynamic>> _sanitizeOrderDrugs(
    dynamic raw, {
    int? defaultMarginPercent,
  }) {
    final rows = raw is List ? raw : _extractList(raw);
    return rows
        .whereType<Map>()
        .map(
          (row) => _sanitizeOrderDrug(
            row,
            defaultMarginPercent: defaultMarginPercent,
          ),
        )
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  static Map<String, dynamic>? _sanitizeOrderDrug(
    Map raw, {
    int? defaultMarginPercent,
  }) {
    final m = Map<String, dynamic>.from(raw);
    final incomeDetailingId = _toInt(
      m['income_detailing_id'] ?? m['current_stock_id'],
    );
    final drugId = _toInt(m['drug_id'] ?? m['binding_drug_id']);
    // No silent default here: a missing quantity means malformed cart data,
    // not "assume 1" — that could submit an order for the wrong amount
    // without the user ever seeing it. Drop the line and log it so it's
    // visible on the sync diagnostics screen instead of disappearing.
    final qty = _toInt(m['package'] ?? m['quantity'] ?? m['amount']);
    if (incomeDetailingId == null ||
        drugId == null ||
        qty == null ||
        qty <= 0) {
      if (incomeDetailingId != null && drugId != null && qty == null) {
        logSwallowed(
          'drug_id=$drugId missing package/quantity/amount',
          'RemoteApiService._sanitizeOrderDrug',
        );
      }
      return null;
    }

    final salePrice = _toDouble(m['sale_price'] ?? m['price']);
    final withoutNds =
        _toDouble(m['sale_price_without_nds']) ??
        (salePrice == null ? null : _withoutNds(salePrice));

    return {
      if (_toInt(m['visit_detailing_id']) != null)
        'visit_detailing_id': _toInt(m['visit_detailing_id']),
      'income_detailing_id': incomeDetailingId,
      'drug_id': drugId,
      if (_toInt(m['pricing_drug_id'] ?? m['dictionary_drug_id']) != null)
        'pricing_drug_id': _toInt(
          m['pricing_drug_id'] ?? m['dictionary_drug_id'],
        ),
      if (_toString(m['drug_one_c_guid']) != null)
        'drug_one_c_guid': _toString(m['drug_one_c_guid']),
      'package': qty,
      if (_toDouble(m['margin_percent']) != null ||
          defaultMarginPercent != null)
        'margin_percent':
            _toDouble(m['margin_percent']) ?? defaultMarginPercent!.toDouble(),
      'sale_price': ?salePrice,
      'sale_price_without_nds': ?withoutNds,
      if (_toString(m['serial_no'] ?? m['serial_number']) != null)
        'serial_no': _toString(m['serial_no'] ?? m['serial_number']),
      if (_toString(m['expire_date'] ?? m['expiry_date']) != null)
        'expire_date': _toString(m['expire_date'] ?? m['expiry_date']),
      if (_toBool(m['is_deleted']) != null)
        'is_deleted': _toBool(m['is_deleted']),
      if (_toInt(m['storage_id']) != null)
        'storage_id': _toInt(m['storage_id']),
    };
  }

  static double _withoutNds(double value) {
    return double.parse((value / 1.12).toStringAsFixed(2));
  }

  static Map<String, dynamic> _extractVisitPayloadFromRawJson(String? rawJson) {
    if (rawJson == null || rawJson.isEmpty) return const <String, dynamic>{};
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map) return const <String, dynamic>{};
      final m = Map<String, dynamic>.from(decoded);
      final allowedKeys = <String>{
        'drugs',
        'prepayment',
        'prepayment_percent',
        'payment_variant_id',
        'margin_id',
        'contract_id',
        'buyer_type',
        'is_wholesaler',
        'pharmacists_fio',
        'participants_count',
        'discussed_drugs_count',
        'materials_shown_count',
        'visit_pharm_circle',
        'talked_about_drugs',
        'presentations',
        'medical_representative_name',
        // Group LPU: override single doctor_id with the full array stored in raw_json,
        // and tell the server the visit format (group=3, double=2).
        'doctor_ids',
        'visit_format_id',
      };
      final out = <String, dynamic>{};
      for (final key in allowedKeys) {
        if (m.containsKey(key)) {
          out[key] = m[key];
        }
      }
      return out;
    } catch (_) {
      return const <String, dynamic>{};
    }
  }

  /// Reads a boolean feature flag from the global configuration endpoint.
  ///
  /// Runtime environments have returned both a keyed map and a list of
  /// `{key, value}` objects, so keep this parsing deliberately tolerant.
  Future<bool?> getGlobalBoolean(String key) async {
    final response = await _api.dio.get('/api/Global');
    return _readGlobalBoolean(response.data, key);
  }

  /// Runtime status fields are boolean (`is_started` / `is_completed`), not
  /// the old string `status` value used by the legacy home prototype.
  Future<Map<String, dynamic>> getWorkdayStatus() async {
    try {
      final response = await _api.dio.get('/api/WorkDay/status');
      return _extractMap(response.data);
    } on DioException catch (error) {
      // Older backend deployments use 404 to mean that a workday has not yet
      // been started. Normalize it to the current response contract.
      if (error.response?.statusCode == 404) {
        return const {
          'is_started': false,
          'is_completed': false,
          'start_time': null,
          'end_time': null,
          'day_type_id': null,
          'day_type_name': null,
        };
      }
      rethrow;
    }
  }

  Future<List<Map<String, dynamic>>> getDayTypes() async {
    final response = await _api.dio.get('/api/DayType');
    final rows = _extractList(response.data);
    return rows
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Future<void> startWorkday({
    required int dayTypeId,
    double latitude = 0,
    double longitude = 0,
  }) async {
    await _api.dio.post(
      '/api/WorkDay/start',
      data: {
        'day_type_id': dayTypeId,
        'latitude': latitude,
        'longitude': longitude,
      },
    );
  }

  Future<void> endWorkday({double latitude = 0, double longitude = 0}) async {
    await _api.dio.post(
      '/api/WorkDay/end',
      data: {'latitude': latitude, 'longitude': longitude},
    );
  }

  Future<List<PlannedVisit>> getCurrentVisitPlans([
    DateTime? date,
    int? ownerUserId,
  ]) async {
    final d = date ?? DateTime.now();
    final dateStr =
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final rows = await _getList(
      '/api/Visits/plans/current',
      queryParameters: {'date': dateStr},
    );
    return _filterPlansByOwner(
      rows,
      ownerUserId,
    ).map(_mapPlannedVisit).whereType<PlannedVisit>().toList();
  }

  /// Keeps only plans belonging to [ownerUserId] (the logged-in medrep). The
  /// `/visits/plans` endpoint returns other reps' plans too — the web filters
  /// them out, so the app must as well. When [ownerUserId] is null, or a row
  /// has no medrep id, the row is kept (fail-open).
  static List<dynamic> _filterPlansByOwner(
    List<dynamic> rows,
    int? ownerUserId,
  ) {
    if (ownerUserId == null) return rows;
    return rows.where((raw) {
      if (raw is! Map) return false;
      final m = Map<String, dynamic>.from(raw);
      final medrep = m['medrep'];
      final repId = _toInt(
        (medrep is Map ? medrep['id'] : null) ??
            m['medrep_id'] ??
            m['medical_rep_id'],
      );
      return repId == null || repId == ownerUserId;
    }).toList();
  }

  /// Returns plans for [date] already mapped to local DB row format.
  /// Used for background upsert when calendar dots show unloaded API days.
  Future<List<Map<String, dynamic>>> getPlansForDate(DateTime date) async {
    final dateStr =
        '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    final rows = await _getList(
      '/api/Visits/plans/current',
      queryParameters: {'date': dateStr},
    );
    return rows
        .map(mapPlannedVisitToLocal)
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  Future<List<PlannedVisit>> getVisitPlans([int? ownerUserId]) async {
    final rows = await _getListAny(['/visits/plans', '/api/Visits/plans']);
    return _filterPlansByOwner(
      rows,
      ownerUserId,
    ).map(_mapPlannedVisit).whereType<PlannedVisit>().toList();
  }

  /// Returns per-day visit counts for the month calendar from GET /api/Visits/plans/month.
  /// Response shape: [{date: "2026-05-18T00:00:00", visit_count: 2}, ...]
  Future<List<Map<String, dynamic>>> getMonthVisitPlanCounts(
    int year,
    int month,
  ) async {
    try {
      final resp = await _api.dio.get(
        '/api/Visits/plans/month',
        queryParameters: {'year': year, 'month': month},
      );
      final list = _extractList(resp.data);
      return list
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Returns available visit formats from GET /api/visits/formats.
  /// Shape: [{id: 1, name: "Фармкружок"}, ...]
  Future<List<Map<String, dynamic>>> getVisitFormats() async {
    try {
      final resp = await _api.dio.get('/api/visits/formats');
      final list = _extractList(resp.data);
      return list
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<int> getVisitsCount() async {
    final paths = ['/visits/count', '/api/Visits/count'];
    Object? lastError;
    for (final path in paths) {
      try {
        final response = await _api.dio.get(path);
        final data = response.data;
        if (data is num) return data.toInt();
        if (data is Map<String, dynamic>) {
          final m = _extractMap(data);
          return _toInt(m['count'] ?? m['visits_count'] ?? m['total']) ?? 0;
        }
        final list = _extractList(data);
        if (list.isNotEmpty && list.first is num) {
          return (list.first as num).toInt();
        }
        return 0;
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError != null) throw lastError;
    return 0;
  }

  Future<int> getFavoriteDoctorsCount() async {
    return _getCountAny([
      '/dict/doctors/favorites/count',
      '/api/dict/Doctors/favorites/count',
    ]);
  }

  Future<int> getFavoriteOrganizationsCount() async {
    return _getCountAny([
      '/dict/organizations/favorites/count',
      '/api/dict/Organizations/favorites/count',
    ]);
  }

  Future<List<Map<String, dynamic>>> getFavoriteOrganizations({
    bool allowDictionaryFallback = true,
  }) async {
    try {
      final rows = await _getListAny([
        '/organizations/favorites',
        '/Organizations/favorites',
        '/api/organizations/favorites',
        '/api/Organizations/favorites',
        '/dict/organizations/favorites',
        '/dict/Organizations/favorites',
        '/api/dict/organizations/favorites',
        '/api/dict/Organizations/favorites',
      ]);
      return rows.map(_mapOrg).whereType<Map<String, dynamic>>().toList();
    } catch (_) {
      if (!allowDictionaryFallback) return const <Map<String, dynamic>>[];
      final all = await _getList(
        '/api/dict/Organizations',
        queryParameters: {'_no_limit': true},
      );
      return all
          .map(_mapOrg)
          .whereType<Map<String, dynamic>>()
          .where((e) => (e['is_favorite'] ?? 0) == 1)
          .toList();
    }
  }

  Future<void> addOrganizationToFavorites(int organizationId) async {
    final paths = [
      '/api/dict/Organizations/$organizationId/favorite',
      '/dict/Organizations/$organizationId/favorite',
      '/organizations/favorites/$organizationId',
      '/Organizations/favorites/$organizationId',
      '/api/organizations/favorites/$organizationId',
      '/api/Organizations/favorites/$organizationId',
    ];
    Object? lastError;
    for (final path in paths) {
      try {
        await _api.dio.post(path);
        return;
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError != null) throw lastError;
  }

  Future<void> removeOrganizationFromFavorites(int organizationId) async {
    final paths = [
      '/api/dict/Organizations/$organizationId/favorite',
      '/dict/Organizations/$organizationId/favorite',
      '/organizations/favorites/$organizationId',
      '/Organizations/favorites/$organizationId',
      '/api/organizations/favorites/$organizationId',
      '/api/Organizations/favorites/$organizationId',
    ];
    Object? lastError;
    for (final path in paths) {
      try {
        await _api.dio.delete(path);
        return;
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError != null) throw lastError;
  }

  Future<Map<String, dynamic>> updateOrganization({
    required int organizationId,
    required String name,
    required String address,
    String? phone,
    String? city,
    String? district,
    String? inn,
    String? category,
    String? responsiblePerson,
    double? latitude,
    double? longitude,
  }) async {
    final payloads = <Map<String, dynamic>>[
      {
        'name': name,
        'address': address,
        if (phone != null && phone.isNotEmpty) 'phone': phone,
        if (city != null && city.isNotEmpty) 'city': city,
        if (district != null && district.isNotEmpty) 'district': district,
        if (inn != null && inn.isNotEmpty) 'org_inn': int.tryParse(inn) ?? inn,
        if (category != null && category.isNotEmpty) 'category': category,
        if (responsiblePerson != null && responsiblePerson.isNotEmpty)
          'responsible_person': responsiblePerson,
        'latitude': ?latitude,
        'longitude': ?longitude,
      },
      {
        'organization_name': name,
        'address_ru': address,
        if (phone != null && phone.isNotEmpty) 'phone': phone,
        if (city != null && city.isNotEmpty) 'region_name': city,
        if (district != null && district.isNotEmpty) 'area_name': district,
        if (inn != null && inn.isNotEmpty) 'org_inn': int.tryParse(inn) ?? inn,
        if (category != null && category.isNotEmpty) 'category': category,
        if (responsiblePerson != null && responsiblePerson.isNotEmpty)
          'responsible_person': responsiblePerson,
        'latitude': ?latitude,
        'longitude': ?longitude,
      },
    ];
    final paths = [
      '/api/dict/Organizations/update/$organizationId',
      '/dict/Organizations/update/$organizationId',
      '/api/Organizations/update/$organizationId',
      '/Organizations/update/$organizationId',
    ];

    Object? lastError;
    for (final path in paths) {
      for (final payload in payloads) {
        try {
          final response = await _api.dio.post(path, data: payload);
          if (response.data is Map<String, dynamic>) {
            return Map<String, dynamic>.from(
              response.data as Map<String, dynamic>,
            );
          }
          return {
            'ok': true,
            'path': path,
            'request': payload,
            'response': response.data,
          };
        } catch (e) {
          lastError = e;
        }
      }
    }
    if (lastError != null) throw lastError;
    return {'ok': false};
  }

  /// Uzbekistan country code used by the regions endpoint.
  static const int _uzCountryId = 24;

  /// Regions (oblasts) from GET /dict/common/regions/{countryId}.
  /// Returns flat rows {id, name}.
  Future<List<Map<String, dynamic>>> getRegions() async {
    final rows = await _getListAny([
      '/api/dict/common/regions/$_uzCountryId',
      '/dict/common/regions/$_uzCountryId',
    ]);
    final out = <Map<String, dynamic>>[];
    for (final r in rows) {
      if (r is! Map) continue;
      final m = Map<String, dynamic>.from(r);
      final id = _toInt(m['id'] ?? m['region_id']);
      final name = _firstNonEmpty([m['name'], m['name_ru'], m['title']]);
      if (id == null || name.isEmpty) continue;
      out.add({'id': id, 'name': name});
    }
    return out;
  }

  /// Districts (areas) for a region from GET /dict/common/areas/{regionId}.
  /// Returns rows {id, name, latitude, longitude}.
  Future<List<Map<String, dynamic>>> getAreas(int regionId) async {
    final rows = await _getListAny([
      '/api/dict/common/areas/$regionId',
      '/dict/common/areas/$regionId',
    ]);
    final out = <Map<String, dynamic>>[];
    for (final r in rows) {
      if (r is! Map) continue;
      final m = Map<String, dynamic>.from(r);
      final id = _toInt(m['id'] ?? m['area_id']);
      final name = _firstNonEmpty([m['name'], m['name_ru'], m['title']]);
      if (id == null || name.isEmpty) continue;
      out.add({
        'id': id,
        'name': name,
        'latitude': m['latitude'],
        'longitude': m['longitude'],
      });
    }
    return out;
  }

  /// Organisation categories (A/B/C) from GET /dict/categories.
  Future<List<Map<String, dynamic>>> getOrgCategories() async {
    final rows = await _getListAny([
      '/api/dict/categories',
      '/dict/categories',
    ]);
    final out = <Map<String, dynamic>>[];
    for (final r in rows) {
      if (r is! Map) continue;
      final m = Map<String, dynamic>.from(r);
      final id = _toInt(m['id'] ?? m['category_id']);
      final name = _firstNonEmpty([m['name'], m['name_ru'], m['title']]);
      if (id == null || name.isEmpty) continue;
      out.add({'id': id, 'name': name});
    }
    return out;
  }

  /// Health-care facility types (Тип ЛПУ) for the LPU form, from
  /// GET /dict/organizations/health-care-facility/types.
  Future<List<Map<String, dynamic>>> getHealthcareFacilityTypes() async {
    const fallback = [
      {'id': 1, 'name': 'Поликлиника'},
      {'id': 2, 'name': 'Роддом'},
      {'id': 3, 'name': 'Санаторий'},
      {'id': 4, 'name': 'Стационар'},
      {'id': 5, 'name': 'Стоматология'},
      {'id': 6, 'name': 'Салон красоты'},
    ];
    try {
      final rows = await _getListAny([
        '/api/dict/organizations/health-care-facility/types',
        '/dict/organizations/health-care-facility/types',
      ]);
      final out = <Map<String, dynamic>>[];
      for (final r in rows) {
        if (r is! Map) continue;
        final m = Map<String, dynamic>.from(r);
        final id = _toInt(m['id']);
        final name = _firstNonEmpty([m['name'], m['name_ru']]);
        if (id == null || name.isEmpty) continue;
        out.add({'id': id, 'name': name});
      }
      return out.isNotEmpty ? out : fallback;
    } catch (_) {
      return fallback;
    }
  }

  /// Creates an organisation via POST /dict/organizations/add.
  /// [typeId]: 1 = pharmacy, 2 = LPU (per prod /dict/organizations/types).
  Future<int?> createOrganization({
    required String name,
    required String inn,
    required int typeId,
    required int regionId,
    int? areaId,
    String? phone,
    String? phone2,
    String? phone3,
    String? address,
    int? categoryId,
    int? healthCareFacilityTypeId,
    String? revisionStatus,
    String? responsiblePerson,
    double? latitude,
    double? longitude,
  }) async {
    final body = <String, dynamic>{
      'name': name,
      'inn': inn,
      'type_id': typeId,
      'region_id': regionId,
      'area_id': ?areaId,
      if (phone != null && phone.isNotEmpty) 'phone': phone,
      if (phone2 != null && phone2.isNotEmpty) 'phone2': phone2,
      if (phone3 != null && phone3.isNotEmpty) 'phone3': phone3,
      if (address != null && address.isNotEmpty) 'address': address,
      'category_id': ?categoryId,
      'health_care_facility_type_id': ?healthCareFacilityTypeId,
      if (revisionStatus != null && revisionStatus.isNotEmpty)
        'revision_status': revisionStatus,
      if (responsiblePerson != null && responsiblePerson.isNotEmpty)
        'responsible_person': responsiblePerson,
      'latitude': ?latitude,
      'longitude': ?longitude,
    };
    final paths = [
      '/api/dict/organizations/add',
      '/dict/organizations/add',
      '/api/dict/Organizations/add',
      '/dict/Organizations/add',
    ];
    Object? lastError;
    for (final path in paths) {
      try {
        final response = await _api.dio.post(path, data: body);
        final data = response.data;
        if (data is Map) {
          final m = Map<String, dynamic>.from(data);
          return _toInt(m['id'] ?? m['organization_id'] ?? m['data']?['id']);
        }
        if (data is int) return data;
        return null;
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError != null) throw lastError;
    return null;
  }

  Future<List<ManagerOption>> getManagers() async {
    final endpoints = [
      '/api/Users',
      '/api/users',
      '/api/Managers',
      '/api/managers',
    ];

    for (final endpoint in endpoints) {
      try {
        final rows = await _getList(
          endpoint,
          queryParameters: {'_no_limit': true},
        );
        final managers = rows
            .map(_mapManager)
            .whereType<ManagerOption>()
            .toList();
        if (managers.isNotEmpty) return managers;
      } catch (e) {
        // Try next endpoint.
        logSwallowed(e, 'RemoteApi.getManagers');
      }
    }
    return const <ManagerOption>[];
  }

  Future<List<Map<String, dynamic>>> getDoctorsByOrganization(
    int organizationId,
  ) async {
    final endpoints =
        <({String path, Map<String, dynamic>? query, bool scopedPath})>[
          (
            path: '/api/dict/Organizations/$organizationId/doctors',
            query: null,
            scopedPath: true,
          ),
          (
            path: '/dict/Organizations/$organizationId/doctors',
            query: null,
            scopedPath: true,
          ),
          (
            path: '/api/dict/Doctors',
            query: {
              'organization_id': [organizationId],
              '_no_limit': true,
            },
            scopedPath: false,
          ),
          (
            path: '/api/dict/Doctors',
            query: {'organization_id': organizationId, '_no_limit': true},
            scopedPath: false,
          ),
          (
            path: '/doctors/by-organization/$organizationId',
            query: null,
            scopedPath: true,
          ),
          (
            path: '/Doctors/by-organization/$organizationId',
            query: null,
            scopedPath: true,
          ),
          (
            path: '/api/doctors/by-organization/$organizationId',
            query: null,
            scopedPath: true,
          ),
          (
            path: '/api/Doctors/by-organization/$organizationId',
            query: null,
            scopedPath: true,
          ),
        ];
    Object? lastError;
    for (final e in endpoints) {
      try {
        final rows = await _getList(e.path, queryParameters: e.query);
        final mapped = rows
            .map(_mapDoctor)
            .whereType<Map<String, dynamic>>()
            .toList();
        final filtered = e.scopedPath
            ? mapped.map((row) {
                final doctor = Map<String, dynamic>.from(row);
                if (((doctor['organisation_id'] as num?)?.toInt() ?? 0) == 0) {
                  doctor['organisation_id'] = organizationId;
                }
                return doctor;
              }).toList()
            : mapped
                  .where(
                    (row) =>
                        (row['organisation_id'] as num?)?.toInt() ==
                        organizationId,
                  )
                  .toList();
        if (filtered.isNotEmpty) return filtered;
      } catch (err) {
        lastError = err;
      }
    }
    if (lastError != null) throw lastError;
    return const <Map<String, dynamic>>[];
  }

  Future<void> addDoctorToFavorites(int doctorId) async {
    final payloads = <Map<String, dynamic>>[
      {'data': doctorId},
      {'doctor_id': doctorId},
      {'doctorId': doctorId},
      {'id': doctorId},
      const <String, dynamic>{},
    ];
    final postPaths = <String>[
      '/api/dict/Doctors/favorites/add',
      '/dict/Doctors/favorites/add',
      '/Doctors/favorites/add',
      '/api/Doctors/favorites/add',
      '/Doctors/$doctorId/favorites',
      '/api/Doctors/$doctorId/favorites',
      '/Doctors/favorites/$doctorId',
      '/api/Doctors/favorites/$doctorId',
      '/Doctors/favorites/$doctorId/add',
      '/api/Doctors/favorites/$doctorId/add',
    ];

    Object? lastError;
    for (final path in postPaths) {
      for (final payload in payloads) {
        try {
          await _api.dio.post(path, data: payload);
          return;
        } catch (e) {
          lastError = e;
        }
      }
    }

    final putPaths = <String>[
      '/Doctors/$doctorId/favorites',
      '/api/Doctors/$doctorId/favorites',
      '/Doctors/favorites/$doctorId',
      '/api/Doctors/favorites/$doctorId',
    ];
    for (final path in putPaths) {
      try {
        await _api.dio.put(path);
        return;
      } catch (e) {
        lastError = e;
      }
    }

    if (lastError != null) throw lastError;
  }

  /// GET /api/dict/doctors/specialization → `[{id, name}]` for the add-doctor
  /// specialization picker.
  Future<List<Map<String, dynamic>>> getSpecializations() async {
    final rows = await _getList('/api/dict/doctors/specialization');
    return rows
        .map(
          (e) => <String, dynamic>{
            'id': _toInt(e['id']),
            'name': (e['name'] ?? '').toString(),
          },
        )
        .where((e) => e['id'] != null && (e['name'] as String).isNotEmpty)
        .toList();
  }

  /// POST /api/dict/doctors/add — matches the web payload:
  /// {full_name, phone, specialization_id, organization_id:[id], hobby,
  ///  interests, birthday}.
  Future<int?> addDoctor({
    required int organizationId,
    required String fullName,
    required int specializationId,
    String? phone,
    String? hobby,
    String? interests,
    String? birthday,
  }) async {
    final payload = <String, dynamic>{
      'full_name': fullName,
      if (phone != null && phone.trim().isNotEmpty) 'phone': phone.trim(),
      'specialization_id': specializationId,
      'organization_id': [organizationId],
      if (hobby != null && hobby.trim().isNotEmpty) 'hobby': hobby.trim(),
      if (interests != null && interests.trim().isNotEmpty)
        'interests': interests.trim(),
      if (birthday != null && birthday.trim().isNotEmpty)
        'birthday': birthday.trim(),
    };
    final paths = [
      '/api/dict/doctors/add',
      '/api/dict/Doctors/add',
      '/dict/doctors/add',
    ];
    Object? lastError;
    for (final path in paths) {
      try {
        final response = await _api.dio.post(path, data: payload);
        final map = _extractMap(response.data);
        return _toInt(
          map['id'] ??
              map['doctor_id'] ??
              (map['doctor'] is Map ? (map['doctor'] as Map)['id'] : null),
        );
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError != null) throw lastError;
    return null;
  }

  Future<void> markDoctorVisited({
    required int doctorId,
    int? organizationId,
    int? visitId,
  }) async {
    final payloads = <Map<String, dynamic>>[
      {
        'doctor_id': doctorId,
        'organization_id': ?organizationId,
        'visit_id': ?visitId,
      },
      {'id': doctorId, 'org_id': ?organizationId, 'visit_id': ?visitId},
    ];
    final paths = [
      '/api/dict/Doctors/visited',
      '/dict/Doctors/visited',
      '/Doctors/visited',
      '/api/Doctors/visited',
    ];
    Object? lastError;
    for (final path in paths) {
      for (final payload in payloads) {
        try {
          await _api.dio.post(path, data: payload);
          return;
        } catch (e) {
          lastError = e;
        }
      }
    }
    if (lastError != null) throw lastError;
  }

  Future<void> removeDoctorFromFavorites(int doctorId) async {
    final deletePaths = [
      '/api/dict/Doctors/$doctorId/favorites/remove',
      '/dict/Doctors/$doctorId/favorites/remove',
      '/Doctors/$doctorId/favorites/remove',
      '/api/Doctors/$doctorId/favorites/remove',
      '/Doctors/$doctorId/favorites',
      '/api/Doctors/$doctorId/favorites',
      '/Doctors/favorites/$doctorId',
      '/api/Doctors/favorites/$doctorId',
    ];
    Object? lastError;
    for (final path in deletePaths) {
      try {
        await _api.dio.delete(path);
        return;
      } catch (e) {
        lastError = e;
      }
    }

    final postPaths = <String>[
      '/api/dict/Doctors/$doctorId/favorites/remove',
      '/dict/Doctors/$doctorId/favorites/remove',
      '/Doctors/$doctorId/favorites/remove',
      '/api/Doctors/$doctorId/favorites/remove',
      '/Doctors/favorites/$doctorId/remove',
      '/api/Doctors/favorites/$doctorId/remove',
    ];
    for (final path in postPaths) {
      try {
        await _api.dio.post(path);
        return;
      } catch (e) {
        lastError = e;
      }
    }

    if (lastError != null) throw lastError;
  }

  Future<List<Map<String, dynamic>>> getFavoriteDoctors({
    bool allowDictionaryFallback = true,
  }) async {
    try {
      final rows = await _getListAny([
        '/Doctors/favorites',
        '/api/Doctors/favorites',
        '/dict/doctors/favorites',
        '/dict/Doctors/favorites',
        '/api/dict/doctors/favorites',
        '/api/dict/Doctors/favorites',
      ]);
      return rows
          .map((e) {
            if (e is Map && e['doctor'] is Map) {
              return _mapDoctor(e['doctor']);
            }
            return _mapDoctor(e);
          })
          .whereType<Map<String, dynamic>>()
          .map((e) => {...e, 'is_favorite': 1})
          .toList();
    } catch (_) {
      if (!allowDictionaryFallback) return const <Map<String, dynamic>>[];
      final dictRows = await _getList(
        '/api/dict/Doctors',
        queryParameters: {'_no_limit': true},
      );
      return dictRows
          .map(_mapDoctor)
          .whereType<Map<String, dynamic>>()
          .where((e) => (e['is_favorite'] ?? 0) == 1)
          .toList();
    }
  }

  Future<void> updateVisit(
    int visitId, {
    required Map<String, dynamic> data,
  }) async {
    try {
      await _api.dio.put('/api/Visits/$visitId', data: data);
      return;
    } catch (e) {
      logSwallowed(e, 'RemoteApi.updateVisit');
    }
    await _api.dio.put('/Visits/$visitId', data: data);
  }

  Future<Map<String, dynamic>> getVisitPlanDetails(int visitId) async {
    try {
      final response = await _api.dio.get('/api/Visits/plans/$visitId/details');
      return _extractMap(response.data);
    } catch (_) {
      final response = await _api.dio.get('/Visits/plans/$visitId/details');
      return _extractMap(response.data);
    }
  }

  Future<void> rateVisit({
    required int visitId,
    required int rating,
    String? comment,
  }) async {
    final payloads = <Map<String, dynamic>>[
      {
        'visit_id': visitId,
        'rating': rating,
        if (comment != null && comment.isNotEmpty) 'comment': comment,
      },
      {
        'VisitId': visitId,
        'Rating': rating,
        if (comment != null && comment.isNotEmpty) 'Comment': comment,
      },
    ];
    final paths = ['/Visits/rating', '/api/Visits/rating'];
    Object? lastError;
    for (final path in paths) {
      for (final payload in payloads) {
        try {
          await _api.dio.post(path, data: payload);
          return;
        } catch (e) {
          lastError = e;
        }
      }
    }
    if (lastError != null) throw lastError;
  }

  Future<void> rateOrderVisit({
    required int visitId,
    required int efficiencyOfWork,
    required int operatorPoliteness,
    required int deliverySpeed,
    required String comment,
  }) async {
    await _api.dio.post(
      '/Visits/rating',
      data: {
        'visit_id': visitId,
        'efficiency_of_work': efficiencyOfWork,
        'operator_politeness': operatorPoliteness,
        'delivery_speed': deliverySpeed,
        'comment': comment,
      },
    );
  }

  Future<List<Map<String, dynamic>>> getOrderStatusTracker(int visitId) async {
    final response = await _api.dio.get('/orders/$visitId/status-tracker');
    final body = response.data;
    final rows = body is Map
        ? (body['result'] ?? body['data'] ?? body['items'])
        : body;
    if (rows is! List) return const [];
    return rows
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList(growable: false);
  }

  Future<List<Map<String, dynamic>>> getVisitedDoctorsByOrganization(
    int organizationId,
  ) async {
    final rows = await _getListAny([
      '/Visits/organization/$organizationId/visited-doctors',
      '/api/Visits/organization/$organizationId/visited-doctors',
    ]);
    return rows
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Future<List<Map<String, dynamic>>> getDoctorsSync({int? syncId}) async {
    return getDoctorsSyncBatched(syncId: syncId);
  }

  Future<List<Map<String, dynamic>>> getDoctorsSyncBatched({
    int? syncId,
    int batchSize = 1000,
    bool collectRows = true,
    FutureOr<void> Function(
      List<Map<String, dynamic>> doctors,
      int loadedCount,
      int cursor,
    )?
    onBatch,
  }) async {
    try {
      return await _getDoctorsSyncBatchedFromPaths(
        const [
          '/dict/doctors/sync',
          '/dict/Doctors/sync',
          '/Doctors/sync',
          '/api/Doctors/sync',
        ],
        syncId: syncId,
        batchSize: batchSize,
        collectRows: collectRows,
        onBatch: onBatch,
      );
    } catch (_) {
      if (syncId != null) rethrow;
      return getDoctorsDictionary();
    }
  }

  Future<List<Map<String, dynamic>>> _getDoctorsSyncBatchedFromPaths(
    List<String> paths, {
    int? syncId,
    required int batchSize,
    required bool collectRows,
    FutureOr<void> Function(
      List<Map<String, dynamic>> doctors,
      int loadedCount,
      int cursor,
    )?
    onBatch,
  }) async {
    Object? lastError;
    for (final path in paths) {
      try {
        return await _getDoctorsSyncBatchedFromPath(
          path,
          syncId: syncId,
          batchSize: batchSize,
          collectRows: collectRows,
          onBatch: onBatch,
        );
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError != null) throw lastError;
    return const <Map<String, dynamic>>[];
  }

  Future<List<Map<String, dynamic>>> _getDoctorsSyncBatchedFromPath(
    String path, {
    int? syncId,
    required int batchSize,
    required bool collectRows,
    FutureOr<void> Function(
      List<Map<String, dynamic>> doctors,
      int loadedCount,
      int cursor,
    )?
    onBatch,
  }) async {
    final out = <Map<String, dynamic>>[];
    var cursor = syncId ?? 0;
    var loaded = 0;

    for (var guard = 0; guard < 500; guard++) {
      final response = await _api.dio.get(
        path,
        queryParameters: {'sync_id': cursor, 'batch_size': batchSize},
      );
      final data = response.data;
      final rawRows = _extractList(data);
      if (rawRows.isEmpty) break;

      final doctors = rawRows
          .map(_mapDoctor)
          .whereType<Map<String, dynamic>>()
          .toList();
      loaded += doctors.length;
      if (collectRows) out.addAll(doctors);

      final responseCursor = data is Map<String, dynamic>
          ? _toInt(
              data['max_sync_id'] ??
                  data['maxSyncId'] ??
                  data['last_sync_id'] ??
                  data['lastSyncId'],
            )
          : null;
      final rowsCursor = doctors
          .map((row) => _toInt(row['sync_id']))
          .whereType<int>()
          .fold<int>(cursor, (max, value) => value > max ? value : max);
      final nextCursor = [
        cursor,
        responseCursor ?? 0,
        rowsCursor,
      ].fold<int>(0, (max, value) => value > max ? value : max);

      await onBatch?.call(doctors, loaded, nextCursor);
      if (nextCursor <= cursor || rawRows.length < batchSize) break;
      cursor = nextCursor;
    }

    return out;
  }

  Future<List<Map<String, dynamic>>> getDoctorsDictionary({
    int? regionId,
    int startPage = 1,
    int initialLoadedCount = 0,
    void Function(
      int currentPage,
      int? totalPages,
      int loadedCount,
      int? totalCount,
    )?
    onPage,
    FutureOr<void> Function(
      List<Map<String, dynamic>> doctors,
      int currentPage,
      int? totalPages,
      int loadedCount,
      int? totalCount,
    )?
    onRows,
  }) async {
    final rows = await _getListAnyPaged(
      ['/api/dict/Doctors', '/dict/Doctors'],
      queryParameters: {'region_id': ?regionId, 'batch_size': 1000},
      startPage: startPage,
      initialLoadedCount: initialLoadedCount,
      onPage: onPage,
      onPageItems: onRows == null
          ? null
          : (items, currentPage, totalPages, loadedCount, totalCount) async {
              final mapped = items
                  .map(_mapDoctor)
                  .whereType<Map<String, dynamic>>()
                  .toList();
              if (mapped.isNotEmpty) {
                await onRows(
                  mapped,
                  currentPage,
                  totalPages,
                  loadedCount,
                  totalCount,
                );
              }
            },
    );
    return rows.map(_mapDoctor).whereType<Map<String, dynamic>>().toList();
  }

  Future<int?> getDoctorsDictionaryTotal({int? regionId}) async {
    Object? lastError;
    for (final path in ['/api/dict/Doctors', '/dict/Doctors']) {
      try {
        final response = await _api.dio.get(
          path,
          queryParameters: {
            'region_id': ?regionId,
            'batch_size': 1000,
            'page': 1,
          },
        );
        final data = response.data;
        if (data is Map<String, dynamic> && data['page'] is Map) {
          final pageInfo = Map<String, dynamic>.from(data['page'] as Map);
          return _toInt(
            pageInfo['total_items'] ??
                pageInfo['total_count'] ??
                pageInfo['total'] ??
                pageInfo['count'],
          );
        }
        final list = _extractList(data);
        if (list.isNotEmpty) return list.length;
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError != null) throw lastError;
    return null;
  }

  Future<List<Map<String, dynamic>>> getOrganizationsDictionary() async {
    final rows = await _getListAnyWithQuery(
      ['/api/dict/Organizations', '/dict/Organizations'],
      queryParameters: {'_no_limit': true},
    );
    return rows.map(_mapOrg).whereType<Map<String, dynamic>>().toList();
  }

  /// Loads the authoritative relationship flags for one organisation.
  ///
  /// The list/sync payload can be stale or omit fields that are important on
  /// the detail screen. Keep this request narrow so opening a card does not
  /// trigger a full organisations refresh.
  Future<Map<String, dynamic>?> getOrganizationById(int organizationId) async {
    final rows = await _getListAnyWithQuery(
      ['/api/dict/organizations', '/dict/organizations'],
      queryParameters: {'org_id': organizationId},
    );
    final mapped = rows.map(_mapOrg).whereType<Map<String, dynamic>>();
    for (final row in mapped) {
      if (_toInt(row['id']) == organizationId) return row;
    }
    return null;
  }

  Future<List<Map<String, dynamic>>> getDoctorOrganisationRelations({
    int? syncId,
  }) async {
    final rows = await _getListAnyWithQuery(
      ['/api/dict/Doctors/relations/sync', '/Doctors/relations/sync'],
      queryParameters: {'sync_id': ?syncId},
    );
    return rows
        .whereType<Map>()
        .map((raw) {
          final m = Map<String, dynamic>.from(raw);
          final doctorId = _toInt(m['doctor_id']);
          final organisationId = _toInt(
            m['organization_id'] ?? m['organisation_id'] ?? m['org_id'],
          );
          if (doctorId == null || doctorId <= 0 || organisationId == null) {
            return null;
          }
          return <String, dynamic>{
            'doctor_id': doctorId,
            'organisation_id': organisationId,
            'sync_id': _toInt(m['sync_id']),
            'raw_json': jsonEncode(m),
          };
        })
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  Future<List<Map<String, dynamic>>> getOrganizationsNearby({
    required double latitude,
    required double longitude,
    List<int>? typeIds,
    int? radius,
  }) async {
    final debug = await getOrganizationsNearbyDebug(
      latitude: latitude,
      longitude: longitude,
      typeIds: typeIds,
      radius: radius,
    );
    return debug.organizations;
  }

  Future<List<Map<String, dynamic>>> getOrganizationsRankedByLocationAll({
    required double latitude,
    required double longitude,
    List<int>? typeIds,
  }) async {
    final rows = await _getListAnyWithQuery(
      ['/api/dict/Organizations/find', '/dict/Organizations/find'],
      queryParameters: {
        'latitude': latitude,
        'longitude': longitude,
        '_no_limit': true,
        if (typeIds != null && typeIds.isNotEmpty) 'type_id': typeIds,
      },
    );
    return rows.map(_mapOrg).whereType<Map<String, dynamic>>().toList();
  }

  Future<List<Map<String, dynamic>>> getOrganizationsAll({
    List<int>? typeIds,
    String? query,
  }) async {
    final attempts = <Map<String, dynamic>>[
      {
        'path': '/api/dict/Organizations/find',
        'params': {
          '_no_limit': true,
          if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
          if (typeIds != null && typeIds.isNotEmpty) 'type_id': typeIds,
        },
      },
      {
        'path': '/api/dict/Organizations',
        'params': {
          '_no_limit': true,
          if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
          if (typeIds != null && typeIds.isNotEmpty) 'type_id': typeIds,
        },
      },
      {
        'path': '/api/dict/Organizations/find',
        'params': {
          if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
        },
      },
      {
        'path': '/api/dict/Organizations',
        'params': {
          if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
        },
      },
    ];

    Object? lastError;
    for (final attempt in attempts) {
      final rawPath = attempt['path'] as String;
      final params = Map<String, dynamic>.from(attempt['params'] as Map);
      for (final prefix in ['']) {
        try {
          final response = await _api.dio.get(
            '$prefix$rawPath',
            queryParameters: params,
          );
          final rows = _extractList(response.data);
          final mapped = rows
              .map(_mapOrg)
              .whereType<Map<String, dynamic>>()
              .toList();
          if (mapped.isNotEmpty) return mapped;
        } catch (e) {
          lastError = e;
        }
      }
    }
    if (lastError != null) {
      throw lastError;
    }
    return const <Map<String, dynamic>>[];
  }

  Future<List<Map<String, dynamic>>> searchOrganizations({
    required String query,
    List<int>? typeIds,
    bool global = false,
    int page = 1,
  }) async {
    final debug = await searchOrganizationsDebug(
      query: query,
      typeIds: typeIds,
      global: global,
      page: page,
    );
    return debug.organizations;
  }

  Future<SearchOrganizationsDebugResult> searchOrganizationsDebug({
    required String query,
    List<int>? typeIds,
    bool global = false,
    int page = 1,
  }) async {
    final encoded = Uri.encodeComponent(query.trim());
    final attempts = <({String path, Map<String, dynamic> params})>[
      (
        path: '/api/dict/Organizations/find/$encoded',
        params: {
          'page': page,
          '_no_limit': true,
          'global': global,
          if (typeIds != null && typeIds.isNotEmpty) 'type_id': typeIds,
        },
      ),
      (
        path: '/api/dict/Organizations/find',
        params: {
          'q': query,
          'page': page,
          '_no_limit': true,
          'global': global,
          if (typeIds != null && typeIds.isNotEmpty) 'type_id': typeIds,
        },
      ),
      (
        path: '/api/dict/Organizations',
        params: {
          'q': query,
          'page': page,
          '_no_limit': true,
          'global': global,
          if (typeIds != null && typeIds.isNotEmpty) 'type_id': typeIds,
        },
      ),
    ];

    Object? lastError;
    Map<String, dynamic>? lastOkDebug;
    for (final attempt in attempts) {
      for (final prefix in ['']) {
        final path = '$prefix${attempt.path}';
        try {
          final response = await _api.dio.get(
            path,
            queryParameters: attempt.params,
          );
          final rows = _extractList(response.data);
          final mapped = rows
              .map(_mapOrg)
              .whereType<Map<String, dynamic>>()
              .toList();
          final currentDebug = {
            'ok': true,
            'path': path,
            'status': response.statusCode,
            'query': attempt.params,
            'mapped_count': mapped.length,
          };
          if (mapped.isNotEmpty) {
            return SearchOrganizationsDebugResult(
              organizations: mapped,
              debug: currentDebug,
            );
          }
          lastOkDebug = currentDebug;
        } catch (e) {
          lastError = e;
        }
      }
    }
    if (lastOkDebug != null) {
      return SearchOrganizationsDebugResult(
        organizations: const [],
        debug: {
          ...lastOkDebug,
          'ok': false,
          'reason': 'all_attempts_returned_empty',
          if (lastError != null) 'last_error': '$lastError',
        },
      );
    }
    return SearchOrganizationsDebugResult(
      organizations: const [],
      debug: {
        'ok': false,
        'error': '$lastError',
        'query': query,
        'global': global,
      },
    );
  }

  Future<NearbySearchDebugResult> getOrganizationsNearbyDebug({
    required double latitude,
    required double longitude,
    List<int>? typeIds,
    int? radius,
  }) async {
    final typeParam = (typeIds != null && typeIds.length == 1)
        ? typeIds.first
        : typeIds;
    final query = {
      'latitude': latitude,
      'longitude': longitude,
      'top': 100,
      'type_id': ?typeParam,
      'radius': ?radius,
    };
    final body = {
      'latitude': latitude,
      'longitude': longitude,
      if (typeIds != null && typeIds.isNotEmpty) 'type_id': typeIds,
      'radius': ?radius,
    };
    final getPaths = [
      '/api/dict/Organizations/find-around',
      '/dict/Organizations/find-around',
      '/api/dict/Organizations/find',
      '/dict/Organizations/find',
    ];
    final postPaths = [
      '/api/dict/Organizations/find',
      '/dict/Organizations/find',
    ];

    List<Map<String, dynamic>>? getMapped;
    Map<String, dynamic> getResponse = {'ok': false, 'method': 'GET'};
    Object? getError;
    for (final path in getPaths) {
      try {
        final response = await _api.dio.get(path, queryParameters: query);
        final rows = _extractList(response.data);
        getMapped = rows
            .map(_mapOrg)
            .whereType<Map<String, dynamic>>()
            .toList();
        getResponse = {
          'ok': true,
          'method': 'GET',
          'path': path,
          'status': response.statusCode,
          'query': query,
          'response': response.data,
          'mapped_count': getMapped.length,
        };
        break;
      } catch (e) {
        getError = e;
      }
    }
    if (getMapped == null) {
      getResponse = {
        'ok': false,
        'method': 'GET',
        'query': query,
        'error': '$getError',
      };
    }

    List<Map<String, dynamic>>? postMapped;
    Map<String, dynamic> postResponse = {'ok': false, 'method': 'POST'};
    Object? postError;
    for (final path in postPaths) {
      try {
        final response = await _api.dio.post(path, data: body);
        final rows = _extractList(response.data);
        postMapped = rows
            .map(_mapOrg)
            .whereType<Map<String, dynamic>>()
            .toList();
        postResponse = {
          'ok': true,
          'method': 'POST',
          'path': path,
          'status': response.statusCode,
          'request': body,
          'response': response.data,
          'mapped_count': postMapped.length,
        };
        break;
      } catch (e) {
        postError = e;
      }
    }
    if (postMapped == null) {
      postResponse = {
        'ok': false,
        'method': 'POST',
        'request': body,
        'error': '$postError',
      };
    }

    final chosen = (getMapped != null && getMapped.isNotEmpty)
        ? getMapped
        : (postMapped ?? getMapped ?? <Map<String, dynamic>>[]);

    return NearbySearchDebugResult(
      organizations: chosen,
      getResponse: getResponse,
      postResponse: postResponse,
    );
  }

  Future<List<Map<String, dynamic>>> getOrganizationsSync({
    int? syncId,
    int? regionId,
  }) async {
    final rows = await _getListAnyWithQuery(
      ['/api/dict/Organizations/sync', '/dict/Organizations/sync'],
      queryParameters: {'sync_id': ?syncId, 'region_id': ?regionId},
    );
    return rows.map(_mapOrg).whereType<Map<String, dynamic>>().toList();
  }

  Future<List<Map<String, dynamic>>> getDrugsSync({int? syncId}) async {
    try {
      final rows = await _getListAnyWithQuery(
        ['/Drugs/sync', '/api/Drugs/sync'],
        queryParameters: {'sync_id': ?syncId},
      );
      return rows.map(_mapDrug).whereType<Map<String, dynamic>>().toList();
    } catch (_) {
      final rows = await _getListAny([
        '/api/dict/Drugs',
        '/dict/Drugs',
        '/api/dict/drugs/bindings',
      ]);
      return rows.map(_mapDrug).whereType<Map<String, dynamic>>().toList();
    }
  }

  Future<String> debugGetStockPriceListRaw() async {
    // binding_id=109 (drug binding from /api/dict/drugs/bindings)
    const bindingId = 109;
    final endpoints = [
      '/api/Documents/by-drug/$bindingId',
      '/api/documents/by-drug/$bindingId',
      '/api/Documents',
    ];
    final buf = StringBuffer();
    for (final path in endpoints) {
      try {
        final response = await _api.dio.get(path);
        final data = response.data;
        final isHtml = data is String && data.trimLeft().startsWith('<');
        if (isHtml) {
          buf.writeln('✗ $path  [${response.statusCode}] → HTML (not API)');
          continue;
        }
        buf.writeln('✓ $path  [${response.statusCode}]');
        if (data is List) {
          buf.writeln('  List[${data.length}]');
          if (data.isNotEmpty) {
            buf.writeln(
              '  First item keys: ${(data.first as Map?)?.keys.toList()}',
            );
            buf.writeln('  First item: ${jsonEncode(data.first)}');
          }
        } else if (data is Map) {
          buf.writeln('  Map keys: ${data.keys.toList()}');
          final preview = jsonEncode(data);
          buf.writeln(
            '  ${preview.length > 500 ? preview.substring(0, 500) : preview}',
          );
        } else {
          buf.writeln('  $data');
        }
        buf.writeln();
      } catch (e) {
        buf.writeln('✗ $path  error: $e');
      }
    }
    return buf.toString();
  }

  Future<List<Drug>> getStockPriceListDrugs({
    int? organizationId,
    String? query,
  }) async {
    // The order catalogue is rebuilt from this response, so a server-side page
    // limit would quietly drop drugs from бронь — ask for the full list.
    final search = query?.trim();
    final rows = await _getListAnyWithQuery(
      [
        '/stock/price-list',
        '/Stock/price-list',
        '/api/stock/price-list',
        '/api/Stock/price-list',
      ],
      queryParameters: {
        '_no_limit': true,
        'org_id': ?organizationId,
        'q': ?(search == null || search.isEmpty ? null : search),
      },
    );

    if (rows.isNotEmpty && kDebugMode) {
      debugPrint(
        '[PriceList] first row keys: ${(rows.first as Map?)?.keys.toList()}',
      );
      debugPrint('[PriceList] first row: ${rows.first}');
    }
    final result = <Drug>[];
    for (final raw in rows) {
      if (raw is! Map) continue;
      final m = Map<String, dynamic>.from(raw);
      final drugMap = m['drug'] is Map
          ? Map<String, dynamic>.from(m['drug'] as Map)
          : const <String, dynamic>{};
      final producerMap = m['producer'] is Map
          ? Map<String, dynamic>.from(m['producer'] as Map)
          : const <String, dynamic>{};

      // Keep binding, dictionary-drug, and stock-row identifiers distinct.
      // Documents use the binding ID; order lines use the dictionary ID.
      final bindingId = _toInt(drugMap['id']);
      final dictionaryId = _toInt(drugMap['drug_id']) ?? bindingId;
      final id = bindingId;
      final name = _toString(drugMap['name']) ?? _toString(m['name']);
      if (id == null || name == null || name.isEmpty) continue;

      // sale_price can be 0 (not null) — fall back to base_price
      final salePrice = _toDouble(m['sale_price']);
      final price = (salePrice != null && salePrice > 0)
          ? salePrice
          : (_toDouble(m['base_price']) ?? _toDouble(drugMap['price']) ?? 0);
      final remainsAmount = _toInt(m['remains_amount']);
      final availableAmount = remainsAmount != null && remainsAmount != 0
          ? remainsAmount
          : (_toInt(m['actual_balance']) ?? 0);

      result.add(
        Drug(
          id: id,
          name: name,
          manufacturer:
              _toString(producerMap['name']) ??
              _toString(m['manufacturer']) ??
              '',
          serialNumber: _toString(
            m['serial_no'] ?? m['series'] ?? m['serial_number'],
          ),
          expiryDate: _toString(m['expire_date'] ?? m['expiry_date']),
          price: price,
          // Main warehouse balance is separate. For available stock the web
          // uses remains_amount || actual_balance || 0, so numeric zero falls
          // through to actual_balance.
          mainStock: _toInt(m['balance_on_main_storage'] ?? m['main_stock']),
          stock: availableAmount,
          remainsStock: availableAmount,
          documentsCount: 0,
          // income_detailing_id is needed when creating a Бронь order.
          currentStockId: _toInt(m['income_detailing_id']),
          bindingDrugId: _toInt(drugMap['id']),
          dictionaryDrugId: dictionaryId,
          imageUrl: _drugImageUrl(drugMap),
          unitsPerPackage: _toInt(
            drugMap['units_per_package'] ?? m['units_per_package'],
          ),
          hasListPrice: salePrice != null && salePrice > 0,
        ),
      );
    }
    return result;
  }

  /// Full drug catalogue from /api/dict/drugs/bindings.
  /// This is what the web uses for ЛПУ-detailing and the pharmacy фармкружок —
  /// it lists every drug binding regardless of stock, unlike the price-list
  /// (which only returns drugs currently in a warehouse). Bindings carry no
  /// price/stock, so callers must merge price-list data on top where needed.
  Future<List<Drug>> getDrugsBindings() async {
    final rows = await _getListAny([
      '/api/dict/drugs/bindings',
      '/dict/drugs/bindings',
      '/api/dict/Drugs/bindings',
    ]);

    final seen = <int>{};
    final result = <Drug>[];
    for (final raw in rows) {
      if (raw is! Map) continue;
      final m = Map<String, dynamic>.from(raw);
      final drugMap = m['drug'] is Map
          ? Map<String, dynamic>.from(m['drug'] as Map)
          : const <String, dynamic>{};
      final producerMap = m['producer'] is Map
          ? Map<String, dynamic>.from(m['producer'] as Map)
          : const <String, dynamic>{};

      // Top-level `id` is the binding id — the value the server expects in
      // talked_about_drugs[].drug_id. `drug.id` is the dict drug_id.
      final id = _toInt(m['id']);
      final name = _toString(drugMap['name']) ?? _toString(m['name']);
      if (id == null || name == null || name.isEmpty) continue;
      if (seen.contains(id)) continue;
      seen.add(id);

      result.add(
        Drug(
          id: id,
          name: name,
          manufacturer: _toString(producerMap['name']) ?? '',
          price: 0,
          bindingDrugId: id,
          imageUrl: _drugImageUrl(drugMap),
        ),
      );
    }
    return result;
  }

  /// Fetches all drug documents from KBase API (paginated).
  /// Returns list of drug_materials rows ready to insert into DB.
  /// Also returns a map of drugId → documentsCount.
  Future<
    ({
      List<Map<String, dynamic>> materials,
      Map<int, int> counts,
      Map<int, String> drugNames,
    })
  >
  getDrugDocuments({int? companyId}) async {
    final materials = <Map<String, dynamic>>[];
    final counts = <int, int>{};
    final drugNames = <int, String>{};
    int page = 1;
    bool hasMore = true;
    while (hasMore) {
      final response = await _api.dio.get(
        '/api/Documents',
        queryParameters: {
          'page': page,
          'page_size': 50,
          'company_id': ?companyId,
        },
      );
      final data = response.data;
      if (data is! Map || data['result'] is! List) {
        throw FormatException('Invalid documents response on page $page');
      }
      final resultList = data['result'] as List;
      for (final item in resultList) {
        if (item is! Map) continue;
        final drugMap = item['drug'] is Map ? item['drug'] as Map : null;
        if (drugMap == null) continue;
        final drugId = _toInt(drugMap['id']);
        if (drugId == null) continue;
        final drugName = _toString(drugMap['name']);
        if (drugName != null && drugName.isNotEmpty) {
          drugNames[drugId] = drugName;
        }
        final docs = item['documents'];
        if (docs is! List) continue;
        counts[drugId] = (counts[drugId] ?? 0) + docs.length;
        for (final doc in docs) {
          if (doc is! Map) continue;
          final fileUid = _toString(doc['file_uid']);
          final fileUrl = _toString(doc['file_url'] ?? doc['url']);
          materials.add({
            'drug_id': drugId,
            'title': _toString(doc['title'] ?? doc['file_name']) ?? '',
            // The documented download contract is file_uid ->
            // /files/download/{file_uid}. Keep file_url only as a fallback
            // for older API rows that do not expose the UID.
            'local_path': fileUid == null
                ? fileUrl
                : '/files/download/${Uri.encodeComponent(fileUid)}',
            'file_type': _toString(doc['document_type_name']),
            'description': _toString(doc['description']),
            'uploaded_at': _toString(doc['date_of_creation']),
            'is_mandatory': (_toBool(doc['must_see']) == true) ? 1 : 0,
            'raw_json': jsonEncode(doc),
          });
        }
      }
      final pageInfo = data['page'];
      if (pageInfo is! Map || pageInfo['has_next_page'] is! bool) {
        throw FormatException('Invalid documents pagination on page $page');
      }
      hasMore = pageInfo['has_next_page'] as bool;
      if (hasMore && resultList.isEmpty) {
        throw FormatException(
          'Empty documents page $page before the last page',
        );
      }
      page++;
    }
    return (materials: materials, counts: counts, drugNames: drugNames);
  }

  /// Loads the current agent's server-side cart from GET /api/Cart.
  /// Returns a list of [CartItemSnapshot]-compatible maps.
  Future<List<Map<String, dynamic>>> getServerCart() async {
    final resp = await _api.dio.get('/api/Cart');
    final carts = _extractList(resp.data);
    final result = <Map<String, dynamic>>[];
    for (final cart in carts) {
      if (cart is! Map) continue;
      final c = Map<String, dynamic>.from(cart);
      final org = c['organization'] is Map
          ? Map<String, dynamic>.from(c['organization'] as Map)
          : const <String, dynamic>{};
      final pharmacyId = _toInt(org['id']);
      final pharmacyName = _toString(org['name']) ?? '';
      final createdAt =
          _toString(c['date_of_creation']) ?? DateTime.now().toIso8601String();
      final isWholesaler = _toBool(c['is_wholesaler']);
      final items = c['items'];
      if (items is! List) continue;
      for (final item in items) {
        if (item is! Map) continue;
        final it = Map<String, dynamic>.from(item);
        final stock = it['current_stock'] is Map
            ? Map<String, dynamic>.from(it['current_stock'] as Map)
            : const <String, dynamic>{};
        final binding = stock['drug_binding'] is Map
            ? Map<String, dynamic>.from(stock['drug_binding'] as Map)
            : const <String, dynamic>{};
        final drug = binding['drug'] is Map
            ? Map<String, dynamic>.from(binding['drug'] as Map)
            : const <String, dynamic>{};
        final producer = binding['producer'] is Map
            ? Map<String, dynamic>.from(binding['producer'] as Map)
            : const <String, dynamic>{};
        final drugId = _toInt(binding['binding_id']) ?? _toInt(binding['id']);
        if (drugId == null) continue;
        result.add({
          'cart_item_id': _toInt(it['id']),
          'drug_id': drugId,
          'name': _toString(drug['name']) ?? '',
          'manufacturer': _toString(producer['name']) ?? '',
          'price': (_toDouble(it['sale_price']) ?? 0.0),
          'serial_number': null,
          'expiry_date': _toString(stock['expire_date']),
          'main_stock': _toInt(stock['actual_balance'] ?? stock['amount']),
          'stock': _toInt(stock['amount']),
          'remains_stock': _toInt(stock['amount']),
          'quantity': _toInt(it['amount']) ?? 1,
          'pharmacy_id': pharmacyId,
          'pharmacy_name': pharmacyName,
          'added_at': createdAt,
          'cart_id': _toInt(c['id']),
          'prepayment_percent': _toInt(
            c['prepayment_percent'] ?? c['prepayment'],
          ),
          'buyer_type':
              _toInt(c['buyer_type']) ??
              (isWholesaler == null ? null : (isWholesaler ? 1 : 0)),
          'margin_id': _toInt(c['margin_id']),
          'payment_variant_id': _toInt(c['payment_variant_id']),
          'margin_percent': _toInt(c['margin_percent']),
          'contract_id': _toInt(c['contract_id']),
          // current_stock_id = income_detailing_id — needed for Бронь order creation.
          'current_stock_id': _toInt(stock['current_stock_id']),
          // The Visits API expects the binding id as drugs[].drug_id.
          'binding_drug_id': drugId,
          'image_url': _drugImageUrl(drug),
        });
      }
    }
    return result;
  }

  Future<void> saveServerCart(Map<String, dynamic> payload) async {
    try {
      await _api.dio.post('/api/Cart', data: payload);
    } catch (_) {
      await _api.dio.post('/Cart', data: payload);
    }
  }

  /// Deletes the server-side cart with the given [cartId].
  Future<void> clearServerCart(int cartId) async {
    try {
      await _api.dio.delete('/api/Cart/$cartId');
    } catch (_) {
      // Try without trailing id as fallback.
      await _api.dio.delete('/api/Cart');
    }
  }

  Future<void> deleteServerCartItem(int cartItemId) async {
    await _api.dio.delete('/api/cart/items/$cartItemId');
  }

  Future<List<Map<String, dynamic>>> getVisitHistoryOrders() async {
    final rows = await _getListAnyPaged(
      ['/api/Visits/history/orders', '/Visits/history/orders'],
      queryParameters: {'_no_limit': true},
    );
    return rows.map(_mapVisit).whereType<Map<String, dynamic>>().toList();
  }

  Future<Map<String, dynamic>?> getVisitHistoryOrderById(int visitId) async {
    final rows = await getVisitHistoryOrders();
    for (final row in rows) {
      final id = _toInt(row['remote_id'] ?? row['id']);
      if (id == visitId) return row;
    }
    return null;
  }

  Future<Map<String, dynamic>?> getLatestOrderDefaultsForOrganization(
    int organizationId,
  ) async {
    final response = await _api.dio.get(
      '/api/Orders',
      queryParameters: const {'page': 1, 'page_size': 100},
    );
    final data = response.data;
    if (data is! Map<String, dynamic>) return null;
    final result = data['result'];
    if (result is! List) return null;
    Map<String, dynamic>? weakFallback;
    for (final item in result) {
      if (item is! Map) continue;
      final m = Map<String, dynamic>.from(item);
      final org = m['organization'] is Map
          ? Map<String, dynamic>.from(m['organization'] as Map)
          : const <String, dynamic>{};
      final orgId = _toInt(m['organization_id'] ?? org['organization_id']);
      if (orgId != organizationId) continue;
      final visitType = _toInt(m['visit_type']);
      if (visitType != null && visitType != 1) continue;
      final defaults = {
        'payment_variant_id': _toInt(m['payment_variant_id']),
        'margin_id': _toInt(m['margin_id']),
        'contract_id': _toInt(m['contract_id']),
        'is_wholesaler': _toBool(m['is_wholesaler']) ?? false,
        'prepayment_percent': _toInt(m['prepayment_percent']),
      };
      // Keep first matching row as weak fallback (even if incomplete),
      // but prefer the latest row that has full pricing defaults.
      weakFallback ??= defaults;
      final hasPricingDefaults =
          defaults['payment_variant_id'] != null &&
          defaults['margin_id'] != null &&
          defaults['prepayment_percent'] != null;
      if (hasPricingDefaults) return defaults;
    }
    return weakFallback;
  }

  Future<List<Map<String, dynamic>>> getVisitHistoryRemnant() async {
    final rows = await _getListAnyPaged(
      ['/api/Visits/history/remnant', '/Visits/history/remnant'],
      queryParameters: {'_no_limit': true},
    );
    return rows.map(_mapVisit).whereType<Map<String, dynamic>>().toList();
  }

  Future<Map<String, dynamic>?> getVisitHistoryRemnantById(int visitId) async {
    final rows = await getVisitHistoryRemnant();
    for (final row in rows) {
      final id = _toInt(row['remote_id'] ?? row['id']);
      if (id == visitId) return row;
    }
    return null;
  }

  Future<List<Map<String, dynamic>>> getVisitHistoryGeneral() async {
    final rows = await _getListAnyPaged(
      ['/api/Visits/history', '/Visits/history'],
      queryParameters: {'_no_limit': true},
    );
    return rows
        .map(_mapVisit)
        .whereType<Map<String, dynamic>>()
        .map(
          (e) => <String, dynamic>{
            ...e,
            if ((e['visit_type'] as String?) == null ||
                (e['visit_type'] as String?)?.isEmpty == true)
              'visit_type': 'lpu',
          },
        )
        .toList();
  }

  Future<void> sendFeedback({
    required String message,
    required List<String> photoPaths,
  }) async {
    final files = <MultipartFile>[];
    for (final path in photoPaths) {
      if (path.isEmpty) continue;
      final f = File(path);
      if (!await f.exists()) {
        throw FileSystemException('Feedback photo is missing', path);
      }
      files.add(await MultipartFile.fromFile(path));
    }

    final formData = FormData.fromMap({'Message': message, 'Photos': files});
    await _api.dio.post('/api/Feedback', data: formData);
  }

  Future<List<dynamic>> _getList(
    String path, {
    Map<String, dynamic>? queryParameters,
  }) async {
    final response = await _api.dio.get(path, queryParameters: queryParameters);
    final data = response.data;
    if (data is String && data.trimLeft().startsWith('<')) {
      throw const FormatException('Expected JSON but received HTML');
    }
    return _extractList(data);
  }

  Future<List<dynamic>> _getListAny(List<String> paths) async {
    Object? lastError;
    for (final path in paths) {
      try {
        return await _getList(path);
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError != null) throw lastError;
    return const <dynamic>[];
  }

  Future<List<dynamic>> _getListAnyWithQuery(
    List<String> paths, {
    Map<String, dynamic>? queryParameters,
  }) async {
    Object? lastError;
    for (final path in paths) {
      try {
        return await _getList(path, queryParameters: queryParameters);
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError != null) throw lastError;
    return const <dynamic>[];
  }

  Future<List<dynamic>> _getListAnyPaged(
    List<String> paths, {
    Map<String, dynamic>? queryParameters,
    int startPage = 1,
    int initialLoadedCount = 0,
    void Function(
      int currentPage,
      int? totalPages,
      int loadedCount,
      int? totalCount,
    )?
    onPage,
    FutureOr<void> Function(
      List<dynamic> rows,
      int currentPage,
      int? totalPages,
      int loadedCount,
      int? totalCount,
    )?
    onPageItems,
  }) async {
    Object? lastError;
    for (final path in paths) {
      try {
        final out = <dynamic>[];
        var page = startPage < 1 ? 1 : startPage;
        var hasMore = true;
        while (hasMore) {
          final qp = <String, dynamic>{...?queryParameters, 'page': page};
          final response = await _api.dio.get(path, queryParameters: qp);
          final data = response.data;
          if (data is String && data.trimLeft().startsWith('<')) {
            throw const FormatException('Expected JSON but received HTML');
          }
          final list = _extractList(data);
          if (list.isEmpty) break;
          out.addAll(list);
          if (data is Map<String, dynamic> && data['page'] is Map) {
            final pageInfo = Map<String, dynamic>.from(data['page'] as Map);
            final hasNext = pageInfo['has_next_page'] == true;
            final totalPages = _toInt(pageInfo['total_pages']) ?? page;
            final totalCount = _toInt(
              pageInfo['count'] ??
                  pageInfo['total_count'] ??
                  pageInfo['total_items'] ??
                  pageInfo['total'] ??
                  pageInfo['items_count'],
            );
            await onPageItems?.call(
              list,
              page,
              totalPages,
              initialLoadedCount + out.length,
              totalCount,
            );
            onPage?.call(
              page,
              totalPages,
              initialLoadedCount + out.length,
              totalCount,
            );
            hasMore = hasNext || page < totalPages;
            page++;
            continue;
          }
          await onPageItems?.call(
            list,
            page,
            null,
            initialLoadedCount + out.length,
            null,
          );
          onPage?.call(page, null, initialLoadedCount + out.length, null);
          hasMore = false;
        }
        if (out.isNotEmpty) return out;
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError != null) throw lastError;
    return const <dynamic>[];
  }

  Future<int> _getCountAny(List<String> paths) async {
    Object? lastError;
    for (final path in paths) {
      try {
        final response = await _api.dio.get(path);
        final data = response.data;
        if (data is num) return data.toInt();
        if (data is List) return data.length;
        if (data is Map<String, dynamic>) {
          final count = _toInt(
            data['count'] ??
                data['total'] ??
                data['value'] ??
                data['result'] ??
                data['data'],
          );
          if (count != null) return count;
          final list = _extractList(data);
          if (list.isNotEmpty) return list.length;
        }
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError != null) throw lastError;
    return 0;
  }

  static String? _extractToken(dynamic data) {
    if (data is String) return data;
    if (data is Map<String, dynamic>) {
      final candidates = <dynamic>[
        data['access_token'],
        data['token'],
        data['jwt'],
      ];

      final result = data['result'];
      if (result is Map<String, dynamic>) {
        candidates.addAll([
          result['access_token'],
          result['token'],
          result['jwt'],
        ]);
      }

      for (final c in candidates) {
        if (c is String && c.isNotEmpty) return c;
      }
    }
    return null;
  }

  static Map<String, dynamic> _extractMap(dynamic data) {
    if (data is Map<String, dynamic>) {
      final result = data['result'];
      if (result is Map<String, dynamic>) return result;
      final payload = data['data'];
      if (payload is Map<String, dynamic>) return payload;
      return data;
    }
    throw const FormatException('Expected JSON object response');
  }

  static List<dynamic> _extractList(dynamic data) {
    if (data is List) return data;

    if (data is Map<String, dynamic>) {
      final keys = ['items', 'data', 'result', 'results', 'rows', 'payload'];
      for (final key in keys) {
        final value = data[key];
        if (value is List) return value;
        if (value is Map<String, dynamic>) {
          for (final nested in keys) {
            final nestedValue = value[nested];
            if (nestedValue is List) return nestedValue;
          }
        }
      }

      for (final value in data.values) {
        if (value is List) return value;
      }
    }

    return const <dynamic>[];
  }

  static Map<String, dynamic>? _mapOrg(dynamic raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);

    final id = _toInt(m['id'] ?? m['organization_id'] ?? m['org_id']);
    final name = _toString(
      m['name_ru'] ??
          m['organization_name_ru'] ??
          m['name'] ??
          m['org_name'] ??
          m['organization_name'],
    );
    if (id == null || name == null || name.isEmpty) return null;

    final typeText = _toString(
      m['type'] ?? m['organization_type'] ?? m['type_name'],
    )?.toLowerCase();
    final typeId = _toInt(m['type_id']);
    final isPharmacy =
        (typeText?.contains('pharm') ?? false) ||
        (typeText?.contains('апт') ?? false) ||
        typeId == 1;
    final isDistributor =
        (typeText?.contains('distributor') ?? false) ||
        (typeText?.contains('дистриб') ?? false) ||
        typeId == 3;

    return {
      'id': id,
      'name': name,
      'address':
          _toString(
            m['address_ru'] ??
                m['location_ru'] ??
                m['address'] ??
                m['location'] ??
                m['address_line'],
          ) ??
          '',
      'type': isPharmacy ? 'pharmacy' : (isDistributor ? 'distributor' : 'lpu'),
      'city': _toString(
        m['city'] ?? m['region_name'] ?? _nestedName(m['region']),
      ),
      'region_id': _toInt(
        m['region_id'] ?? m['regionId'] ?? _nestedId(m['region']),
      ),
      'district': _toString(
        m['district'] ?? m['area'] ?? m['area_name'] ?? _nestedName(m['area']),
      ),
      'area_id': _toInt(m['area_id'] ?? m['areaId'] ?? _nestedId(m['area'])),
      'inn': _toString(m['inn'] ?? m['org_inn']),
      'pinfl': _toString(m['pinfl']),
      'brand': _toString(m['brand']),
      'category': _toString(m['category'] ?? m['category_name'] ?? m['class']),
      'category_id': _toInt(m['category_id']),
      'responsible': _toString(m['responsible_person'] ?? m['responsible']),
      'phone': _toString(
        m['phone'] ?? m['phone_1'] ?? m['phone1'] ?? m['phone_number'],
      ),
      'phone2': _toString(m['phone2']),
      'phone3': _toString(m['phone3']),
      'name_ru': _toString(m['name_ru']),
      'type_id': _toInt(m['type_id']),
      'type_name': _toString(m['type_name']),
      'region_name': _toString(m['region_name'] ?? _nestedName(m['region'])),
      'area_name': _toString(m['area_name'] ?? _nestedName(m['area'])),
      'health_care_facility_type_id': _toInt(m['health_care_facility_type_id']),
      'health_care_facility_type_name': _toString(
        m['health_care_facility_type_name'],
      ),
      'classification_id': _toInt(m['classification_id']),
      'classification_name': _toString(m['classification_name']),
      'med_rep_id': _toInt(m['med_rep_id']),
      'med_rep_name': _toString(m['med_rep_name']),
      'visited': (_toBool(m['visited']) ?? false) ? 1 : 0,
      'is_budget': switch (_toBool(m['is_budget'])) {
        true => 1,
        false => 0,
        null => null,
      },
      'date_create': _toString(m['date_create']),
      'revision_status': _toString(m['revision_status']),
      'latitude': _toDouble(
        m['latitude'] ?? m['lat'] ?? m['geo_lat'] ?? m['y'],
      ),
      'longitude': _toDouble(
        m['longitude'] ?? m['lng'] ?? m['geo_lng'] ?? m['x'],
      ),
      'distance_m': _toDouble(
        m['distance_m'] ?? m['distance'] ?? m['distance_meter'],
      ),
      'is_favorite':
          (_toBool(
                m['is_favorite'] ??
                    m['isFavorite'] ??
                    m['favorite'] ??
                    m['in_favorites'],
              ) ??
              false)
          ? 1
          : 0,
      'updated_at': _toIso(m['updated_at']) ?? DateTime.now().toIso8601String(),
      'sync_id': _toInt(m['sync_id']),
      'is_deleted': _toBool(m['is_deleted']) == true ? 1 : null,
      'raw_json': jsonEncode(m),
    };
  }

  static Map<String, dynamic>? _mapDoctor(dynamic raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);

    final id = _toInt(m['id'] ?? m['doctor_id']);
    final fullName = _toString(
      m['full_name'] ?? m['name'] ?? m['doctor_name'] ?? m['fio'],
    );
    if (id == null || fullName == null || fullName.isEmpty) return null;

    return {
      'id': id,
      'full_name': fullName,
      'specialty': _toString(
        m['specialty'] ?? m['position'] ?? m['doctor_position'],
      ),
      'organisation_id':
          _toInt(m['organisation_id'] ?? m['organization_id'] ?? m['org_id']) ??
          0,
      'is_favorite':
          (_toBool(
                m['is_favorite'] ??
                    m['isFavorite'] ??
                    m['favorite'] ??
                    m['in_favorites'],
              ) ??
              false)
          ? 1
          : 0,
      'category':
          _toString(m['category'] ?? m['category_name'] ?? m['class']) ?? 'C',
      'last_visit_label': _toString(m['last_visit_label']) ?? '',
      'updated_at': _toIso(m['updated_at']) ?? DateTime.now().toIso8601String(),
      'sync_id': _toInt(m['sync_id']),
      'is_deleted': _toBool(m['is_deleted']) == true ? 1 : null,
      'raw_json': jsonEncode(m),
    };
  }

  static dynamic _nestedId(dynamic raw) {
    if (raw is Map) return raw['id'] ?? raw['region_id'] ?? raw['area_id'];
    return null;
  }

  static dynamic _nestedName(dynamic raw) {
    if (raw is Map) return raw['name'] ?? raw['name_ru'] ?? raw['title'];
    return null;
  }

  static Map<String, dynamic>? _mapDrug(dynamic raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);

    final id = _toInt(m['id'] ?? m['drug_id']);
    final name = _toString(m['name'] ?? m['drug_name']);
    if (id == null || name == null || name.isEmpty) return null;

    final producer = m['producer'];
    final producerName = producer is Map
        ? _toString(producer['name'] ?? producer['title'])
        : _toString(producer);

    return {
      'id': id,
      'name': name,
      'manufacturer':
          _toString(m['manufacturer'] ?? m['producer_name']) ??
          producerName ??
          '',
      'price':
          _toDouble(
            m['price'] ??
                m['sale_price'] ??
                m['base_price'] ??
                m['retail_price'] ??
                m['cost'] ??
                m['price_uzs'],
          ) ??
          0,
      'serial_number':
          _toString(
            m['serial_number'] ??
                m['series'] ??
                m['series_number'] ??
                m['serialNo'],
          ) ??
          '',
      'expiry_date':
          _toString(
            m['expiry_date'] ??
                m['expire_date'] ??
                m['expiry'] ??
                m['expired_at'],
          ) ??
          '',
      'main_stock':
          _toInt(
            m['main_stock'] ??
                m['actual_balance'] ??
                m['total_stock'] ??
                m['warehouse_stock'],
          ) ??
          0,
      'stock':
          _toInt(
            m['stock'] ??
                m['remains_stock'] ??
                m['balance'] ??
                m['quantity'] ??
                m['remainder'] ??
                m['unique_counter'],
          ) ??
          0,
      'remains_stock':
          _toInt(
            m['remains_stock'] ??
                m['remains_amount'] ??
                m['stock'] ??
                m['balance'] ??
                m['quantity'] ??
                m['remainder'] ??
                m['unique_counter'],
          ) ??
          0,
      'documents_count': _toInt(m['documents_count'] ?? m['docs_count']) ?? 0,
      'image_url': _drugImageUrl(m),
      'updated_at': _toIso(m['updated_at']) ?? DateTime.now().toIso8601String(),
      'sync_id': _toInt(m['sync_id']),
      'raw_json': jsonEncode(m),
    };
  }

  static Map<String, dynamic>? _mapVisit(dynamic raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);
    final orgMap = m['organization'] is Map
        ? Map<String, dynamic>.from(m['organization'] as Map)
        : const <String, dynamic>{};

    final remoteId = _toInt(m['id'] ?? m['visit_id']);
    final orgId =
        _toInt(
          m['organization_id'] ??
              m['org_id'] ??
              orgMap['organization_id'] ??
              orgMap['id'],
        ) ??
        0;
    final orgName = _toString(
      m['organization_name'] ??
          m['org_name'] ??
          m['organisation_name'] ??
          m['pharmacy_name'] ??
          m['lpu_name'] ??
          orgMap['name'] ??
          orgMap['organization_name'] ??
          orgMap['name_ru'],
    );
    if (orgName == null || orgName.isEmpty) return null;

    final medRep = m['medrep'] is Map
        ? Map<String, dynamic>.from(m['medrep'] as Map)
        : const <String, dynamic>{};
    final doctors = m['doctors'];
    int? doctorId = _toInt(m['doctor_id']);
    String? doctorName = _toString(m['doctor_name']);
    if (doctorName == null && doctors is List && doctors.isNotEmpty) {
      final first = doctors.first;
      if (first is Map) {
        final d = Map<String, dynamic>.from(first);
        doctorId ??= _toInt(d['id'] ?? d['doctor_id']);
        doctorName = _toString(
          d['full_name'] ?? d['doctor_name'] ?? d['name'] ?? d['fio'],
        );
      }
    }
    final typeRaw = _toString(m['visit_type'])?.toLowerCase();
    final formatRaw = _toString(m['visit_format_name'])?.toLowerCase();
    final createdAtIso =
        _toIso(
          m['date_create'] ??
              m['start_date'] ??
              m['created_at'] ??
              m['date'] ??
              m['visit_date'] ??
              m['datetime'],
        ) ??
        DateTime.now().toIso8601String();
    final updatedAtIso =
        _toIso(
          m['end_date'] ??
              m['updated_at'] ??
              m['date_create'] ??
              m['finish_date'] ??
              m['closed_at'] ??
              m['start_date'] ??
              m['created_at'] ??
              m['date'],
        ) ??
        createdAtIso;

    final completeFromBool = _toBool(m['complete']) ?? false;
    final statusRaw = _toString(
      m['status'] ??
          m['status_name'] ??
          m['visit_status_name'] ??
          m['order_status_name'] ??
          m['visit_status'],
    )?.toLowerCase();
    final visitStatusCode = _toInt(m['visit_status']) ?? 0;
    final isCompletedByStatus =
        statusRaw == 'completed' ||
        statusRaw == 'done' ||
        statusRaw == 'success' ||
        statusRaw == 'проведено' ||
        statusRaw == 'проведен' ||
        visitStatusCode == 3;
    final visitType = () {
      if (typeRaw == '4' || typeRaw == 'stock' || typeRaw == 'remnant') {
        return 'stock';
      }
      final hasCircle =
          m['visit_pharm_circle'] != null ||
          (formatRaw?.contains('фармкруж') ?? false);
      if (hasCircle) return 'circle';
      return _fromVisitType(typeRaw);
    }();

    return {
      'remote_id': ?remoteId,
      'org_id': orgId,
      'org_name': orgName,
      'doctor_id': ?doctorId,
      'doctor_name': ?doctorName,
      'visit_type': visitType,
      'status': (completeFromBool || isCompletedByStatus)
          ? 'completed'
          : 'planned',
      'notes': _toString(m['comment']),
      'created_at': createdAtIso,
      'updated_at': updatedAtIso,
      'medical_rep_name': _toString(
        m['medical_rep_name'] ??
            m['medrep_name'] ??
            medRep['name'] ??
            m['assigned_by'] ??
            m['manager_name'],
      ),
      'raw_json': jsonEncode(m),
    };
  }

  static PlannedVisit? _mapPlannedVisit(dynamic raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);
    final local = mapPlannedVisitToLocal(m);
    if (local == null) return null;
    final id = _toInt(local['remote_id']);
    final orgName = _toString(local['org_name']);
    if (id == null || orgName == null) return null;

    return PlannedVisit(
      id: id,
      organisationName: orgName,
      organisationId: _toInt(local['org_id']),
      organisationType: local['org_type'] == 'pharmacy'
          ? OrgType.pharmacy
          : OrgType.lpu,
      doctorIds: _plannedDoctorIds(m),
      doctorName: _toString(local['doctor_name']),
      assignedBy: _toString(local['assigned_by']) ?? '',
      city: _toString(local['city']),
      district: _toString(local['district']),
      date:
          DateTime.tryParse(_toString(local['visit_date']) ?? '') ??
          DateTime.now(),
      status: local['status'] == 'completed'
          ? VisitStatus.completed
          : VisitStatus.planned,
      visitFormat: _toString(local['visit_format']),
    );
  }

  static ManagerOption? _mapManager(dynamic raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);
    final name = _toString(
      m['full_name'] ?? m['name'] ?? m['username'] ?? m['login'],
    );
    if (name == null || name.isEmpty) return null;
    final rawRole = _toString(m['role_name'] ?? m['role']);
    // Only include users with an explicitly set manager-like role.
    if (rawRole == null || rawRole.isEmpty) return null;
    final roleLower = rawRole.toLowerCase();
    final isManager =
        roleLower.contains('менедж') ||
        roleLower.contains('manager') ||
        roleLower.contains('rm') ||
        roleLower.contains('supervisor');
    if (!isManager) return null;
    final role = rawRole;
    final initials = name
        .split(' ')
        .where((p) => p.isNotEmpty)
        .take(2)
        .map((p) => p[0].toUpperCase())
        .join();
    return ManagerOption(
      name: name,
      role: role,
      initials: initials.isEmpty ? '?' : initials,
    );
  }

  static int? _toVisitTypeCode(String type) {
    switch (type) {
      // According to WORKFLOW_AGENT.md:
      // 1 = pharmacy visit (booking + pharm circle), 2 = LPU, 4 = stock.
      case 'order':
      case 'circle':
        return 1;
      case 'lpu':
        return 2;
      case 'stock':
        return 4;
      default:
        return 2;
    }
  }

  static String _fromVisitType(String? typeRaw) {
    if (typeRaw == null || typeRaw.isEmpty) return 'lpu';

    switch (typeRaw) {
      case '1':
      case 'pharmacy':
      case 'order':
        return 'order';
      case 'circle':
      case 'pharmcircle':
        return 'circle';
      case '2':
      case 'lpu':
      case 'presentation':
        return 'lpu';
      case '4':
      case '3':
      case 'stock':
      case 'remnant':
        return 'stock';
      default:
        return 'lpu';
    }
  }

  static String? _toString(dynamic value) {
    if (value == null) return null;
    final s = value.toString().trim();
    return s.isEmpty ? null : s;
  }

  static String? _drugImageUrl(Map<dynamic, dynamic> drug) {
    final photo = drug['photo'];
    if (photo is Map) {
      return _toString(
        photo['small_url'] ??
            photo['middle_url'] ??
            photo['url'] ??
            photo['image_url'],
      );
    }
    return _toString(
      drug['image_url'] ??
          drug['small_url'] ??
          drug['middle_url'] ??
          drug['photo_url'],
    );
  }

  static int? _toInt(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value.toString());
  }

  static String _firstNonEmpty(List<dynamic> values) {
    for (final v in values) {
      if (v == null) continue;
      final s = v.toString().trim();
      if (s.isNotEmpty && s != 'null') return s;
    }
    return '';
  }

  static int? _progressPercent(int current, int? total) {
    if (total == null || total <= 0) return null;
    final normalized = current.clamp(0, total);
    return ((normalized / total) * 100).round().clamp(0, 100);
  }

  static double? _toDouble(dynamic value) {
    if (value == null) return null;
    if (value is double) return value;
    if (value is num) return value.toDouble();
    return double.tryParse(value.toString());
  }

  static bool? _toBool(dynamic value) {
    if (value == null) return null;
    if (value is bool) return value;
    if (value is num) return value != 0;
    final s = value.toString().toLowerCase();
    if (s == 'true' || s == '1') return true;
    if (s == 'false' || s == '0') return false;
    return null;
  }

  static bool? _readGlobalBoolean(dynamic data, String key) {
    if (data is Map) {
      final map = Map<String, dynamic>.from(data);
      if (map.containsKey(key)) return _toBool(map[key]);

      final mapKey = _toString(
        map['key'] ?? map['name'] ?? map['config_key'] ?? map['code'],
      );
      if (mapKey == key) {
        return _toBool(map['value'] ?? map['config_value']);
      }

      for (final wrapperKey in const [
        'result',
        'data',
        'items',
        'results',
        'payload',
      ]) {
        if (!map.containsKey(wrapperKey)) continue;
        final nested = _readGlobalBoolean(map[wrapperKey], key);
        if (nested != null) return nested;
      }
      return null;
    }

    if (data is List) {
      for (final row in data) {
        final value = _readGlobalBoolean(row, key);
        if (value != null) return value;
      }
    }
    return null;
  }

  static String? _toIso(dynamic value) {
    final s = _toString(value);
    if (s == null) return null;
    final dt = DateTime.tryParse(s);
    if (dt != null) return dt.toIso8601String();

    // Common backend format: dd.MM.yyyy or dd.MM.yyyy, HH:mm[:ss]
    final m = RegExp(
      r'^(\d{1,2})\.(\d{1,2})\.(\d{4})(?:[,\s]+(\d{1,2}):(\d{2})(?::(\d{2}))?)?$',
    ).firstMatch(s);
    if (m != null) {
      final day = int.tryParse(m.group(1)!);
      final month = int.tryParse(m.group(2)!);
      final year = int.tryParse(m.group(3)!);
      final hour = int.tryParse(m.group(4) ?? '0') ?? 0;
      final minute = int.tryParse(m.group(5) ?? '0') ?? 0;
      final second = int.tryParse(m.group(6) ?? '0') ?? 0;
      if (day != null && month != null && year != null) {
        return DateTime(
          year,
          month,
          day,
          hour,
          minute,
          second,
        ).toIso8601String();
      }
    }
    return null;
  }
}

class ManagerOption {
  final String name;
  final String role;
  final String initials;

  const ManagerOption({
    required this.name,
    required this.role,
    required this.initials,
  });
}

class RemoteSeedBundle {
  final List<Map<String, dynamic>> orgs;
  final List<Map<String, dynamic>> doctors;
  final List<Map<String, dynamic>> doctorOrgLinks;
  final List<Map<String, dynamic>> drugs;
  final List<Map<String, dynamic>> materials;
  final List<Map<String, dynamic>> visits;
  final List<Map<String, dynamic>> plannedVisits;
  final List<Map<String, dynamic>> favOrgIds;
  final List<Map<String, dynamic>> managers;
  final List<Map<String, dynamic>> dayTypes;
  final Map<String, dynamic>? dailyStats;

  const RemoteSeedBundle({
    required this.orgs,
    required this.doctors,
    this.doctorOrgLinks = const [],
    required this.drugs,
    required this.materials,
    required this.visits,
    this.plannedVisits = const [],
    this.favOrgIds = const [],
    this.managers = const [],
    this.dayTypes = const [],
    this.dailyStats,
  });
}
