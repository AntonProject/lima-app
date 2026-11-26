import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/db/local_database.dart';
import 'package:lima/core/models/local_visit.dart';
import 'package:lima/core/network/api_client.dart';
import 'package:lima/core/network/remote_api_service.dart';
import 'package:lima/features/visits/data/visit_write_repository_impl.dart';
import 'package:lima/features/visits/domain/entities/completed_visit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _RespondingApi extends RemoteApiService {
  final Map<String, dynamic> result;

  _RespondingApi(super.apiClient, this.result);

  @override
  Future<Map<String, dynamic>> pushUnsyncedVisitDebug(LocalVisit visit) async =>
      result;
}

void main() {
  late LocalDatabase db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SharedPreferences.setMockInitialValues({});
  });

  setUp(() async {
    db = LocalDatabase();
    await db.initForTesting(inMemoryDatabasePath);
  });

  test('keeps an explicitly rejected server write queued for retry', () async {
    final prefs = await SharedPreferences.getInstance();
    final api = _RespondingApi(ApiClient(prefs), {
      'ok': true,
      'path': '/api/Visits/add',
      'request': {'organization_id': 7},
      'response': {'success': false, 'message': 'Rejected by validation'},
    });
    final repository = VisitWriteRepositoryImpl(db, api);
    final now = DateTime(2026, 11, 25, 10);

    final result = await repository.complete(
      CompletedVisitDraft(
        organizationId: 7,
        organizationName: 'Test pharmacy',
        doctorId: null,
        doctorName: null,
        localVisitType: 'circle',
        notes: '',
        medicalRepName: 'Tester',
        createdAt: now,
        updatedAt: now.add(const Duration(minutes: 12)),
        payload: const PharmaCircleCompletedVisitPayload(
          pharmacistName: 'Tester',
          participantsCount: 1,
          materialsShownCount: 0,
          visitFormatName: 'Pharm circle',
          discussedDrugs: [],
        ),
      ),
      tryRemote: true,
    );

    expect(result.remoteAccepted, isFalse);
    expect(result.queuedForSync, isTrue);
    expect(result.remoteError, 'Rejected by validation');
    expect(await db.unsyncedCount(), 1);
  });
}
