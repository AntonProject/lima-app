import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/db/local_database.dart';
import 'package:lima/core/network/api_client.dart';
import 'package:lima/core/network/remote_api_service.dart';
import 'package:lima/core/services/workday_location_service.dart';
import 'package:lima/features/workday/data/workday_repository_impl.dart';
import 'package:lima/features/workday/domain/entities/workday.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _WorkdayApi extends RemoteApiService {
  bool? featureEnabled = true;
  Map<String, dynamic> status = const {
    'is_started': true,
    'is_completed': false,
    'day_type_id': 1,
    'day_type_name': 'Обычный',
  };
  List<Map<String, dynamic>> dayTypes = const [
    {'id': 1, 'name': 'Обычный'},
  ];

  _WorkdayApi(super.apiClient);

  @override
  Future<bool?> getGlobalBoolean(String key) async => featureEnabled;

  @override
  Future<Map<String, dynamic>> getWorkdayStatus() async => status;

  @override
  Future<List<Map<String, dynamic>>> getDayTypes() async => dayTypes;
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

  test(
    'loads feature flag, workday status and day types independently',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final api = _WorkdayApi(ApiClient(prefs));
      final repository = WorkdayRepositoryImpl(
        api: api,
        prefs: prefs,
        db: db,
        locationService: const WorkdayLocationService(),
        userId: 7,
        isOffline: () => false,
      );
      await repository.saveCached(
        const WorkdayCachedState(
          featureEnabled: true,
          status: WorkdayStatus(
            isStarted: true,
            dayTypeId: 1,
            dayTypeName: 'Обычный',
          ),
          dayTypes: [DayType(id: 1, name: 'Обычный', description: '')],
        ),
      );

      api.featureEnabled = false;
      expect(await repository.loadFeatureEnabled(), isFalse);
      var cached = await repository.readCached();
      expect(cached.featureEnabled, isFalse);
      expect(cached.status?.isStarted, isTrue);
      expect(cached.dayTypes.map((type) => type.id), [1]);

      api.status = const {
        'is_started': false,
        'is_completed': false,
        'day_type_id': null,
      };
      expect((await repository.loadStatus()).isStarted, isFalse);
      cached = await repository.readCached();
      expect(cached.featureEnabled, isFalse);
      expect(cached.status?.isStarted, isFalse);
      expect(cached.dayTypes.map((type) => type.id), [1]);

      api.dayTypes = const [
        {'id': 2, 'name': 'Выходной'},
      ];
      expect((await repository.loadDayTypes()).single.id, 2);
      cached = await repository.readCached();
      expect(cached.featureEnabled, isFalse);
      expect(cached.status?.isStarted, isFalse);
      expect(cached.dayTypes.map((type) => type.id), [2]);
    },
  );
}
