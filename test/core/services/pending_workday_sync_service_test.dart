import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/db/local_database.dart';
import 'package:lima/core/network/api_client.dart';
import 'package:lima/core/network/remote_api_service.dart';
import 'package:lima/core/services/pending_workday_sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _QueueApi extends RemoteApiService {
  final calls = <String>[];
  DioException? startFailure;
  DioException? endFailure;
  Map<String, dynamic> workdayStatus = const {
    'is_started': false,
    'is_completed': false,
  };

  _QueueApi(super.apiClient);

  @override
  Future<void> startWorkday({
    required int dayTypeId,
    double latitude = 0,
    double longitude = 0,
  }) async {
    calls.add('start');
    if (startFailure != null) throw startFailure!;
  }

  @override
  Future<void> endWorkday({double latitude = 0, double longitude = 0}) async {
    calls.add('end');
    if (endFailure != null) throw endFailure!;
  }

  @override
  Future<Map<String, dynamic>> getWorkdayStatus() async => workdayStatus;
}

DioException _httpFailure(int statusCode) {
  final request = RequestOptions(path: '/api/WorkDay/start');
  return DioException(
    requestOptions: request,
    response: Response<dynamic>(
      requestOptions: request,
      statusCode: statusCode,
      data: {'message': 'Test server message'},
    ),
    type: DioExceptionType.badResponse,
  );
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
    await db.setCurrentUserOwner(
      userId: 7,
      login: 'workday-test',
      role: 'mp',
      claimLegacyRows: false,
    );
  });

  tearDown(() => db.db.close());

  test('parks permanent 4xx and continues with the next FIFO event', () async {
    final prefs = await SharedPreferences.getInstance();
    final api = _QueueApi(ApiClient(prefs))..startFailure = _httpFailure(400);
    await db.enqueuePendingWorkdayEvent(
      userId: 7,
      action: 'start',
      dayTypeId: 1,
      dayTypeName: 'Обычный',
    );
    await db.enqueuePendingWorkdayEvent(userId: 7, action: 'end');

    final service = PendingWorkdaySyncService(
      db: db,
      remoteApi: api,
      isOffline: () => false,
    );
    expect(await service.sync(), isTrue);

    expect(api.calls, ['start', 'end']);
    final rows = await db.getPendingWorkdayEvents(7);
    expect(rows, hasLength(1));
    expect(rows.single['action'], 'start');
    expect(rows.single['status'], 'parked');
    expect(rows.single['attempts'], 1);
    expect(rows.single['http_status'], 400);
    expect(rows.single['last_error'], contains('HTTP 400'));
    expect(rows.single['last_error'], contains('Test server message'));
    expect(await db.parkedWorkdayEventsCount(7), 1);
  });

  test('parks a transient error after four persisted attempts', () async {
    final prefs = await SharedPreferences.getInstance();
    final api = _QueueApi(ApiClient(prefs))..startFailure = _httpFailure(503);
    await db.enqueuePendingWorkdayEvent(
      userId: 7,
      action: 'start',
      dayTypeId: 1,
      dayTypeName: 'Обычный',
    );
    var now = DateTime.utc(2026, 11, 26, 12);
    final service = PendingWorkdaySyncService(
      db: db,
      remoteApi: api,
      isOffline: () => false,
      now: () => now,
    );

    for (var attempt = 1; attempt <= 4; attempt++) {
      final hasNoBlockingPendingEvents = await service.sync();
      final row = (await db.getPendingWorkdayEvents(7)).single;
      expect(row['attempts'], attempt);
      if (attempt < 4) {
        expect(hasNoBlockingPendingEvents, isFalse);
        expect(row['status'], 'retryScheduled');
        final retryAt = DateTime.parse(row['next_retry_at'] as String);
        now = retryAt;
      } else {
        expect(hasNoBlockingPendingEvents, isTrue);
        expect(row['status'], 'parked');
        expect(row['next_retry_at'], isNull);
        expect(row['parked_at'], isNotNull);
      }
    }

    expect(api.calls, ['start', 'start', 'start', 'start']);
    final parked = (await db.getPendingWorkdayEvents(7)).single;
    expect(parked['http_status'], 503);
    expect(parked['last_error'], contains('HTTP 503'));
    expect(await db.parkedWorkdayEventsCount(7), 1);
  });

  test(
    '401 and 403 remain retryable and the event syncs after auth recovers',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final api = _QueueApi(ApiClient(prefs));
      await db.enqueuePendingWorkdayEvent(
        userId: 7,
        action: 'start',
        dayTypeId: 1,
        dayTypeName: 'Обычный',
      );
      var now = DateTime.utc(2026, 11, 26, 12);
      final service = PendingWorkdaySyncService(
        db: db,
        remoteApi: api,
        isOffline: () => false,
        now: () => now,
      );

      for (final code in [401, 403]) {
        api.startFailure = _httpFailure(code);
        expect(await service.sync(), isFalse);
        final row = (await db.getPendingWorkdayEvents(7)).single;
        expect(row['status'], 'retryScheduled');
        expect(row['attempts'], code == 401 ? 1 : 2);
        expect(row['http_status'], code);
        expect(row['parked_at'], isNull);
        now = DateTime.parse(row['next_retry_at'] as String);
      }

      api.startFailure = null;
      expect(await service.sync(), isTrue);
      expect(api.calls, ['start', 'start', 'start']);
      expect(await db.pendingWorkdayEventsCount(7), 0);
    },
  );

  test(
    '409 reconciliation clears an event already applied by the server',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final api = _QueueApi(ApiClient(prefs))
        ..startFailure = _httpFailure(409)
        ..workdayStatus = const {'is_started': true, 'is_completed': false};
      await db.enqueuePendingWorkdayEvent(
        userId: 7,
        action: 'start',
        dayTypeId: 1,
        dayTypeName: 'Обычный',
      );

      final service = PendingWorkdaySyncService(
        db: db,
        remoteApi: api,
        isOffline: () => false,
      );
      expect(await service.sync(), isTrue);
      expect(api.calls, ['start']);
      expect(await db.pendingWorkdayEventsCount(7), 0);
    },
  );

  test(
    '422 is parked when reconciliation says the event was not applied',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final api = _QueueApi(ApiClient(prefs))..startFailure = _httpFailure(422);
      await db.enqueuePendingWorkdayEvent(
        userId: 7,
        action: 'start',
        dayTypeId: 1,
        dayTypeName: 'Обычный',
      );

      final service = PendingWorkdaySyncService(
        db: db,
        remoteApi: api,
        isOffline: () => false,
      );
      expect(await service.sync(), isTrue);
      final row = (await db.getPendingWorkdayEvents(7)).single;
      expect(row['status'], 'parked');
      expect(row['attempts'], 1);
      expect(row['http_status'], 422);
      expect(await db.parkedWorkdayEventsCount(7), 1);
    },
  );
}
