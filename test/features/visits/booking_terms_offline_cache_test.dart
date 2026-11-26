import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/db/local_database.dart';
import 'package:lima/core/models/client_contract.dart';
import 'package:lima/core/models/order_term_option.dart';
import 'package:lima/core/network/api_client.dart';
import 'package:lima/core/network/remote_api_service.dart';
import 'package:lima/core/services/workday_location_service.dart';
import 'package:lima/features/visits/data/visits_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _BookingApi extends RemoteApiService {
  bool fail = false;
  bool failGeoFlag = false;
  bool? geoRequired;

  _BookingApi(super.apiClient);

  void _checkNetwork() {
    if (fail) throw StateError('offline');
  }

  @override
  Future<List<OrderTermOption>> getOrderTermOptions({int? companyId}) async {
    _checkNetwork();
    return const [
      OrderTermOption(
        marginId: 22,
        prepaymentPercent: 50,
        wholesaler: false,
        retail: true,
      ),
    ];
  }

  @override
  Future<bool?> getPrepaymentFeatureFlag() async {
    _checkNetwork();
    return true;
  }

  @override
  Future<List<ClientContract>> getClientContracts(int clientInn) async {
    _checkNetwork();
    return const [
      ClientContract(id: 91, name: 'Договор SIRIUS', number: 'SIRIUS-91'),
    ];
  }

  @override
  Future<bool?> getGlobalBoolean(String key) async {
    if (failGeoFlag) throw StateError('global config unavailable');
    return geoRequired;
  }
}

class _FixedLocationService extends WorkdayLocationService {
  final WorkdayCoordinates coordinates;

  _FixedLocationService(this.coordinates);

  @override
  Future<WorkdayCoordinates> currentOrFallback() async => coordinates;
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
    'reuses cached booking terms, feature flag and contracts offline',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final api = _BookingApi(ApiClient(prefs));
      final repository = VisitsRepositoryImpl(db, api);

      expect(
        (await repository.getOrderTermOptions(companyId: 2)).single.marginId,
        22,
      );
      expect(await repository.getPrepaymentFeatureFlag(), isTrue);
      expect((await repository.getClientContracts(312100557)).single.id, 91);

      api.fail = true;
      expect(
        (await repository.getOrderTermOptions(companyId: 2)).single.marginId,
        22,
      );
      expect(await repository.getPrepaymentFeatureFlag(), isTrue);
      expect(
        (await repository.getClientContracts(312100557)).single.number,
        'SIRIUS-91',
      );
    },
  );

  test(
    'requires location when online global config is missing or unavailable',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final api = _BookingApi(ApiClient(prefs))..failGeoFlag = true;
      final repository = VisitsRepositoryImpl(
        db,
        api,
        locationService: _FixedLocationService(
          const WorkdayCoordinates.fallback(),
        ),
      );

      final result = await repository.resolveLocation(isOffline: false);

      expect(result.isRequired, isTrue);
      expect(result.isMissingRequired, isTrue);
    },
  );

  test(
    'keeps offline order local without blocking on required location',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final api = _BookingApi(ApiClient(prefs))..geoRequired = true;
      final repository = VisitsRepositoryImpl(
        db,
        api,
        locationService: _FixedLocationService(
          const WorkdayCoordinates.fallback(),
        ),
      );

      final result = await repository.resolveLocation(isOffline: true);

      expect(result.isRequired, isFalse);
      expect(result.isMissingRequired, isFalse);
      expect(api.geoRequired, isTrue); // Offline resolution makes no API call.
    },
  );

  test(
    'uses the last confirmed geo flag when the online refresh fails',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final api = _BookingApi(ApiClient(prefs))..geoRequired = false;
      final repository = VisitsRepositoryImpl(
        db,
        api,
        locationService: _FixedLocationService(
          const WorkdayCoordinates.fallback(),
        ),
      );

      expect(
        (await repository.resolveLocation(isOffline: false)).isRequired,
        isFalse,
      );

      api.failGeoFlag = true;
      expect(
        (await repository.resolveLocation(isOffline: false)).isRequired,
        isFalse,
      );
    },
  );

  test(
    'treats a successful global response without the geo flag as required',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final api = _BookingApi(ApiClient(prefs))..geoRequired = false;
      final repository = VisitsRepositoryImpl(
        db,
        api,
        locationService: _FixedLocationService(
          const WorkdayCoordinates.fallback(),
        ),
      );
      expect(
        (await repository.resolveLocation(isOffline: false)).isRequired,
        isFalse,
      );

      api.geoRequired = null;
      expect(
        (await repository.resolveLocation(isOffline: false)).isRequired,
        isTrue,
      );
    },
  );
}
