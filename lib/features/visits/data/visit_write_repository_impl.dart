import 'dart:convert';

import '../../../core/db/local_database.dart';
import '../../../core/models/local_visit.dart';
import '../../../core/network/remote_api_service.dart';
import '../domain/entities/completed_visit.dart';
import '../domain/repositories/visit_write_repository.dart';
import 'completed_visit_mapper.dart';

class VisitWriteRepositoryImpl implements VisitWriteRepository {
  final LocalDatabase _db;
  final RemoteApiService _api;

  VisitWriteRepositoryImpl(this._db, this._api);

  @override
  Future<VisitWriteResult> complete(
    CompletedVisitDraft draft, {
    required bool tryRemote,
  }) async {
    final rawJson = CompletedVisitMapper.toJson(
      draft,
      comment: draft.notes,
      timestamp: draft.createdAt,
    );
    final localId = await _db.insertVisit({
      'remote_id': draft.plannedVisitId,
      'org_id': draft.organizationId,
      'org_name': draft.organizationName,
      'doctor_id': draft.doctorId,
      'doctor_name': draft.doctorName,
      'visit_type': draft.localVisitType,
      'status': 'completed',
      'notes': draft.notes,
      'medical_rep_name': draft.medicalRepName,
      'created_at': draft.createdAt.toIso8601String(),
      'updated_at': draft.updatedAt.toIso8601String(),
      'raw_json': rawJson,
    });

    if (!tryRemote) {
      return VisitWriteResult(
        localId: localId,
        remoteId: draft.plannedVisitId,
        remoteAccepted: false,
        queuedForSync: true,
        remoteError: null,
      );
    }

    final visit = LocalVisit(
      id: localId,
      remoteId: draft.plannedVisitId,
      orgId: draft.organizationId,
      orgName: draft.organizationName,
      doctorId: draft.doctorId,
      doctorName: draft.doctorName,
      visitType: draft.localVisitType,
      status: 'completed',
      notes: draft.notes,
      createdAt: draft.createdAt,
      updatedAt: draft.updatedAt,
      isSynced: false,
      rawJson: rawJson,
      medicalRepName: draft.medicalRepName,
    );

    try {
      final pushResult = await _api.pushUnsyncedVisitDebug(visit);
      if (pushResult['ok'] != true ||
          _responseExplicitlyRejects(pushResult['response'])) {
        final request = pushResult['request'];
        throw RemotePushException(
          message: 'Visit push was rejected by the server',
          request: request is Map ? Map<String, dynamic>.from(request) : null,
          response: _responseMap(pushResult['response']),
        );
      }
      final response = pushResult['response'];
      final remoteId = _extractRemoteId(response) ?? draft.plannedVisitId;
      await _db.markSynced([localId]);
      if (draft.plannedVisitId != null) {
        await _db.completePlannedVisitById(draft.plannedVisitId!);
      }
      if (remoteId != null) {
        await _db.updateVisitRemoteId(
          localVisitId: localId,
          remoteId: remoteId,
        );
        if (draft.payload is StockCompletedVisitPayload) {
          await _mergeStockHistory(
            localId: localId,
            remoteId: remoteId,
            fallback: jsonDecode(rawJson),
          );
        }
      }
      await _db.setVisitPushPayload(
        visitId: localId,
        requestJson: jsonEncode(pushResult['request']),
        responseJson: jsonEncode(pushResult['response']),
      );
      return VisitWriteResult(
        localId: localId,
        remoteId: remoteId,
        remoteAccepted: true,
        queuedForSync: false,
        remoteError: null,
      );
    } catch (error) {
      final request = error is RemotePushException ? error.request : null;
      final response = error is RemotePushException
          ? error.response
          : {'error': '$error'};
      await _db.setVisitPushPayload(
        visitId: localId,
        requestJson: request == null ? null : jsonEncode(request),
        responseJson: jsonEncode(response),
      );
      return VisitWriteResult(
        localId: localId,
        remoteId: draft.plannedVisitId,
        remoteAccepted: false,
        queuedForSync: true,
        remoteError: error is RemotePushException
            ? error.displayMessage
            : '$error',
      );
    }
  }

  Future<void> _mergeStockHistory({
    required int localId,
    required int remoteId,
    required dynamic fallback,
  }) async {
    final remoteRow = await _api.getVisitHistoryRemnantById(remoteId);
    if (remoteRow == null) return;
    final serverRaw = remoteRow['raw_json'];
    final fallbackMap = fallback is Map
        ? Map<String, dynamic>.from(fallback)
        : const <String, dynamic>{};
    final merged = <String, dynamic>{...fallbackMap};
    if (serverRaw is String && serverRaw.isNotEmpty) {
      final decoded = jsonDecode(serverRaw);
      if (decoded is Map) merged.addAll(Map<String, dynamic>.from(decoded));
    } else {
      merged.addAll(remoteRow);
    }
    final fallbackStockItems = fallbackMap['stock_items'];
    final fallbackDrugs = fallbackMap['drugs'];
    if (fallbackStockItems is List && fallbackStockItems.isNotEmpty) {
      final serverStockItems = merged['stock_items'];
      if (serverStockItems is! List || serverStockItems.isEmpty) {
        merged['stock_items'] = fallbackStockItems;
      }
    }
    if (fallbackDrugs is List && fallbackDrugs.isNotEmpty) {
      final serverDrugs = merged['drugs'];
      if (serverDrugs is! List || serverDrugs.isEmpty) {
        merged['drugs'] = fallbackDrugs;
      }
    }
    await _db.updateVisitRawJson(
      localVisitId: localId,
      rawJson: jsonEncode(merged),
    );
  }

  static bool _responseExplicitlyRejects(dynamic value) {
    final map = _responseMap(value);
    for (final key in const ['ok', 'success', 'accepted', 'is_success']) {
      final status = map[key];
      if (status == false || status == 0) return true;
      if (status is String &&
          (status.trim().toLowerCase() == 'false' || status.trim() == '0')) {
        return true;
      }
    }
    for (final key in const ['data', 'result']) {
      final nested = map[key];
      if (nested is Map && _responseExplicitlyRejects(nested)) return true;
    }
    return false;
  }

  static Map<String, dynamic> _responseMap(dynamic value) {
    if (value is Map) return Map<String, dynamic>.from(value);
    if (value is String) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {
        // Non-JSON response bodies carry no explicit success flag.
      }
    }
    return const <String, dynamic>{};
  }

  static int? _extractRemoteId(dynamic response) {
    if (response is num) return response.toInt();
    if (response is String) return int.tryParse(response);
    if (response is! Map) return null;
    final map = Map<String, dynamic>.from(response);
    final data = map['data'];
    if (data is Map) {
      final nested = _extractRemoteId(data);
      if (nested != null) return nested;
    }
    final value = map['visit_id'] ?? map['id'];
    if (value is num) return value.toInt();
    return int.tryParse('$value');
  }
}
