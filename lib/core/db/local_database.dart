import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';

import 'package:lima/core/utils/swallowed.dart';

// ─── Provider ────────────────────────────────────────────────────────────────

final localDatabaseProvider = Provider<LocalDatabase>((ref) => LocalDatabase());

// ─── LocalDatabase ────────────────────────────────────────────────────────────

class LocalDatabase {
  static final LocalDatabase _instance = LocalDatabase._internal();
  factory LocalDatabase() => _instance;
  LocalDatabase._internal();

  Database? _db;
  final _changes = StreamController<Set<String>>.broadcast();

  Stream<Set<String>> get changes => _changes.stream;

  void _notifyChanged(Iterable<String> tables) {
    final changed = tables.where((table) => table.isNotEmpty).toSet();
    if (changed.isEmpty || _changes.isClosed) return;
    _changes.add(Set.unmodifiable(changed));
  }

  Database get db {
    if (_db == null) {
      throw StateError('LocalDatabase not initialised. Call init() first.');
    }
    return _db!;
  }

  // ── Init ──────────────────────────────────────────────────────────────────

  static const _schemaVersion = 29;

  static const _createPharmacyPriceLotsSql = '''
    CREATE TABLE IF NOT EXISTS pharmacy_price_lots (
      owner_user_id INTEGER NOT NULL,
      organization_id INTEGER NOT NULL,
      stock_id INTEGER NOT NULL,
      drug_id INTEGER NOT NULL,
      binding_drug_id INTEGER,
      dictionary_drug_id INTEGER,
      name TEXT NOT NULL,
      manufacturer TEXT NOT NULL DEFAULT '',
      price REAL NOT NULL DEFAULT 0,
      serial_number TEXT,
      expiry_date TEXT,
      main_stock INTEGER,
      stock INTEGER,
      remains_stock INTEGER,
      units_per_package INTEGER,
      has_list_price INTEGER NOT NULL DEFAULT 0,
      image_url TEXT,
      updated_at TEXT,
      PRIMARY KEY (owner_user_id, organization_id, stock_id)
    )
  ''';

  Future<void> init() async {
    if (_db != null) return;
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, 'lima.db');

    _db = await openDatabase(
      path,
      version: _schemaVersion,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
    await _ensureOptionalColumns();
  }

  /// Opens the full schema at [path] — tests pass sqflite's in-memory path to
  /// get a clean database per case, which [init] cannot give them because this
  /// class is a singleton that keeps the app's on-disk database open.
  @visibleForTesting
  Future<void> initForTesting(String path) async {
    await _db?.close();
    _db = await openDatabase(
      path,
      version: _schemaVersion,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
    await _ensureOptionalColumns();
  }

  static const _ownerUserIdKey = 'owner_user_id';
  static const _ownerLoginKey = 'owner_login';
  static const _ownerRoleKey = 'owner_role';

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE organisations (
        id          INTEGER PRIMARY KEY,
        name        TEXT,
        name_ru     TEXT,
        address     TEXT,
        type        TEXT,
        type_id     INTEGER,
        type_name   TEXT,
        city        TEXT,
        region_id   INTEGER,
        region_name TEXT,
        district    TEXT,
        area_id     INTEGER,
        area_name   TEXT,
        inn         TEXT,
        pinfl       TEXT,
        brand       TEXT,
        category    TEXT,
        category_id INTEGER,
        responsible TEXT,
        phone       TEXT,
        phone2      TEXT,
        phone3      TEXT,
        health_care_facility_type_id    INTEGER,
        health_care_facility_type_name  TEXT,
        classification_id    INTEGER,
        classification_name  TEXT,
        med_rep_id   INTEGER,
        med_rep_name TEXT,
        visited      INTEGER DEFAULT 0,
        is_budget    INTEGER DEFAULT 0,
        date_create  TEXT,
        revision_status TEXT,
        latitude    REAL,
        longitude   REAL,
        distance_m  REAL,
        is_favorite INTEGER DEFAULT 0,
        updated_at  TEXT,
        sync_id     INTEGER,
        raw_json    TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE doctors (
        id               INTEGER PRIMARY KEY,
        full_name        TEXT,
        specialty        TEXT,
        organisation_id  INTEGER,
        is_favorite      INTEGER DEFAULT 0,
        category         TEXT,
        last_visit_label TEXT,
        updated_at       TEXT,
        sync_id          INTEGER,
        raw_json         TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE doctor_organisations (
        doctor_id       INTEGER NOT NULL,
        organisation_id INTEGER NOT NULL,
        sync_id         INTEGER,
        raw_json        TEXT,
        PRIMARY KEY (doctor_id, organisation_id)
      )
    ''');

    await db.execute('''
      CREATE TABLE drugs (
        id               INTEGER PRIMARY KEY,
        name             TEXT,
        manufacturer     TEXT,
        price            REAL DEFAULT 0,
        serial_number    TEXT,
        expiry_date      TEXT,
        main_stock       INTEGER,
        stock            INTEGER,
        remains_stock    INTEGER,
        current_stock_id INTEGER,
        binding_drug_id  INTEGER,
        units_per_package INTEGER,
        has_list_price   INTEGER DEFAULT 0,
        image_url        TEXT,
        image_cached_path TEXT,
        documents_count  INTEGER DEFAULT 0,
        is_catalogue_binding INTEGER NOT NULL DEFAULT 0,
        updated_at       TEXT,
        sync_id          INTEGER,
        raw_json         TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE drug_materials (
        id           INTEGER PRIMARY KEY AUTOINCREMENT,
        drug_id      INTEGER,
        title        TEXT,
        description  TEXT,
        file_type    TEXT,
        local_path   TEXT,
        cached_path  TEXT,
        uploaded_at  TEXT,
        is_mandatory INTEGER DEFAULT 0,
        raw_json     TEXT
      )
    ''');

    await db.execute(_createPharmacyPriceLotsSql);

    await db.execute('''
      CREATE TABLE visits (
        id          INTEGER PRIMARY KEY AUTOINCREMENT,
        owner_user_id INTEGER,
        remote_id   INTEGER,
        org_id      INTEGER,
        org_name    TEXT NOT NULL,
        doctor_id   INTEGER,
        doctor_name TEXT,
        visit_type  TEXT DEFAULT 'lpu',
        status      TEXT DEFAULT 'planned',
        notes       TEXT,
        created_at  TEXT NOT NULL,
        updated_at  TEXT NOT NULL,
        is_synced   INTEGER DEFAULT 0,
        sync_failed INTEGER DEFAULT 0,
        raw_json    TEXT,
        last_push_request_json  TEXT,
        last_push_response_json TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE sync_meta (
        key   TEXT PRIMARY KEY,
        value TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE planned_visits (
        id           INTEGER PRIMARY KEY AUTOINCREMENT,
        owner_user_id INTEGER,
        remote_id    INTEGER UNIQUE,
        org_id       INTEGER,
        org_name     TEXT NOT NULL,
        org_type     TEXT DEFAULT 'lpu',
        doctor_id    INTEGER,
        doctor_name  TEXT,
        assigned_by  TEXT,
        city         TEXT,
        district     TEXT,
        visit_date   TEXT NOT NULL,
        status       TEXT DEFAULT 'planned',
        comment      TEXT,
        raw_json     TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE day_types (
        id       INTEGER PRIMARY KEY,
        name     TEXT,
        raw_json TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE visit_formats (
        id       INTEGER PRIMARY KEY,
        name     TEXT,
        raw_json TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE managers (
        id         INTEGER PRIMARY KEY AUTOINCREMENT,
        full_name  TEXT UNIQUE,
        role       TEXT,
        initials   TEXT,
        raw_json   TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE cached_stats (
        key        TEXT PRIMARY KEY,
        value      TEXT,
        updated_at TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS pending_doctors (
        id                INTEGER PRIMARY KEY AUTOINCREMENT,
        temp_local_id     INTEGER NOT NULL,
        org_id            INTEGER NOT NULL,
        full_name         TEXT NOT NULL,
        specialty         TEXT NOT NULL,
        specialization_id INTEGER,
        phone             TEXT,
        hobby             TEXT,
        interests         TEXT,
        birthday          TEXT,
        created_at        TEXT NOT NULL,
        failed            INTEGER DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS pending_org_updates (
        id          INTEGER PRIMARY KEY AUTOINCREMENT,
        org_id      INTEGER NOT NULL,
        name        TEXT NOT NULL,
        address     TEXT NOT NULL,
        phone       TEXT,
        city        TEXT,
        district    TEXT,
        inn         TEXT,
        category    TEXT,
        responsible TEXT,
        latitude    REAL,
        longitude   REAL,
        created_at  TEXT NOT NULL,
        UNIQUE(org_id)
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS pending_plans (
        id              INTEGER PRIMARY KEY AUTOINCREMENT,
        owner_user_id   INTEGER,
        local_plan_id   INTEGER NOT NULL,
        org_id          INTEGER NOT NULL,
        org_type        TEXT,
        doctor_ids_json TEXT,
        visit_format_id INTEGER,
        start_date      TEXT NOT NULL,
        end_date        TEXT NOT NULL,
        comment         TEXT,
        created_at      TEXT NOT NULL,
        attempts        INTEGER NOT NULL DEFAULT 0,
        last_error      TEXT,
        status          TEXT NOT NULL DEFAULT 'pending',
        next_retry_at   TEXT,
        parked_at       TEXT,
        http_status     INTEGER,
        UNIQUE(local_plan_id)
      )
    ''');

    await db.execute(_createPendingWorkdayEventsSql);

    await db.execute(_createPendingOrganizationsSql);
  }

  // Workday actions are business events, not merely a UI preference. Keeping
  // them in their own FIFO queue preserves the user-visible start -> finish
  // sequence when connectivity disappears mid-day.
  static const String _createPendingWorkdayEventsSql = '''
      CREATE TABLE IF NOT EXISTS pending_workday_events (
        id              INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id         INTEGER NOT NULL,
        action          TEXT NOT NULL,
        day_type_id     INTEGER,
        day_type_name   TEXT,
        latitude        REAL NOT NULL DEFAULT 0,
        longitude       REAL NOT NULL DEFAULT 0,
        created_at      TEXT NOT NULL,
        attempts        INTEGER NOT NULL DEFAULT 0,
        last_error      TEXT,
        status          TEXT NOT NULL DEFAULT 'pending',
        next_retry_at   TEXT,
        parked_at       TEXT,
        http_status     INTEGER
      )
  ''';

  // Offline-created organisations (pharmacies) awaiting push. temp_local_id is
  // the negative id used in the `organisations` table until the server assigns
  // a real one (mirrors the pending_doctors flow).
  static const String _createPendingOrganizationsSql = '''
      CREATE TABLE IF NOT EXISTS pending_organizations (
        id              INTEGER PRIMARY KEY AUTOINCREMENT,
        owner_user_id   INTEGER,
        temp_local_id   INTEGER NOT NULL,
        name            TEXT NOT NULL,
        inn             TEXT NOT NULL,
        type_id         INTEGER NOT NULL,
        region_id       INTEGER NOT NULL,
        area_id         INTEGER,
        phone           TEXT,
        phone2          TEXT,
        phone3          TEXT,
        address         TEXT,
        category_id     INTEGER,
        hcf_type_id     INTEGER,
        revision_status TEXT,
        responsible     TEXT,
        latitude        REAL,
        longitude       REAL,
        created_at      TEXT NOT NULL,
        UNIQUE(temp_local_id)
      )
    ''';

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await _addColumnIfMissing(db, 'organisations', 'latitude', 'REAL');
      await _addColumnIfMissing(db, 'organisations', 'longitude', 'REAL');
      await _addColumnIfMissing(db, 'organisations', 'distance_m', 'REAL');
    }
    if (oldVersion < 3) {
      await _ensureRawAndSyncColumns(db);
    }
    if (oldVersion < 4) {
      await _addColumnIfMissing(db, 'organisations', 'phone', 'TEXT');
    }
    if (oldVersion < 5) {
      await _addColumnIfMissing(db, 'organisations', 'district', 'TEXT');
      await _addColumnIfMissing(db, 'organisations', 'inn', 'TEXT');
      await _addColumnIfMissing(db, 'organisations', 'category', 'TEXT');
      await _addColumnIfMissing(db, 'organisations', 'responsible', 'TEXT');
    }
    if (oldVersion < 6) {
      await _addColumnIfMissing(
        db,
        'organisations',
        'is_favorite',
        'INTEGER DEFAULT 0',
      );
      try {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS planned_visits (
            id           INTEGER PRIMARY KEY AUTOINCREMENT,
            remote_id    INTEGER UNIQUE,
            org_id       INTEGER,
            org_name     TEXT NOT NULL,
            org_type     TEXT DEFAULT 'lpu',
            doctor_id    INTEGER,
            doctor_name  TEXT,
            assigned_by  TEXT,
            city         TEXT,
            visit_date   TEXT NOT NULL,
            status       TEXT DEFAULT 'planned',
            comment      TEXT,
            raw_json     TEXT
          )
        ''');
      } catch (e) {
        logSwallowed(e, 'LocalDatabase._onUpgrade');
      }
      try {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS day_types (
            id       INTEGER PRIMARY KEY,
            name     TEXT,
            raw_json TEXT
          )
        ''');
      } catch (e) {
        logSwallowed(e, 'LocalDatabase._onUpgrade');
      }
      try {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS managers (
            id         INTEGER PRIMARY KEY AUTOINCREMENT,
            full_name  TEXT UNIQUE,
            role       TEXT,
            initials   TEXT,
            raw_json   TEXT
          )
        ''');
      } catch (e) {
        logSwallowed(e, 'LocalDatabase._onUpgrade');
      }
      try {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS cached_stats (
            key        TEXT PRIMARY KEY,
            value      TEXT,
            updated_at TEXT
          )
        ''');
      } catch (e) {
        logSwallowed(e, 'LocalDatabase._onUpgrade');
      }
    }
    if (oldVersion < 8) {
      try {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS pending_doctors (
            id            INTEGER PRIMARY KEY AUTOINCREMENT,
            temp_local_id INTEGER NOT NULL,
            org_id        INTEGER NOT NULL,
            full_name     TEXT NOT NULL,
            specialty     TEXT NOT NULL,
            phone         TEXT,
            created_at    TEXT NOT NULL
          )
        ''');
      } catch (e) {
        logSwallowed(e, 'LocalDatabase._onUpgrade');
      }
      try {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS pending_org_updates (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            org_id      INTEGER NOT NULL,
            name        TEXT NOT NULL,
            address     TEXT NOT NULL,
            phone       TEXT,
            city        TEXT,
            district    TEXT,
            inn         TEXT,
            category    TEXT,
            responsible TEXT,
            latitude    REAL,
            longitude   REAL,
            created_at  TEXT NOT NULL,
            UNIQUE(org_id)
          )
        ''');
      } catch (e) {
        logSwallowed(e, 'LocalDatabase._onUpgrade');
      }
    }
    if (oldVersion < 9) {
      await _ensureRegionColumns(db);
    }
    if (oldVersion < 10) {
      await _ensureDoctorOrganisationTable(db);
    }
    if (oldVersion < 15) {
      await _ensureVisitRetryColumns(db);
    }
    if (oldVersion < 16) {
      await _ensureSyncFailureColumns(db);
    }
    if (oldVersion < 17) {
      try {
        await db.execute(_createPendingOrganizationsSql);
      } catch (e) {
        logSwallowed(e, 'LocalDatabase._onUpgrade');
      }
    }
    if (oldVersion < 18) {
      // LPU fields on the offline-create queue (added with the LPU form).
      for (final sql in const [
        'ALTER TABLE pending_organizations ADD COLUMN phone2 TEXT',
        'ALTER TABLE pending_organizations ADD COLUMN phone3 TEXT',
        'ALTER TABLE pending_organizations ADD COLUMN hcf_type_id INTEGER',
        'ALTER TABLE pending_organizations ADD COLUMN revision_status TEXT',
      ]) {
        try {
          await db.execute(sql);
        } catch (e) {
          logSwallowed(e, 'LocalDatabase._onUpgrade');
        }
      }
    }
    if (oldVersion < 19) {
      // Mirror all server organisation fields as real columns (previously only
      // a subset was promoted; the rest lived in raw_json only).
      for (final sql in const [
        'ALTER TABLE organisations ADD COLUMN name_ru TEXT',
        'ALTER TABLE organisations ADD COLUMN type_id INTEGER',
        'ALTER TABLE organisations ADD COLUMN type_name TEXT',
        'ALTER TABLE organisations ADD COLUMN region_name TEXT',
        'ALTER TABLE organisations ADD COLUMN area_name TEXT',
        'ALTER TABLE organisations ADD COLUMN pinfl TEXT',
        'ALTER TABLE organisations ADD COLUMN brand TEXT',
        'ALTER TABLE organisations ADD COLUMN category_id INTEGER',
        'ALTER TABLE organisations ADD COLUMN phone2 TEXT',
        'ALTER TABLE organisations ADD COLUMN phone3 TEXT',
        'ALTER TABLE organisations ADD COLUMN health_care_facility_type_id INTEGER',
        'ALTER TABLE organisations ADD COLUMN health_care_facility_type_name TEXT',
        'ALTER TABLE organisations ADD COLUMN classification_id INTEGER',
        'ALTER TABLE organisations ADD COLUMN classification_name TEXT',
        'ALTER TABLE organisations ADD COLUMN med_rep_id INTEGER',
        'ALTER TABLE organisations ADD COLUMN med_rep_name TEXT',
        'ALTER TABLE organisations ADD COLUMN visited INTEGER DEFAULT 0',
        'ALTER TABLE organisations ADD COLUMN is_budget INTEGER DEFAULT 0',
        'ALTER TABLE organisations ADD COLUMN date_create TEXT',
        'ALTER TABLE organisations ADD COLUMN revision_status TEXT',
      ]) {
        try {
          await db.execute(sql);
        } catch (e) {
          logSwallowed(e, 'LocalDatabase._onUpgrade');
        }
      }
    }
    if (oldVersion < 20) {
      // Park pending_doctors rows that can never be pushed (see
      // markPendingDoctorFailed) instead of deleting them silently.
      await _addColumnIfMissing(
        db,
        'pending_doctors',
        'failed',
        'INTEGER DEFAULT 0',
      );
    }
    if (oldVersion < 21) {
      await _addColumnIfMissing(db, 'drugs', 'image_url', 'TEXT');
    }
    if (oldVersion < 22) {
      try {
        await db.execute(_createPendingWorkdayEventsSql);
      } catch (e) {
        logSwallowed(e, 'LocalDatabase._onUpgrade');
      }
    }
    if (oldVersion < 23) {
      // Additive only: existing offline workday events remain available for
      // retry and diagnostics after an app upgrade.
      for (final sql in const [
        "ALTER TABLE pending_workday_events ADD COLUMN status TEXT NOT NULL DEFAULT 'pending'",
        'ALTER TABLE pending_workday_events ADD COLUMN next_retry_at TEXT',
        'ALTER TABLE pending_workday_events ADD COLUMN parked_at TEXT',
        'ALTER TABLE pending_workday_events ADD COLUMN http_status INTEGER',
      ]) {
        try {
          await db.execute(sql);
        } catch (e) {
          logSwallowed(e, 'LocalDatabase._onUpgrade');
        }
      }
    }
    if (oldVersion < 24) {
      await _addColumnIfMissing(db, 'drugs', 'image_cached_path', 'TEXT');
    }
    if (oldVersion < 25) {
      await _ensureOwnerColumns(db);
      await _ensurePendingPlanRetryColumns(db);
      await _assignUnownedRowsToStoredOwner(db);
    }
    if (oldVersion < 26) {
      await _addColumnIfMissing(db, 'drugs', 'dictionary_drug_id', 'INTEGER');
    }
    if (oldVersion < 27) {
      await db.execute(_createPharmacyPriceLotsSql);
    }
    if (oldVersion < 28) {
      await _addColumnIfMissing(
        db,
        'drugs',
        'is_catalogue_binding',
        'INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (oldVersion < 29) {
      await _makePendingPlanFormatNullable(db);
    }
  }

  Future<void> _makePendingPlanFormatNullable(DatabaseExecutor executor) async {
    final columns = await executor.rawQuery('PRAGMA table_info(pending_plans)');
    final formatColumn = columns.where(
      (row) => row['name'] == 'visit_format_id',
    );
    if (formatColumn.isEmpty || formatColumn.first['notnull'] != 1) return;

    await executor.execute(
      'ALTER TABLE pending_plans RENAME TO pending_plans_v28',
    );
    await executor.execute('''
      CREATE TABLE pending_plans (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        owner_user_id INTEGER,
        local_plan_id INTEGER NOT NULL,
        org_id INTEGER NOT NULL,
        org_type TEXT,
        doctor_ids_json TEXT,
        visit_format_id INTEGER,
        start_date TEXT NOT NULL,
        end_date TEXT NOT NULL,
        comment TEXT,
        created_at TEXT NOT NULL,
        attempts INTEGER NOT NULL DEFAULT 0,
        last_error TEXT,
        status TEXT NOT NULL DEFAULT 'pending',
        next_retry_at TEXT,
        parked_at TEXT,
        http_status INTEGER,
        UNIQUE(local_plan_id)
      )
    ''');
    await executor.execute('''
      INSERT INTO pending_plans (
        id, owner_user_id, local_plan_id, org_id, org_type, doctor_ids_json,
        visit_format_id, start_date, end_date, comment, created_at, attempts,
        last_error, status, next_retry_at, parked_at, http_status
      )
      SELECT id, owner_user_id, local_plan_id, org_id, org_type, doctor_ids_json,
        visit_format_id, start_date, end_date, comment, created_at, attempts,
        last_error, status, next_retry_at, parked_at, http_status
      FROM pending_plans_v28
    ''');
    await executor.execute('DROP TABLE pending_plans_v28');
  }

  /// Idempotent `ADD COLUMN`: SQLite has no `IF NOT EXISTS` for columns, so
  /// these migrations used to re-run on every launch and swallow a
  /// duplicate-column error each time, which buried genuine migration
  /// failures in the same log noise.
  Future<void> _addColumnIfMissing(
    DatabaseExecutor executor,
    String table,
    String column,
    String definition,
  ) async {
    try {
      final columns = await executor.rawQuery('PRAGMA table_info($table)');
      if (columns.any((row) => row['name'] == column)) return;
      await executor.execute(
        'ALTER TABLE $table ADD COLUMN $column $definition',
      );
    } catch (e) {
      logSwallowed(e, 'LocalDatabase._addColumnIfMissing($table.$column)');
    }
  }

  Future<void> _ensureOptionalColumns() async {
    await _addColumnIfMissing(db, 'organisations', 'latitude', 'REAL');
    await _addColumnIfMissing(db, 'organisations', 'longitude', 'REAL');
    await _addColumnIfMissing(db, 'organisations', 'distance_m', 'REAL');
    await _addColumnIfMissing(db, 'organisations', 'phone', 'TEXT');
    await _addColumnIfMissing(db, 'organisations', 'district', 'TEXT');
    await _ensureRegionColumns(db);
    await _addColumnIfMissing(db, 'organisations', 'inn', 'TEXT');
    await _addColumnIfMissing(db, 'organisations', 'category', 'TEXT');
    await _addColumnIfMissing(db, 'organisations', 'responsible', 'TEXT');
    await _addColumnIfMissing(db, 'drugs', 'serial_number', 'TEXT');
    await _addColumnIfMissing(db, 'drugs', 'expiry_date', 'TEXT');
    await _addColumnIfMissing(db, 'drugs', 'stock', 'INTEGER');
    await _addColumnIfMissing(db, 'drugs', 'main_stock', 'INTEGER');
    await _addColumnIfMissing(db, 'drugs', 'remains_stock', 'INTEGER');
    await _addColumnIfMissing(db, 'drugs', 'current_stock_id', 'INTEGER');
    await _addColumnIfMissing(db, 'drugs', 'binding_drug_id', 'INTEGER');
    await _addColumnIfMissing(db, 'drugs', 'dictionary_drug_id', 'INTEGER');
    await _addColumnIfMissing(
      db,
      'drugs',
      'is_catalogue_binding',
      'INTEGER NOT NULL DEFAULT 0',
    );
    await _addColumnIfMissing(db, 'drugs', 'units_per_package', 'INTEGER');
    await _addColumnIfMissing(
      db,
      'drugs',
      'has_list_price',
      'INTEGER DEFAULT 0',
    );
    await _addColumnIfMissing(db, 'drugs', 'image_url', 'TEXT');
    // Full add-doctor payload for the offline queue (matches the web API).
    for (final column in const {
      'specialization_id': 'INTEGER',
      'hobby': 'TEXT',
      'interests': 'TEXT',
      'birthday': 'TEXT',
    }.entries) {
      await _addColumnIfMissing(
        db,
        'pending_doctors',
        column.key,
        column.value,
      );
    }
    await _ensureRawAndSyncColumns(db);
    await _ensureDoctorOrganisationTable(db);
    await _ensureVisitRetryColumns(db);
    await _ensureSyncFailureColumns(db);
    await _ensureOwnerColumns(db);
    await _ensurePendingPlanRetryColumns(db);
  }

  Future<void> _ensurePendingPlanRetryColumns(Database database) async {
    for (final entry in const {
      'attempts': 'INTEGER NOT NULL DEFAULT 0',
      'last_error': 'TEXT',
      'status': "TEXT NOT NULL DEFAULT 'pending'",
      'next_retry_at': 'TEXT',
      'parked_at': 'TEXT',
      'http_status': 'INTEGER',
    }.entries) {
      await _addColumnIfMissing(
        database,
        'pending_plans',
        entry.key,
        entry.value,
      );
    }
  }

  Future<void> _ensureOwnerColumns(Database database) async {
    for (final table in const [
      'visits',
      'planned_visits',
      'pending_plans',
      'pending_organizations',
    ]) {
      await _addColumnIfMissing(database, table, 'owner_user_id', 'INTEGER');
    }
  }

  Future<int?> _storedOwnerUserId([DatabaseExecutor? executor]) async {
    final rows = await (executor ?? db).query(
      'sync_meta',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [_ownerUserIdKey],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return int.tryParse('${rows.first['value'] ?? ''}');
  }

  Future<void> _assignUnownedRowsToStoredOwner(
    DatabaseExecutor executor,
  ) async {
    final ownerUserId = await _storedOwnerUserId(executor);
    if (ownerUserId == null) return;
    for (final table in const [
      'visits',
      'planned_visits',
      'pending_plans',
      'pending_organizations',
    ]) {
      await executor.update(table, {
        'owner_user_id': ownerUserId,
      }, where: 'owner_user_id IS NULL');
    }
  }

  String _ownerWhere(int? ownerUserId, {String column = 'owner_user_id'}) =>
      ownerUserId == null ? '$column IS NULL' : '$column = ?';

  List<Object?> _ownerWhereArgs(int? ownerUserId) =>
      ownerUserId == null ? const <Object?>[] : <Object?>[ownerUserId];

  Future<void> _ensureDoctorOrganisationTable(Database database) async {
    await database.execute('''
      CREATE TABLE IF NOT EXISTS doctor_organisations (
        doctor_id       INTEGER NOT NULL,
        organisation_id INTEGER NOT NULL,
        sync_id         INTEGER,
        raw_json        TEXT,
        PRIMARY KEY (doctor_id, organisation_id)
      )
    ''');
  }

  /// Columns supporting retry/backoff for unsynced visits (schema v15).
  /// [push_attempts] counts failed push tries; [next_retry_at] holds the ISO
  /// timestamp before which a visit should not be retried.
  Future<void> _ensureVisitRetryColumns(Database database) async {
    await _addColumnIfMissing(
      database,
      'visits',
      'push_attempts',
      'INTEGER DEFAULT 0',
    );
    await _addColumnIfMissing(database, 'visits', 'next_retry_at', 'TEXT');
  }

  /// Columns supporting "failed, kept for the user" semantics (schema v16).
  /// [visits.sync_failed] marks a visit the push loop gave up on: the row stays
  /// in the DB (is_synced remains 0) but is excluded from automatic pushes
  /// until the user retries or deletes it from the sync screen.
  /// [pending_favorites]/[pending_feedback] gain the same attempts/failed pair
  /// so their queue items stop retrying forever but are never silently lost.
  Future<void> _ensureSyncFailureColumns(Database database) async {
    await _addColumnIfMissing(
      database,
      'visits',
      'sync_failed',
      'INTEGER DEFAULT 0',
    );
    for (final table in ['pending_favorites', 'pending_feedback']) {
      await _addColumnIfMissing(
        database,
        table,
        'attempts',
        'INTEGER DEFAULT 0',
      );
      await _addColumnIfMissing(database, table, 'failed', 'INTEGER DEFAULT 0');
    }
  }

  Future<void> _ensureRegionColumns(Database database) async {
    await _addColumnIfMissing(
      database,
      'organisations',
      'region_id',
      'INTEGER',
    );
    await _addColumnIfMissing(database, 'organisations', 'area_id', 'INTEGER');
  }

  Future<void> _ensureRawAndSyncColumns(Database database) async {
    await _addColumnIfMissing(database, 'organisations', 'sync_id', 'INTEGER');
    await _addColumnIfMissing(database, 'organisations', 'raw_json', 'TEXT');
    await _addColumnIfMissing(database, 'doctors', 'sync_id', 'INTEGER');
    await _addColumnIfMissing(database, 'doctors', 'raw_json', 'TEXT');
    await _addColumnIfMissing(database, 'drugs', 'sync_id', 'INTEGER');
    await _addColumnIfMissing(database, 'drugs', 'raw_json', 'TEXT');
    await _addColumnIfMissing(database, 'drug_materials', 'raw_json', 'TEXT');
    await _addColumnIfMissing(
      database,
      'organisations',
      'is_favorite',
      'INTEGER DEFAULT 0',
    );
    await _addColumnIfMissing(database, 'visits', 'raw_json', 'TEXT');
    await _addColumnIfMissing(
      database,
      'visits',
      'last_push_request_json',
      'TEXT',
    );
    await _addColumnIfMissing(
      database,
      'visits',
      'last_push_response_json',
      'TEXT',
    );
    await _addColumnIfMissing(
      database,
      'drug_materials',
      'cached_path',
      'TEXT',
    );
    await _addColumnIfMissing(
      database,
      'drug_materials',
      'uploaded_at',
      'TEXT',
    );
    await _addColumnIfMissing(database, 'visits', 'medical_rep_name', 'TEXT');
    try {
      await database.execute('''
        CREATE TABLE IF NOT EXISTS pending_feedback (
          id          INTEGER PRIMARY KEY AUTOINCREMENT,
          message     TEXT NOT NULL,
          photo_paths TEXT,
          created_at  TEXT NOT NULL
        )
      ''');
    } catch (e) {
      logSwallowed(e, 'LocalDatabase._ensureRawAndSyncColumns');
    }
    try {
      await database.execute('''
        CREATE TABLE IF NOT EXISTS pending_favorites (
          id           INTEGER PRIMARY KEY AUTOINCREMENT,
          entity_type  TEXT NOT NULL,
          entity_id    INTEGER NOT NULL,
          action       TEXT NOT NULL,
          created_at   TEXT NOT NULL,
          UNIQUE(entity_type, entity_id)
        )
      ''');
    } catch (e) {
      logSwallowed(e, 'LocalDatabase._ensureRawAndSyncColumns');
    }
    try {
      await database.execute('''
        CREATE TABLE IF NOT EXISTS pending_plans (
          id              INTEGER PRIMARY KEY AUTOINCREMENT,
          owner_user_id   INTEGER,
          local_plan_id   INTEGER NOT NULL,
          org_id          INTEGER NOT NULL,
          org_type        TEXT,
          doctor_ids_json TEXT,
          visit_format_id INTEGER,
          start_date      TEXT NOT NULL,
          end_date        TEXT NOT NULL,
          comment         TEXT,
          created_at      TEXT NOT NULL,
          attempts        INTEGER NOT NULL DEFAULT 0,
          last_error      TEXT,
          status          TEXT NOT NULL DEFAULT 'pending',
          next_retry_at   TEXT,
          parked_at       TEXT,
          http_status     INTEGER,
          UNIQUE(local_plan_id)
        )
      ''');
    } catch (e) {
      logSwallowed(e, 'LocalDatabase._ensureRawAndSyncColumns');
    }
    await _addColumnIfMissing(database, 'planned_visits', 'district', 'TEXT');
    await _addColumnIfMissing(
      database,
      'planned_visits',
      'visit_format',
      'TEXT',
    );
    try {
      await database.execute('''
        CREATE TABLE IF NOT EXISTS visit_formats (
          id       INTEGER PRIMARY KEY,
          name     TEXT,
          raw_json TEXT
        )
      ''');
    } catch (e) {
      logSwallowed(e, 'LocalDatabase._ensureRawAndSyncColumns');
    }
  }

  // ── Pending favorites queue ───────────────────────────────────────────────

  /// Upserts favorite toggle. Replaces previous pending action for same entity.
  Future<void> enqueueFavorite({
    required String entityType,
    required int entityId,
    required bool add,
  }) async {
    await db.insert('pending_favorites', {
      'entity_type': entityType,
      'entity_id': entityId,
      'action': add ? 'add' : 'remove',
      'created_at': DateTime.now().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    _notifyChanged(['pending_favorites']);
  }

  Future<List<Map<String, dynamic>>> getPendingFavorites() async {
    return db.query(
      'pending_favorites',
      where: 'failed IS NULL OR failed = 0',
      orderBy: 'id ASC',
    );
  }

  Future<void> deletePendingFavorite(int id) async {
    await db.delete('pending_favorites', where: 'id = ?', whereArgs: [id]);
    _notifyChanged(['pending_favorites']);
  }

  /// Max push attempts for pending_favorites/pending_feedback rows before the
  /// row is parked (failed = 1). Parked rows stop retrying but stay in the DB
  /// and are surfaced as a count on the sync screen.
  static const int maxPendingQueueAttempts = 10;

  /// Increments the attempt counter for a pending-queue row and parks it once
  /// [maxPendingQueueAttempts] is reached. Returns the new attempt count.
  Future<int> _recordPendingQueueFailure(String table, int id) async {
    final rows = await db.query(
      table,
      columns: ['attempts'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    final current = rows.isEmpty
        ? 0
        : ((rows.first['attempts'] as num?)?.toInt() ?? 0);
    final attempts = current + 1;
    await db.update(
      table,
      {
        'attempts': attempts,
        if (attempts >= maxPendingQueueAttempts) 'failed': 1,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    _notifyChanged([table]);
    return attempts;
  }

  Future<int> recordPendingFavoriteFailure(int id) =>
      _recordPendingQueueFailure('pending_favorites', id);

  Future<int> recordPendingFeedbackFailure(int id) =>
      _recordPendingQueueFailure('pending_feedback', id);

  /// Counts of parked queue rows, for the sync diagnostics screen.
  Future<({int favorites, int feedback})> failedPendingCounts() async {
    Future<int> countFrom(String table) async {
      final rows = await db.rawQuery(
        'SELECT COUNT(*) AS cnt FROM $table WHERE failed = 1',
      );
      return Sqflite.firstIntValue(rows) ?? 0;
    }

    return (
      favorites: await countFrom('pending_favorites'),
      feedback: await countFrom('pending_feedback'),
    );
  }

  // ── Pending feedback queue ────────────────────────────────────────────────

  Future<void> enqueueFeedback(String message, List<String> photoPaths) async {
    await db.insert('pending_feedback', {
      'message': message,
      'photo_paths': jsonEncode(photoPaths),
      'created_at': DateTime.now().toIso8601String(),
    });
    _notifyChanged(['pending_feedback']);
  }

  Future<List<Map<String, dynamic>>> getPendingFeedback() async {
    return db.query(
      'pending_feedback',
      where: 'failed IS NULL OR failed = 0',
      orderBy: 'id ASC',
    );
  }

  Future<void> deletePendingFeedback(int id) async {
    await db.delete('pending_feedback', where: 'id = ?', whereArgs: [id]);
    _notifyChanged(['pending_feedback']);
  }

  // ── Pending doctors queue ─────────────────────────────────────────────────

  /// Сохраняет запрос на создание врача в очередь.
  /// [tempLocalId] — отрицательный id, под которым врач уже вставлен в таблицу doctors.
  Future<void> enqueuePendingDoctor({
    required int tempLocalId,
    required int orgId,
    required String fullName,
    required String specialty,
    int? specializationId,
    String? phone,
    String? hobby,
    String? interests,
    String? birthday,
  }) async {
    await db.insert('pending_doctors', {
      'temp_local_id': tempLocalId,
      'org_id': orgId,
      'full_name': fullName,
      'specialty': specialty,
      'specialization_id': specializationId,
      'phone': phone,
      'hobby': hobby,
      'interests': interests,
      'birthday': birthday,
      'created_at': DateTime.now().toIso8601String(),
    });
    _notifyChanged(['pending_doctors']);
  }

  /// Rows still eligible for push (excludes parked/[failed] ones).
  Future<List<Map<String, dynamic>>> getPendingDoctors() async {
    return db.query(
      'pending_doctors',
      where: 'failed IS NULL OR failed = 0',
      orderBy: 'id ASC',
    );
  }

  /// Rows the push loop gave up on — see [markPendingDoctorFailed]. Surfaced
  /// on the sync screen so the offline-entered doctor isn't silently lost.
  Future<List<Map<String, dynamic>>> getFailedPendingDoctors() async {
    return db.query('pending_doctors', where: 'failed = 1', orderBy: 'id ASC');
  }

  Future<void> deletePendingDoctor(int id) async {
    await db.delete('pending_doctors', where: 'id = ?', whereArgs: [id]);
    _notifyChanged(['pending_doctors']);
  }

  /// Parks a pending_doctors row that can never satisfy the API (e.g. queued
  /// before specialization became required) instead of deleting it — keeps
  /// the offline-entered doctor visible until the user deletes it themselves.
  Future<void> markPendingDoctorFailed(int id) async {
    await db.update(
      'pending_doctors',
      {'failed': 1},
      where: 'id = ?',
      whereArgs: [id],
    );
    _notifyChanged(['pending_doctors']);
  }

  /// После успешной синхронизации заменяет temp id на реальный remote id во всех таблицах.
  Future<void> replaceDoctorTempId(int tempId, int remoteId) async {
    await db.update(
      'doctors',
      {'id': remoteId},
      where: 'id = ?',
      whereArgs: [tempId],
    );
    await db.update(
      'visits',
      {'doctor_id': remoteId},
      where: 'doctor_id = ?',
      whereArgs: [tempId],
    );
    _notifyChanged(['doctors', 'visits']);
  }

  // ── Offline-created organisations (pharmacies) ────────────────────────────

  /// Inserts a locally-created organisation row (negative temp id) so it shows
  /// in the list immediately, before the server assigns a real id.
  Future<void> insertLocalOrganisation(Map<String, dynamic> row) async {
    await db.insert(
      'organisations',
      Map<String, dynamic>.from(row),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _notifyChanged(['organisations']);
  }

  Future<void> enqueuePendingOrganization({
    required int tempLocalId,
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
    String? responsible,
    double? latitude,
    double? longitude,
  }) async {
    final ownerUserId = await _storedOwnerUserId();
    await db.insert('pending_organizations', {
      'owner_user_id': ownerUserId,
      'temp_local_id': tempLocalId,
      'name': name,
      'inn': inn,
      'type_id': typeId,
      'region_id': regionId,
      'area_id': areaId,
      'phone': phone,
      'phone2': phone2,
      'phone3': phone3,
      'address': address,
      'category_id': categoryId,
      'hcf_type_id': healthCareFacilityTypeId,
      'revision_status': revisionStatus,
      'responsible': responsible,
      'latitude': latitude,
      'longitude': longitude,
      'created_at': DateTime.now().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    _notifyChanged(['pending_organizations']);
  }

  Future<List<Map<String, dynamic>>> getPendingOrganizations() async {
    final ownerUserId = await _storedOwnerUserId();
    return db.query(
      'pending_organizations',
      where: _ownerWhere(ownerUserId),
      whereArgs: _ownerWhereArgs(ownerUserId),
      orderBy: 'id ASC',
    );
  }

  Future<void> deletePendingOrganization(int id) async {
    await db.delete('pending_organizations', where: 'id = ?', whereArgs: [id]);
    _notifyChanged(['pending_organizations']);
  }

  /// Replaces the negative temp id with the server-assigned id once pushed.
  Future<void> replaceOrganizationTempId(int tempId, int remoteId) async {
    await db.update(
      'organisations',
      {'id': remoteId},
      where: 'id = ?',
      whereArgs: [tempId],
    );
    _notifyChanged(['organisations']);
  }

  // ── Pending org updates queue ─────────────────────────────────────────────

  /// Upsert — одна запись на org_id, новый вызов перезаписывает предыдущий.
  Future<void> enqueuePendingOrgUpdate({
    required int orgId,
    required String name,
    required String address,
    String? phone,
    String? city,
    String? district,
    String? inn,
    String? category,
    String? responsible,
    double? latitude,
    double? longitude,
  }) async {
    await db.insert('pending_org_updates', {
      'org_id': orgId,
      'name': name,
      'address': address,
      'phone': phone,
      'city': city,
      'district': district,
      'inn': inn,
      'category': category,
      'responsible': responsible,
      'latitude': latitude,
      'longitude': longitude,
      'created_at': DateTime.now().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    _notifyChanged(['pending_org_updates']);
  }

  Future<List<Map<String, dynamic>>> getPendingOrgUpdates() async {
    return db.query('pending_org_updates', orderBy: 'id ASC');
  }

  Future<void> deletePendingOrgUpdate(int id) async {
    await db.delete('pending_org_updates', where: 'id = ?', whereArgs: [id]);
    _notifyChanged(['pending_org_updates']);
  }

  // ── Seed from remote ──────────────────────────────────────────────────────

  Future<void> seedFromRemote({
    required List<Map> orgs,
    required List<Map> doctors,
    List<Map> doctorOrgLinks = const [],
    required List<Map> drugs,
    required List<Map> materials,
    required List<Map> visits,
    List<Map> plannedVisits = const [],
    List<Map> favOrgIds = const [],
    List<Map> managers = const [],
    List<Map> dayTypes = const [],
    Map<String, dynamic>? dailyStats,
  }) async {
    final ownerUserId = await _storedOwnerUserId();
    final batch = db.batch();

    for (final org in orgs) {
      batch.insert(
        'organisations',
        Map<String, dynamic>.from(org),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    // Mark favourite organisations.
    final favIds = favOrgIds.map((e) => e['id']).whereType<int>().toSet();
    if (favIds.isNotEmpty) {
      batch.rawUpdate(
        'UPDATE organisations SET is_favorite = 0 WHERE is_favorite = 1',
      );
      for (final id in favIds) {
        batch.rawUpdate(
          'UPDATE organisations SET is_favorite = 1 WHERE id = ?',
          [id],
        );
      }
    }

    for (final doctor in doctors) {
      batch.insert(
        'doctors',
        Map<String, dynamic>.from(doctor),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    for (final link in doctorOrgLinks) {
      batch.insert(
        'doctor_organisations',
        Map<String, dynamic>.from(link),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    for (final drug in drugs) {
      batch.insert(
        'drugs',
        Map<String, dynamic>.from(drug),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    for (final material in materials) {
      final m = Map<String, dynamic>.from(material);
      batch.insert(
        'drug_materials',
        m,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    for (final visit in visits) {
      final v = Map<String, dynamic>.from(visit);
      v['is_synced'] = 1;
      v['owner_user_id'] = ownerUserId;
      batch.insert('visits', v, conflictAlgorithm: ConflictAlgorithm.replace);
    }

    for (final pv in plannedVisits) {
      final row = Map<String, dynamic>.from(pv);
      row['owner_user_id'] = ownerUserId;
      batch.insert(
        'planned_visits',
        row,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    for (final dt in dayTypes) {
      batch.insert(
        'day_types',
        Map<String, dynamic>.from(dt),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    for (final m in managers) {
      batch.insert(
        'managers',
        Map<String, dynamic>.from(m),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    await batch.commit(noResult: true);
    await _applyPendingOrgEdits(db);
    _notifyChanged([
      'organisations',
      'doctors',
      'doctor_organisations',
      'drugs',
      'drug_materials',
      'visits',
      'planned_visits',
      'day_types',
      'managers',
      if (dailyStats != null) 'cached_stats',
    ]);

    if (dailyStats != null) {
      await setCachedStat('daily_stats', dailyStats);
    }
  }

  /// Re-applies queued local organisation edits (pending_org_updates) on top
  /// of freshly pulled server rows, so an offline edit stays visible in the UI
  /// until it is pushed. Server data wins for every org without a pending edit.
  Future<void> _applyPendingOrgEdits(DatabaseExecutor executor) async {
    final pending = await executor.query('pending_org_updates');
    for (final row in pending) {
      final orgId = row['org_id'];
      if (orgId == null) continue;
      await executor.update(
        'organisations',
        {
          'name': row['name'],
          'address': row['address'],
          if (row['phone'] != null) 'phone': row['phone'],
          if (row['city'] != null) 'city': row['city'],
          if (row['district'] != null) 'district': row['district'],
          if (row['inn'] != null) 'inn': row['inn'],
          if (row['category'] != null) 'category': row['category'],
          if (row['responsible'] != null) 'responsible': row['responsible'],
          if (row['latitude'] != null) 'latitude': row['latitude'],
          if (row['longitude'] != null) 'longitude': row['longitude'],
        },
        where: 'id = ?',
        whereArgs: [orgId],
      );
    }
  }

  // ── Planned Visits ────────────────────────────────────────────────────────

  Future<void> upsertPlannedVisits(List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return;
    final ownerUserId = await _storedOwnerUserId();
    final batch = db.batch();
    for (final row in rows) {
      final r = Map<String, dynamic>.from(row)..['owner_user_id'] = ownerUserId;
      // Server plan rows often omit doctor/format fields. Because remote_id is
      // UNIQUE, ConflictAlgorithm.replace would otherwise delete the local row
      // (with its doctor_id/doctor_name/visit_format) and reinsert a stripped
      // one — surfacing a doctorless / wrong-type plan card. Preserve those
      // fields from the existing row when the incoming payload lacks them.
      final remoteId = (r['remote_id'] as num?)?.toInt();
      if (remoteId != null) {
        final existing = await db.query(
          'planned_visits',
          columns: [
            'id',
            'status',
            'doctor_id',
            'doctor_name',
            'visit_format',
            'raw_json',
          ],
          where: 'remote_id = ? AND ${_ownerWhere(ownerUserId)}',
          whereArgs: [remoteId, ..._ownerWhereArgs(ownerUserId)],
          limit: 1,
        );
        if (existing.isNotEmpty) {
          final prev = existing.first;
          // A completed row is a short-lived local tombstone. Keep it hidden
          // if a stale plans/current response arrives before the server view
          // catches up. Reconciliation removes it once the API omits the id.
          if (prev['status'] == 'completed') continue;
          if ((r['doctor_id'] == null) && prev['doctor_id'] != null) {
            r['doctor_id'] = prev['doctor_id'];
          }
          if (('${r['doctor_name'] ?? ''}'.trim().isEmpty) &&
              '${prev['doctor_name'] ?? ''}'.trim().isNotEmpty) {
            r['doctor_name'] = prev['doctor_name'];
          }
          if (('${r['visit_format'] ?? ''}'.trim().isEmpty) &&
              '${prev['visit_format'] ?? ''}'.trim().isNotEmpty) {
            r['visit_format'] = prev['visit_format'];
          }
          if (('${r['raw_json'] ?? ''}'.trim().isEmpty) &&
              '${prev['raw_json'] ?? ''}'.trim().isNotEmpty) {
            r['raw_json'] = prev['raw_json'];
          }
        } else {
          // POST /visits/plans may return only a numeric id. Older app builds
          // consequently left the locally-created row without remote_id, and
          // a later pull inserted a second server row. Stamp the matching
          // local row instead so completing the visit consumes one identity.
          final localTwin = await _findUnstampedPlanTwin(r, ownerUserId);
          if (localTwin != null) {
            batch.update(
              'planned_visits',
              r,
              where: 'id = ?',
              whereArgs: [localTwin],
            );
            continue;
          }
        }
      }
      batch.insert(
        'planned_visits',
        r,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
    _notifyChanged(['planned_visits']);
  }

  Future<int?> _findUnstampedPlanTwin(
    Map<String, dynamic> incoming,
    int? ownerUserId,
  ) async {
    final orgId = (incoming['org_id'] as num?)?.toInt();
    final visitDate = DateTime.tryParse('${incoming['visit_date'] ?? ''}');
    if (orgId == null || visitDate == null) return null;

    final candidates = await db.query(
      'planned_visits',
      columns: ['id', 'visit_date', 'visit_format'],
      where:
          "remote_id IS NULL AND org_id = ? AND status != 'completed' "
          'AND ${_ownerWhere(ownerUserId)}',
      whereArgs: [orgId, ..._ownerWhereArgs(ownerUserId)],
      orderBy: 'id DESC',
    );
    final incomingFormat = '${incoming['visit_format'] ?? ''}'.trim();
    for (final candidate in candidates) {
      final candidateDate = DateTime.tryParse(
        '${candidate['visit_date'] ?? ''}',
      );
      if (candidateDate == null ||
          candidateDate.year != visitDate.year ||
          candidateDate.month != visitDate.month ||
          candidateDate.day != visitDate.day) {
        continue;
      }
      final candidateFormat = '${candidate['visit_format'] ?? ''}'.trim();
      if (incomingFormat.isNotEmpty &&
          candidateFormat.isNotEmpty &&
          incomingFormat != candidateFormat) {
        continue;
      }
      return (candidate['id'] as num?)?.toInt();
    }
    return null;
  }

  /// Reconciles server-origin planned visits with the authoritative set from
  /// the API: deletes local rows that HAVE a remote_id but are no longer
  /// returned by the server (e.g. plan deleted/expired server-side). Rows
  /// without a remote_id are locally-created and never deleted here.
  /// Pass the full set of remote ids the server currently returns (may be
  /// empty — then all stale server rows are removed).
  Future<void> reconcileServerPlannedVisits(Set<int> serverRemoteIds) async {
    final ownerUserId = await _storedOwnerUserId();
    final localServerRows = await db.query(
      'planned_visits',
      columns: ['remote_id'],
      where: 'remote_id IS NOT NULL AND ${_ownerWhere(ownerUserId)}',
      whereArgs: _ownerWhereArgs(ownerUserId),
    );
    final toDelete = <int>[];
    for (final row in localServerRows) {
      final rid = (row['remote_id'] as num?)?.toInt();
      if (rid != null && !serverRemoteIds.contains(rid)) toDelete.add(rid);
    }
    if (toDelete.isEmpty) return;
    final batch = db.batch();
    for (final rid in toDelete) {
      batch.delete(
        'planned_visits',
        where: 'remote_id = ? AND ${_ownerWhere(ownerUserId)}',
        whereArgs: [rid, ..._ownerWhereArgs(ownerUserId)],
      );
    }
    await batch.commit(noResult: true);
    _notifyChanged(['planned_visits']);
  }

  Future<List<Map<String, dynamic>>> getPlannedVisits({
    bool? completedOnly,
  }) async {
    final ownerUserId = await _storedOwnerUserId();
    final conditions = <String>[
      _ownerWhere(ownerUserId, column: 'pv.owner_user_id'),
      if (completedOnly == true) "pv.status = 'completed'",
      if (completedOnly == false) "pv.status != 'completed'",
    ];
    final where = 'WHERE ${conditions.join(' AND ')}';
    // JOIN with organisations to enrich city/district when not present in planned_visits.
    return db.rawQuery('''
      SELECT
        pv.id, pv.remote_id, pv.org_id, pv.org_name, pv.org_type,
        pv.doctor_id, pv.doctor_name, pv.assigned_by,
        pv.visit_date, pv.status, pv.comment, pv.raw_json, pv.visit_format,
        COALESCE(NULLIF(TRIM(COALESCE(pv.city, '')), ''), o.city, '') AS city,
        COALESCE(NULLIF(TRIM(COALESCE(pv.district, '')), ''), o.district, '') AS district
      FROM planned_visits pv
      LEFT JOIN organisations o ON pv.org_id = o.id
      $where
      ORDER BY pv.visit_date DESC
    ''', _ownerWhereArgs(ownerUserId));
  }

  Future<void> clearPlannedVisits() async {
    final ownerUserId = await _storedOwnerUserId();
    await db.delete(
      'planned_visits',
      where: _ownerWhere(ownerUserId),
      whereArgs: _ownerWhereArgs(ownerUserId),
    );
    _notifyChanged(['planned_visits']);
  }

  /// Inserts a locally-created planned visit row. Returns its local autoincrement id.
  Future<int> insertLocalPlannedVisit(Map<String, dynamic> row) async {
    final ownerUserId = await _storedOwnerUserId();
    final values = Map<String, dynamic>.from(row)
      ..['owner_user_id'] = ownerUserId;
    final id = await db.insert(
      'planned_visits',
      values,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _notifyChanged(['planned_visits']);
    return id;
  }

  /// Stamps a server-assigned [remoteId] onto a locally-created planned visit row.
  Future<void> setPlannedVisitRemoteId({
    required int localId,
    required int remoteId,
    Map<String, dynamic>? rawJson,
  }) async {
    final ownerUserId = await _storedOwnerUserId();
    final values = <String, dynamic>{'remote_id': remoteId};
    if (rawJson != null) values['raw_json'] = jsonEncode(rawJson);
    await db.update(
      'planned_visits',
      values,
      where: 'id = ? AND ${_ownerWhere(ownerUserId)}',
      whereArgs: [localId, ..._ownerWhereArgs(ownerUserId)],
    );
    _notifyChanged(['planned_visits']);
  }

  Future<int?> getPlannedVisitRemoteId(int visitId) async {
    final ownerUserId = await _storedOwnerUserId();
    final rows = await db.query(
      'planned_visits',
      columns: ['remote_id'],
      where: '(remote_id = ? OR id = ?) AND ${_ownerWhere(ownerUserId)}',
      whereArgs: [visitId, visitId, ..._ownerWhereArgs(ownerUserId)],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return (rows.first['remote_id'] as num?)?.toInt();
  }

  Future<void> deleteLocalPlannedVisit(int localId) async {
    final ownerUserId = await _storedOwnerUserId();
    await db.delete(
      'planned_visits',
      where: 'id = ? AND ${_ownerWhere(ownerUserId)}',
      whereArgs: [localId, ..._ownerWhereArgs(ownerUserId)],
    );
    _notifyChanged(['planned_visits']);
  }

  Future<void> deletePlannedVisitByRemoteId(int remoteId) async {
    final ownerUserId = await _storedOwnerUserId();
    await db.delete(
      'planned_visits',
      where: '(remote_id = ? OR id = ?) AND ${_ownerWhere(ownerUserId)}',
      whereArgs: [remoteId, remoteId, ..._ownerWhereArgs(ownerUserId)],
    );
    _notifyChanged(['planned_visits']);
  }

  Future<void> completePlannedVisitById(int visitId) async {
    final ownerUserId = await _storedOwnerUserId();
    await db.update(
      'planned_visits',
      {'status': 'completed'},
      where: '(remote_id = ? OR id = ?) AND ${_ownerWhere(ownerUserId)}',
      whereArgs: [visitId, visitId, ..._ownerWhereArgs(ownerUserId)],
    );
    _notifyChanged(['planned_visits']);
  }

  // ── Pending planned visits queue ──────────────────────────────────────────

  Future<void> enqueuePendingPlan({
    required int localPlanId,
    required int orgId,
    required String orgType,
    required List<int> doctorIds,
    required int? visitFormatId,
    required DateTime visitDate,
    String? comment,
  }) async {
    final isoDate = _isoYmd(visitDate);
    final ownerUserId = await _storedOwnerUserId();
    await db.insert('pending_plans', {
      'owner_user_id': ownerUserId,
      'local_plan_id': localPlanId,
      'org_id': orgId,
      'org_type': orgType,
      'doctor_ids_json': jsonEncode(doctorIds),
      'visit_format_id': visitFormatId,
      'start_date': isoDate,
      'end_date': isoDate,
      'comment': comment ?? '',
      'created_at': DateTime.now().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    _notifyChanged(['pending_plans']);
  }

  Future<List<Map<String, dynamic>>> getPendingPlans({
    bool readyOnly = false,
  }) async {
    final ownerUserId = await _storedOwnerUserId();
    final conditions = <String>[_ownerWhere(ownerUserId)];
    final args = <Object?>[..._ownerWhereArgs(ownerUserId)];
    if (readyOnly) {
      conditions.add("(status IS NULL OR status != 'parked')");
      conditions.add('(next_retry_at IS NULL OR next_retry_at <= ?)');
      args.add(DateTime.now().toIso8601String());
    }
    return db.query(
      'pending_plans',
      where: conditions.join(' AND '),
      whereArgs: args,
      orderBy: 'id ASC',
    );
  }

  Future<void> recordPendingPlanFailure({
    required int id,
    required String error,
    required String status,
    DateTime? nextRetryAt,
    DateTime? parkedAt,
    int? httpStatus,
  }) async {
    final rows = await db.query(
      'pending_plans',
      columns: ['attempts'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    final attempts =
        ((rows.isEmpty ? null : rows.first['attempts']) as num?)?.toInt() ?? 0;
    await db.update(
      'pending_plans',
      {
        'attempts': attempts + 1,
        'last_error': error,
        'status': status,
        'next_retry_at': nextRetryAt?.toIso8601String(),
        'parked_at': parkedAt?.toIso8601String(),
        'http_status': httpStatus,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    _notifyChanged(['pending_plans']);
  }

  Future<void> deletePendingPlan(int id) async {
    await db.delete('pending_plans', where: 'id = ?', whereArgs: [id]);
    _notifyChanged(['pending_plans']);
  }

  Future<int> pendingPlansCount() async {
    final ownerUserId = await _storedOwnerUserId();
    final rows = await db.query(
      'pending_plans',
      columns: ['COUNT(*) AS c'],
      where: _ownerWhere(ownerUserId),
      whereArgs: _ownerWhereArgs(ownerUserId),
    );
    return (rows.first['c'] as int?) ?? 0;
  }

  // ── Pending workday queue ─────────────────────────────────────────────────

  Future<void> enqueuePendingWorkdayEvent({
    required int userId,
    required String action,
    int? dayTypeId,
    String? dayTypeName,
    double latitude = 0,
    double longitude = 0,
  }) async {
    await db.insert('pending_workday_events', {
      'user_id': userId,
      'action': action,
      'day_type_id': dayTypeId,
      'day_type_name': dayTypeName,
      'latitude': latitude,
      'longitude': longitude,
      'created_at': DateTime.now().toIso8601String(),
      'status': 'pending',
    });
    _notifyChanged(['pending_workday_events']);
  }

  Future<List<Map<String, dynamic>>> getPendingWorkdayEvents(
    int userId, {
    bool readyOnly = false,
  }) async {
    final where = readyOnly
        ? "user_id = ? AND (status IS NULL OR status != 'parked') AND "
              '(next_retry_at IS NULL OR next_retry_at <= ?)'
        : 'user_id = ?';
    final whereArgs = readyOnly
        ? <Object?>[userId, DateTime.now().toIso8601String()]
        : <Object?>[userId];
    return db.query(
      'pending_workday_events',
      where: where,
      whereArgs: whereArgs,
      orderBy: 'id ASC',
    );
  }

  Future<int> parkedWorkdayEventsCount([int? userId]) async {
    final rows = await db.rawQuery(
      userId == null
          ? "SELECT COUNT(*) AS c FROM pending_workday_events WHERE status = 'parked'"
          : "SELECT COUNT(*) AS c FROM pending_workday_events WHERE user_id = ? AND status = 'parked'",
      userId == null ? const <Object?>[] : <Object?>[userId],
    );
    return Sqflite.firstIntValue(rows) ?? 0;
  }

  Future<int> pendingWorkdayEventsCount([int? userId]) async {
    final rows = await db.rawQuery(
      userId == null
          ? 'SELECT COUNT(*) AS c FROM pending_workday_events'
          : 'SELECT COUNT(*) AS c FROM pending_workday_events WHERE user_id = ?',
      userId == null ? const <Object?>[] : <Object?>[userId],
    );
    return Sqflite.firstIntValue(rows) ?? 0;
  }

  Future<void> deletePendingWorkdayEvent(int id) async {
    await db.delete('pending_workday_events', where: 'id = ?', whereArgs: [id]);
    _notifyChanged(['pending_workday_events']);
  }

  Future<void> recordPendingWorkdayEventFailure({
    required int id,
    required String error,
    String status = 'retryScheduled',
    DateTime? nextRetryAt,
    DateTime? parkedAt,
    int? httpStatus,
  }) async {
    await db.rawUpdate(
      'UPDATE pending_workday_events '
      'SET attempts = attempts + 1, last_error = ?, status = ?, '
      'next_retry_at = ?, parked_at = ?, http_status = ? WHERE id = ?',
      [
        error,
        status,
        nextRetryAt?.toIso8601String(),
        parkedAt?.toIso8601String(),
        httpStatus,
        id,
      ],
    );
    _notifyChanged(['pending_workday_events']);
  }

  Future<void> markPendingWorkdayEventStatus({
    required int id,
    required String status,
    DateTime? nextRetryAt,
    DateTime? parkedAt,
    int? httpStatus,
  }) async {
    await db.update(
      'pending_workday_events',
      {
        'status': status,
        'next_retry_at': nextRetryAt?.toIso8601String(),
        'parked_at': parkedAt?.toIso8601String(),
        'http_status': httpStatus,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    _notifyChanged(['pending_workday_events']);
  }

  static String _isoYmd(DateTime d) {
    final y = d.year.toString().padLeft(4, '0');
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '$y-$m-$day';
  }

  // ── Day Types ─────────────────────────────────────────────────────────────

  Future<void> upsertDayTypes(List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return;
    final batch = db.batch();
    for (final row in rows) {
      batch.insert(
        'day_types',
        Map<String, dynamic>.from(row),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
    _notifyChanged(['day_types']);
  }

  Future<List<Map<String, dynamic>>> getDayTypes() async {
    return db.query('day_types', orderBy: 'id');
  }

  // ── Visit formats (cached from /api/visits/formats) ───────────────────────

  Future<void> upsertVisitFormats(List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return;
    final batch = db.batch();
    for (final row in rows) {
      batch.insert(
        'visit_formats',
        Map<String, dynamic>.from(row),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
    _notifyChanged(['visit_formats']);
  }

  Future<List<Map<String, dynamic>>> getVisitFormats() async {
    return db.query('visit_formats', orderBy: 'id');
  }

  // ── Managers ──────────────────────────────────────────────────────────────

  Future<void> upsertManagers(List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return;
    final batch = db.batch();
    for (final row in rows) {
      batch.insert(
        'managers',
        Map<String, dynamic>.from(row),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
    _notifyChanged(['managers']);
  }

  Future<List<Map<String, dynamic>>> getManagers() async {
    return db.query('managers', orderBy: 'full_name');
  }

  // ── Cached Stats ──────────────────────────────────────────────────────────

  Future<void> setCachedStat(String key, Map<String, dynamic> value) async {
    await db.insert('cached_stats', {
      'key': key,
      'value': jsonEncode(value),
      'updated_at': DateTime.now().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    _notifyChanged(['cached_stats']);
  }

  Future<Map<String, dynamic>?> getCachedStat(String key) async {
    final rows = await db.query(
      'cached_stats',
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final value = rows.first['value'] as String?;
    if (value == null) return null;
    try {
      return jsonDecode(value) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<void> clearCachedStats() async {
    await db.delete('cached_stats');
    _notifyChanged(['cached_stats']);
  }

  // ── Favourite Organisations ───────────────────────────────────────────────

  Future<void> updateOrgFavorite(int orgId, bool isFavorite) async {
    await db.update(
      'organisations',
      {'is_favorite': isFavorite ? 1 : 0},
      where: 'id = ?',
      whereArgs: [orgId],
    );
    _notifyChanged(['organisations']);
  }

  Future<void> clearOrgFavorites() async {
    await db.update('organisations', {'is_favorite': 0});
    _notifyChanged(['organisations']);
  }

  Future<List<Map<String, dynamic>>> getFavoriteOrgs({String? type}) async {
    final conditions = ['is_favorite = 1'];
    final args = <dynamic>[];
    if (type != null) {
      conditions.add('type = ?');
      args.add(type);
    }
    return db.rawQuery(
      'SELECT * FROM organisations WHERE ${conditions.join(' AND ')} ORDER BY name',
      args,
    );
  }

  Future<void> replaceRemoteSnapshotPreservingUnsynced({
    required List<Map> orgs,
    required List<Map> doctors,
    List<Map> doctorOrgLinks = const [],
    bool replaceDoctors = true,
    required List<Map> drugs,
    required List<Map> materials,
    required List<Map> visits,
    List<Map> plannedVisits = const [],
    List<Map> favOrgIds = const [],
    List<Map> managers = const [],
    List<Map> dayTypes = const [],
    Map<String, dynamic>? dailyStats,
  }) async {
    final ownerUserId = await _storedOwnerUserId();
    final unsynced = await getVisits(unsyncedOnly: true);
    final pendingPlanRows = await getPendingPlans();
    final pendingPlanIds = pendingPlanRows
        .map((row) => (row['local_plan_id'] as num?)?.toInt())
        .whereType<int>()
        .toList(growable: false);
    final pendingLocalPlans = pendingPlanIds.isEmpty
        ? const <Map<String, dynamic>>[]
        : await db.query(
            'planned_visits',
            where:
                'id IN (${List.filled(pendingPlanIds.length, '?').join(', ')})',
            whereArgs: pendingPlanIds,
          );
    // Offline-created orgs/doctors (negative id, awaiting push in
    // pending_organizations/pending_doctors) live only as mirror rows in
    // these tables — capture them before the wipe so they don't vanish from
    // the UI until they're actually pushed.
    final unsyncedOrgs = await db.query('organisations', where: 'id < 0');
    final unsyncedDoctors = replaceDoctors
        ? await db.query('doctors', where: 'id < 0')
        : const <Map<String, dynamic>>[];
    final cachedDrugImages = await db.query(
      'drugs',
      columns: ['id', 'image_cached_path'],
      where: "image_cached_path IS NOT NULL AND TRIM(image_cached_path) != ''",
    );
    final cachedDrugImageById = <Object?, Object?>{
      for (final row in cachedDrugImages) row['id']: row['image_cached_path'],
    };
    final cachedMaterials = await db.query(
      'drug_materials',
      columns: ['drug_id', 'local_path', 'title', 'file_type', 'cached_path'],
      where: "cached_path IS NOT NULL AND TRIM(cached_path) != ''",
    );
    String materialCacheKey(Map row) =>
        '${row['drug_id']}|${row['local_path'] ?? ''}|'
        '${row['title'] ?? ''}|${row['file_type'] ?? ''}';
    final cachedMaterialPathByKey = <String, Object?>{
      for (final row in cachedMaterials)
        materialCacheKey(row): row['cached_path'],
    };

    await db.transaction((txn) async {
      await txn.delete('organisations');
      if (replaceDoctors) {
        await txn.delete('doctors');
        await txn.delete('doctor_organisations');
      }
      await txn.delete('drugs');
      await txn.delete('drug_materials');
      await txn.delete(
        'visits',
        where: _ownerWhere(ownerUserId),
        whereArgs: _ownerWhereArgs(ownerUserId),
      );
      await txn.delete(
        'planned_visits',
        where: _ownerWhere(ownerUserId),
        whereArgs: _ownerWhereArgs(ownerUserId),
      );
      await txn.delete('day_types');
      await txn.delete('managers');

      for (final org in orgs) {
        await txn.insert(
          'organisations',
          Map<String, dynamic>.from(org),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await _applyPendingOrgEdits(txn);

      for (final org in unsyncedOrgs) {
        await txn.insert(
          'organisations',
          Map<String, dynamic>.from(org),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      final favIds = favOrgIds.map((e) => e['id']).whereType<int>().toSet();
      for (final id in favIds) {
        await txn.rawUpdate(
          'UPDATE organisations SET is_favorite = 1 WHERE id = ?',
          [id],
        );
      }

      for (final doctor in doctors) {
        await txn.insert(
          'doctors',
          Map<String, dynamic>.from(doctor),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      if (replaceDoctors) {
        for (final doctor in unsyncedDoctors) {
          await txn.insert(
            'doctors',
            Map<String, dynamic>.from(doctor),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      }

      for (final link in doctorOrgLinks) {
        await txn.insert(
          'doctor_organisations',
          Map<String, dynamic>.from(link),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      for (final drug in drugs) {
        final row = Map<String, dynamic>.from(drug);
        final id = row['id'];
        final incomingCachedPath = row['image_cached_path']?.toString().trim();
        if ((incomingCachedPath == null || incomingCachedPath.isEmpty) &&
            cachedDrugImageById[id] != null) {
          row['image_cached_path'] = cachedDrugImageById[id];
        }
        await txn.insert(
          'drugs',
          row,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      for (final material in materials) {
        final row = Map<String, dynamic>.from(material);
        final incomingCachedPath = row['cached_path']?.toString().trim();
        if (incomingCachedPath == null || incomingCachedPath.isEmpty) {
          final preserved = cachedMaterialPathByKey[materialCacheKey(row)];
          if (preserved != null) row['cached_path'] = preserved;
        }
        await txn.insert(
          'drug_materials',
          row,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      for (final visit in visits) {
        final v = Map<String, dynamic>.from(visit);
        v['is_synced'] = 1;
        v['owner_user_id'] = ownerUserId;
        await txn.insert(
          'visits',
          v,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      for (final row in unsynced) {
        final v = Map<String, dynamic>.from(row);
        v.remove('id');
        v['is_synced'] = 0;
        v['owner_user_id'] = ownerUserId;
        await txn.insert('visits', v);
      }

      // Keep the original local ids referenced by pending_plans. Restoring
      // these before server rows also prevents AUTOINCREMENT from reusing a
      // pending id for an unrelated remote plan.
      for (final localPlan in pendingLocalPlans) {
        await txn.insert(
          'planned_visits',
          Map<String, dynamic>.from(localPlan),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      for (final pv in plannedVisits) {
        final row = Map<String, dynamic>.from(pv);
        row['owner_user_id'] = ownerUserId;
        await txn.insert(
          'planned_visits',
          row,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      for (final dt in dayTypes) {
        await txn.insert(
          'day_types',
          Map<String, dynamic>.from(dt),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      for (final m in managers) {
        await txn.insert(
          'managers',
          Map<String, dynamic>.from(m),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });

    if (dailyStats != null) {
      await setCachedStat('daily_stats', dailyStats);
    }
    _notifyChanged([
      'organisations',
      if (replaceDoctors) 'doctors',
      if (replaceDoctors) 'doctor_organisations',
      'drugs',
      'drug_materials',
      'visits',
      'planned_visits',
      'day_types',
      'managers',
      if (dailyStats != null) 'cached_stats',
    ]);
  }

  // ── isEmpty ───────────────────────────────────────────────────────────────

  Future<bool> isEmpty() async {
    final result = await db.rawQuery(
      'SELECT COUNT(*) AS cnt FROM organisations',
    );
    final count = Sqflite.firstIntValue(result) ?? 0;
    return count == 0;
  }

  /// Counts the local records used by the offline-data summary.
  ///
  /// SQL belongs to the local data source; repositories should expose this
  /// operation without knowing table names or column predicates.
  Future<Map<String, int>> getLocalTotals() async {
    final ownerUserId = await _storedOwnerUserId();
    Future<int> count(String sql, [List<Object?> args = const []]) async {
      final rows = await db.rawQuery(sql, args);
      if (rows.isEmpty) return 0;
      return (rows.first['c'] as num?)?.toInt() ?? 0;
    }

    return {
      'organizations': await count('SELECT COUNT(*) AS c FROM organisations'),
      'lpu': await count(
        "SELECT COUNT(*) AS c FROM organisations WHERE type = 'lpu'",
      ),
      'pharmacy': await count(
        "SELECT COUNT(*) AS c FROM organisations WHERE type = 'pharmacy'",
      ),
      'distributor': await count(
        "SELECT COUNT(*) AS c FROM organisations WHERE type = 'distributor'",
      ),
      'doctors': await count('SELECT COUNT(*) AS c FROM doctors'),
      'visits': await count(
        'SELECT COUNT(*) AS c FROM visits WHERE ${_ownerWhere(ownerUserId)}',
        _ownerWhereArgs(ownerUserId),
      ),
      'plannedVisits': await count(
        'SELECT COUNT(*) AS c FROM planned_visits '
        'WHERE ${_ownerWhere(ownerUserId)}',
        _ownerWhereArgs(ownerUserId),
      ),
      'drugs': await count('SELECT COUNT(*) AS c FROM drugs'),
      'materials': await count('SELECT COUNT(*) AS c FROM drug_materials'),
    };
  }

  Future<void> setCurrentUserOwner({
    required int userId,
    required String login,
    required String role,
    bool claimLegacyRows = true,
  }) async {
    await setSyncMeta(_ownerUserIdKey, '$userId');
    await setSyncMeta(_ownerLoginKey, login);
    await setSyncMeta(_ownerRoleKey, role);
    // Claim legacy unowned rows only when no prior login is known or when the
    // authenticated login matches it. An account switch must leave ambiguous
    // legacy rows unowned rather than expose them to the new account.
    if (claimLegacyRows) {
      await _assignUnownedRowsToStoredOwner(db);
    }
  }

  Future<({int? userId, String? login, String? role})>
  getCurrentUserOwner() async {
    final userIdRaw = await getSyncMeta(_ownerUserIdKey);
    final login = await getSyncMeta(_ownerLoginKey);
    final role = await getSyncMeta(_ownerRoleKey);
    return (userId: int.tryParse(userIdRaw ?? ''), login: login, role: role);
  }

  Future<bool> matchesCurrentUserOwner({required String login}) async {
    final owner = await getCurrentUserOwner();
    return owner.login != null && owner.login == login;
  }

  Future<bool> hasUsableOfflineSessionForLogin(String login) async {
    if (!await matchesCurrentUserOwner(login: login)) return false;
    return !(await isEmpty());
  }

  Future<void> clearCurrentUserOwner() async {
    await db.delete(
      'sync_meta',
      where: 'key IN (?, ?, ?)',
      whereArgs: [_ownerUserIdKey, _ownerLoginKey, _ownerRoleKey],
    );
  }

  Future<void> clearUserScopedData() async {
    await db.transaction((txn) async {
      await txn.update(
        'organisations',
        {'is_favorite': 0},
        where: 'is_favorite = ?',
        whereArgs: [1],
      );
      await txn.update(
        'doctors',
        {'is_favorite': 0},
        where: 'is_favorite = ?',
        whereArgs: [1],
      );
      await txn.update('drugs', {'documents_count': 0});
      for (final table in const [
        'drug_materials',
        'day_types',
        'managers',
        'cached_stats',
        'pending_feedback',
        'pending_favorites',
        'pending_doctors',
        'pending_org_updates',
      ]) {
        await txn.delete(table);
      }
      await txn.delete(
        'sync_meta',
        where: 'key IN (?, ?, ?, ?, ?, ?, ?)',
        whereArgs: [
          _ownerUserIdKey,
          _ownerLoginKey,
          _ownerRoleKey,
          'last_pull_at',
          'last_delta_pull_at',
          'last_app_activity_at',
          'last_push_at',
        ],
      );
    });
    _notifyChanged([
      'organisations',
      'doctors',
      'drugs',
      'drug_materials',
      'visits',
      'planned_visits',
      'day_types',
      'managers',
      'cached_stats',
      'pending_feedback',
      'pending_favorites',
      'pending_doctors',
      'pending_org_updates',
    ]);
  }

  // ── Organisations ─────────────────────────────────────────────────────────

  Future<List<Map<String, dynamic>>> getOrganisations({
    String? type,
    String? query,
  }) async {
    final conditions = <String>[];
    final args = <dynamic>[];

    if (type != null) {
      conditions.add('type = ?');
      args.add(type);
    }

    if (query != null && query.isNotEmpty) {
      conditions.add('(name LIKE ? OR address LIKE ? OR city LIKE ?)');
      final like = '%$query%';
      args.addAll([like, like, like]);
    }

    final where = conditions.isEmpty ? '' : 'WHERE ${conditions.join(' AND ')}';
    return db.rawQuery(
      'SELECT * FROM organisations $where ORDER BY name',
      args,
    );
  }

  Future<Map<String, dynamic>?> getOrganisationById(int id) async {
    final rows = await db.query(
      'organisations',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  Future<void> updateOrganisation({
    required int id,
    String? name,
    String? address,
    String? city,
    String? district,
    String? inn,
    String? category,
    String? responsible,
    String? phone,
    double? latitude,
    double? longitude,
    String? updatedAt,
    String? rawJson,
  }) async {
    await db.update(
      'organisations',
      {
        'name': ?name,
        'address': ?address,
        'city': ?city,
        'district': ?district,
        'inn': ?inn,
        'category': ?category,
        'responsible': ?responsible,
        'phone': ?phone,
        'latitude': ?latitude,
        'longitude': ?longitude,
        'updated_at': ?updatedAt,
        'raw_json': ?rawJson,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    _notifyChanged(['organisations']);
  }

  // ── Doctors ───────────────────────────────────────────────────────────────

  Future<List<Map<String, dynamic>>> getDoctors({
    int? orgId,
    String? query,
    bool includeGlobalFallback = true,
  }) async {
    String queryFilter = '';
    final args = <dynamic>[];

    if (query != null && query.isNotEmpty) {
      queryFilter = ' AND (full_name LIKE ? OR specialty LIKE ?)';
      final like = '%$query%';
      args.addAll([like, like]);
    }

    if (orgId != null) {
      final linked = await db.rawQuery(
        '''SELECT DISTINCT d.* FROM doctors d
           INNER JOIN doctor_organisations rel ON rel.doctor_id = d.id
           WHERE rel.organisation_id = ?$queryFilter
           ORDER BY d.full_name''',
        [orgId, ...args],
      );
      if (linked.isNotEmpty) return linked;

      // Primary: doctors explicitly linked to this org
      final orgSpecific = await db.rawQuery(
        'SELECT * FROM doctors WHERE organisation_id = ?$queryFilter ORDER BY full_name',
        [orgId, ...args],
      );
      if (orgSpecific.isNotEmpty) return orgSpecific;

      // Fallback 1: doctors previously used in visits to this org
      final fromVisits = await db.rawQuery(
        '''SELECT DISTINCT d.* FROM doctors d
           INNER JOIN visits v ON v.doctor_id = d.id
           WHERE v.org_id = ? AND d.id IS NOT NULL$queryFilter
           ORDER BY d.full_name''',
        [orgId, ...args],
      );
      if (fromVisits.isNotEmpty) return fromVisits;

      if (!includeGlobalFallback) return const <Map<String, dynamic>>[];

      // Fallback 2: global doctors (organisation_id = 0 or NULL) — synced without org association
      return db.rawQuery(
        'SELECT * FROM doctors WHERE (organisation_id = 0 OR organisation_id IS NULL)$queryFilter ORDER BY full_name',
        args,
      );
    }

    final where = queryFilter.isEmpty
        ? ''
        : 'WHERE ${queryFilter.substring(5)}';
    return db.rawQuery('SELECT * FROM doctors $where ORDER BY full_name', args);
  }

  Future<int> insertDoctor(Map<String, dynamic> doctor) async {
    final id = await db.insert(
      'doctors',
      doctor,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _notifyChanged(['doctors']);
    return id;
  }

  Future<void> upsertDoctors(List<Map<String, dynamic>> doctors) async {
    if (doctors.isEmpty) return;
    final batch = db.batch();
    for (final row in doctors) {
      final id = row['id'];
      if (row['is_deleted'] == true || row['is_deleted'] == 1) {
        if (id != null) {
          batch.delete('doctors', where: 'id = ?', whereArgs: [id]);
        }
      } else {
        final r = Map<String, dynamic>.from(row)..remove('is_deleted');
        batch.insert(
          'doctors',
          r,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
    await batch.commit(noResult: true);
    _notifyChanged(['doctors']);
  }

  Future<void> upsertDoctorOrganisationLinks(
    List<Map<String, dynamic>> links,
  ) async {
    if (links.isEmpty) return;
    final batch = db.batch();
    for (final link in links) {
      batch.insert(
        'doctor_organisations',
        Map<String, dynamic>.from(link),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
    _notifyChanged(['doctor_organisations']);
  }

  Future<int> updateDoctorFavorite(int doctorId, bool isFavorite) async {
    final count = await db.update(
      'doctors',
      {
        'is_favorite': isFavorite ? 1 : 0,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [doctorId],
    );
    _notifyChanged(['doctors']);
    return count;
  }

  Future<List<Map<String, dynamic>>> getFavoriteDoctors() {
    return db.rawQuery(
      'SELECT * FROM doctors WHERE is_favorite = 1 ORDER BY full_name',
    );
  }

  Future<Map<String, dynamic>?> getDoctorById(int id) async {
    final rows = await db.query(
      'doctors',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  /// Resolves the organisation a doctor belongs to, even when the doctor row's
  /// own `organisation_id` column is 0/NULL (common for globally-synced doctors).
  /// Falls back to the `doctor_organisations` link table, then to the most
  /// recent visit's org. Returns null when no association can be found.
  Future<int?> getPrimaryOrgIdForDoctor(int doctorId) async {
    final ownerUserId = await _storedOwnerUserId();
    final direct = await db.query(
      'doctors',
      columns: ['organisation_id'],
      where: 'id = ?',
      whereArgs: [doctorId],
      limit: 1,
    );
    final directOrg =
        (direct.isEmpty ? null : direct.first['organisation_id']) as num?;
    if (directOrg != null && directOrg.toInt() > 0) return directOrg.toInt();

    final linked = await db.rawQuery(
      'SELECT organisation_id FROM doctor_organisations WHERE doctor_id = ? LIMIT 1',
      [doctorId],
    );
    final linkedOrg =
        (linked.isEmpty ? null : linked.first['organisation_id']) as num?;
    if (linkedOrg != null && linkedOrg.toInt() > 0) return linkedOrg.toInt();

    final fromVisit = await db.rawQuery(
      'SELECT org_id FROM visits WHERE doctor_id = ? AND org_id IS NOT NULL '
      'AND ${_ownerWhere(ownerUserId)} '
      'ORDER BY created_at DESC LIMIT 1',
      [doctorId, ..._ownerWhereArgs(ownerUserId)],
    );
    final visitOrg =
        (fromVisit.isEmpty ? null : fromVisit.first['org_id']) as num?;
    if (visitOrg != null && visitOrg.toInt() > 0) return visitOrg.toInt();

    return null;
  }

  Future<List<int>> getOrganizationIdsForDoctor(int doctorId) async {
    final ownerUserId = await _storedOwnerUserId();
    final rows = await db.rawQuery(
      'SELECT organisation_id AS org_id FROM doctors '
      'WHERE id = ? AND organisation_id > 0 '
      'UNION SELECT organisation_id AS org_id FROM doctor_organisations '
      'WHERE doctor_id = ? AND organisation_id > 0 '
      'UNION SELECT org_id FROM visits WHERE doctor_id = ? AND org_id > 0 '
      'AND ${_ownerWhere(ownerUserId)}',
      [doctorId, doctorId, doctorId, ..._ownerWhereArgs(ownerUserId)],
    );
    final ids = <int>{};
    for (final row in rows) {
      final id = (row['org_id'] as num?)?.toInt();
      if (id != null && id > 0) ids.add(id);
    }
    return List.unmodifiable(ids);
  }

  Future<int> getFavoriteDoctorsCount() async {
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM doctors WHERE is_favorite = 1',
    );
    return (rows.first['c'] as int?) ?? 0;
  }

  Future<void> clearDoctorFavorites() async {
    await db.update('doctors', {
      'is_favorite': 0,
      'updated_at': DateTime.now().toIso8601String(),
    });
    _notifyChanged(['doctors']);
  }

  // ── Drugs ─────────────────────────────────────────────────────────────────

  Future<List<Map<String, dynamic>>> getDrugs({
    String? query,
    bool onlyWithPositivePrice = true,
    bool onlyWithDocuments = false,
    bool onlyCatalogueBindings = false,
  }) async {
    final conditions = <String>[];
    final args = <dynamic>[];

    if (onlyWithPositivePrice) {
      conditions.add('price > 0');
    }

    if (onlyWithDocuments) {
      conditions.add('documents_count > 0');
    }

    if (onlyCatalogueBindings) {
      conditions.add('is_catalogue_binding = 1');
    }

    if (query != null && query.isNotEmpty) {
      conditions.add('(name LIKE ? OR manufacturer LIKE ?)');
      final like = '%$query%';
      args.addAll([like, like]);
    }

    final where = conditions.isEmpty ? '' : 'WHERE ${conditions.join(' AND ')}';
    return db.rawQuery('SELECT * FROM drugs $where ORDER BY name', args);
  }

  Future<void> upsertDrugs(List<Map<String, dynamic>> drugs) async {
    if (drugs.isEmpty) return;
    await db.transaction((txn) async {
      await _upsertDrugRows(txn, drugs);
    });
    _notifyChanged(['drugs']);
  }

  Future<void> clearDrugCatalogueBindings() async {
    await db.update('drugs', {'is_catalogue_binding': 0});
    _notifyChanged(['drugs']);
  }

  Future<void> replaceDrugCatalogueBindings(
    List<Map<String, dynamic>> drugs,
  ) async {
    if (drugs.isEmpty) return;
    final now = DateTime.now().toIso8601String();
    final rows = drugs
        .map(
          (drug) => <String, dynamic>{
            ...drug,
            'is_catalogue_binding': 1,
            'updated_at': drug['updated_at'] ?? now,
          },
        )
        .toList(growable: false);
    await db.transaction((txn) async {
      await txn.update('drugs', {'is_catalogue_binding': 0});
      await _upsertDrugRows(txn, rows);
    });
    _notifyChanged(['drugs']);
  }

  Future<List<Map<String, dynamic>>> getPharmacyPriceLots(
    int organizationId,
  ) async {
    final ownerUserId = await _storedOwnerUserId();
    if (ownerUserId == null) return const [];
    return db.rawQuery(
      '''
      SELECT lots.*, drugs.image_cached_path
      FROM pharmacy_price_lots AS lots
      LEFT JOIN drugs ON drugs.id = lots.binding_drug_id
      WHERE lots.owner_user_id = ? AND lots.organization_id = ?
      ORDER BY lots.name COLLATE NOCASE, lots.stock_id
    ''',
      [ownerUserId, organizationId],
    );
  }

  Future<void> replacePharmacyPriceLots({
    required int organizationId,
    required List<Map<String, dynamic>> lots,
  }) async {
    final ownerUserId = await _storedOwnerUserId();
    if (ownerUserId == null) return;
    if (lots.isEmpty) return;
    int? parseId(Object? value) =>
        value is num ? value.toInt() : int.tryParse('${value ?? ''}');
    final validLots = lots
        .where((lot) {
          final stockId = parseId(lot['current_stock_id']);
          final drugId = parseId(lot['id']);
          return stockId != null && stockId > 0 && drugId != null && drugId > 0;
        })
        .toList(growable: false);
    if (validLots.isEmpty) return;
    await db.transaction((txn) async {
      final batch = txn.batch();
      batch.delete(
        'pharmacy_price_lots',
        where: 'owner_user_id = ? AND organization_id = ?',
        whereArgs: [ownerUserId, organizationId],
      );
      for (final lot in validLots) {
        final stockId = parseId(lot['current_stock_id']);
        final drugId = parseId(lot['id']);
        batch.insert('pharmacy_price_lots', {
          'owner_user_id': ownerUserId,
          'organization_id': organizationId,
          'stock_id': stockId,
          'drug_id': drugId,
          'binding_drug_id': lot['binding_drug_id'],
          'dictionary_drug_id': lot['dictionary_drug_id'],
          'name': lot['name'] ?? '',
          'manufacturer': lot['manufacturer'] ?? '',
          'price': lot['price'] ?? 0,
          'serial_number': lot['serial_number'],
          'expiry_date': lot['expiry_date'],
          'main_stock': lot['main_stock'],
          'stock': lot['stock'],
          'remains_stock': lot['remains_stock'],
          'units_per_package': lot['units_per_package'],
          'has_list_price':
              lot['has_list_price'] == true || lot['has_list_price'] == 1
              ? 1
              : 0,
          'image_url': lot['image_url'],
          'updated_at': lot['updated_at'] ?? DateTime.now().toIso8601String(),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
    });
    _notifyChanged(['pharmacy_price_lots']);
  }

  /// A snapshot covering less than this share of the currently orderable rows
  /// is treated as truncated rather than as a shrunken catalogue.
  static const _priceListReplaceMinRatio = 0.5;

  /// Applies a non-empty price-list response as the authoritative order
  /// catalogue while preserving drug metadata and cached images for offline
  /// knowledge/detailing screens.
  ///
  /// Returns false when the snapshot looked truncated and was merged instead of
  /// replacing: zeroing rows the response never covered would silently drop
  /// them from [getDrugs], which filters on `price > 0`.
  Future<bool> replaceOrderPriceList(List<Map<String, dynamic>> drugs) async {
    if (drugs.isEmpty) return false;
    var replaced = false;
    await db.transaction((txn) async {
      final orderable =
          Sqflite.firstIntValue(
            await txn.rawQuery('''
          SELECT COUNT(*) FROM drugs
          WHERE price > 0 OR current_stock_id IS NOT NULL
        '''),
          ) ??
          0;
      replaced =
          orderable == 0 ||
          drugs.length >= orderable * _priceListReplaceMinRatio;
      if (replaced) {
        await txn.rawUpdate('''
          UPDATE drugs
          SET price = 0,
              serial_number = NULL,
              expiry_date = NULL,
              main_stock = 0,
              stock = 0,
              remains_stock = 0,
              current_stock_id = NULL,
              has_list_price = 0
          WHERE price > 0 OR current_stock_id IS NOT NULL
        ''');
      }
      await _upsertDrugRows(txn, drugs);
    });
    _notifyChanged(['drugs']);
    return replaced;
  }

  Future<void> _upsertDrugRows(
    DatabaseExecutor executor,
    List<Map<String, dynamic>> drugs,
  ) async {
    for (final row in drugs) {
      final r = Map<String, dynamic>.from(row);
      final id = r['id'];
      if (id == null) continue;
      final existingImage = await executor.query(
        'drugs',
        columns: ['image_cached_path'],
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      final incomingCachedPath = r['image_cached_path']?.toString().trim();
      if ((incomingCachedPath == null || incomingCachedPath.isEmpty) &&
          existingImage.isNotEmpty) {
        r['image_cached_path'] = existingImage.first['image_cached_path'];
      }

      // Preserve current_stock_id / binding_drug_id if the incoming row
      // doesn't have them (delta-sync rows don't include price-list fields).
      if (!r.containsKey('current_stock_id') || r['current_stock_id'] == null) {
        r.remove('current_stock_id');
      }
      if (!r.containsKey('binding_drug_id') || r['binding_drug_id'] == null) {
        r.remove('binding_drug_id');
      }
      if (!r.containsKey('dictionary_drug_id') ||
          r['dictionary_drug_id'] == null) {
        r.remove('dictionary_drug_id');
      }
      for (final stockKey in ['stock', 'main_stock', 'remains_stock']) {
        if (!r.containsKey(stockKey) || r[stockKey] == null) {
          r.remove(stockKey);
        }
      }
      final imageUrl = r['image_url']?.toString().trim();
      if (imageUrl == null || imageUrl.isEmpty) {
        r.remove('image_url');
      }
      // Catalogue (bindings) rows carry no price; never overwrite an existing
      // price-list price with a missing/zero value.
      final priceVal = r['price'];
      final priceNum = priceVal is num
          ? priceVal.toDouble()
          : double.tryParse('${priceVal ?? ''}');
      if (priceNum == null || priceNum <= 0) {
        r.remove('price');
      }
      final documentsCount = r['documents_count'];
      final documentsCountValue = documentsCount is num
          ? documentsCount.toInt()
          : int.tryParse('${documentsCount ?? ''}');
      if (!r.containsKey('documents_count') ||
          documentsCountValue == null ||
          documentsCountValue <= 0) {
        r.remove('documents_count');
      }

      final existing = await executor.query(
        'drugs',
        columns: ['id'],
        where: 'id = ?',
        whereArgs: [id],
      );
      if (existing.isEmpty) {
        await executor.insert(
          'drugs',
          r,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      } else {
        await executor.update('drugs', r, where: 'id = ?', whereArgs: [id]);
      }
    }
  }

  Future<void> upsertDrugMaterials(List<Map<String, dynamic>> materials) async {
    if (materials.isEmpty) return;
    final drugIds = materials
        .map((m) => m['drug_id'])
        .whereType<int>()
        .toSet()
        .toList();
    await db.transaction((txn) async {
      // Preserve cached_path values keyed by (drug_id, local_path)
      final cachedPaths = <String, String>{};
      for (final id in drugIds) {
        final existing = await txn.query(
          'drug_materials',
          columns: ['drug_id', 'local_path', 'cached_path'],
          where: 'drug_id = ?',
          whereArgs: [id],
        );
        for (final row in existing) {
          final cp = row['cached_path'] as String?;
          if (cp != null && cp.isNotEmpty) {
            final key = '${row['drug_id']}:${row['local_path']}';
            cachedPaths[key] = cp;
          }
        }
        await txn.delete(
          'drug_materials',
          where: 'drug_id = ?',
          whereArgs: [id],
        );
      }
      for (final row in materials) {
        final r = Map<String, dynamic>.from(row)..remove('id');
        final key = '${r['drug_id']}:${r['local_path']}';
        if (cachedPaths.containsKey(key)) {
          r['cached_path'] = cachedPaths[key];
        }
        await txn.insert('drug_materials', r);
      }
    });
    _notifyChanged(['drug_materials']);
  }

  Future<void> replaceDrugMaterialsSnapshot(
    List<Map<String, dynamic>> materials,
  ) async {
    final cachedRows = await db.query(
      'drug_materials',
      columns: ['drug_id', 'local_path', 'cached_path'],
      where: "cached_path IS NOT NULL AND TRIM(cached_path) != ''",
    );
    final cachedByKey = <String, String>{
      for (final row in cachedRows)
        '${row['drug_id']}:${row['local_path']}': row['cached_path']! as String,
    };
    await db.transaction((txn) async {
      await txn.delete('drug_materials');
      for (final material in materials) {
        final row = Map<String, dynamic>.from(material)..remove('id');
        final key = '${row['drug_id']}:${row['local_path']}';
        final cachedPath = row['cached_path']?.toString().trim();
        if ((cachedPath == null || cachedPath.isEmpty) &&
            cachedByKey.containsKey(key)) {
          row['cached_path'] = cachedByKey[key];
        }
        await txn.insert('drug_materials', row);
      }
    });
    _notifyChanged(['drug_materials']);
  }

  Future<void> updateMaterialCachedPath(int id, String localPath) async {
    await db.update(
      'drug_materials',
      {'cached_path': localPath},
      where: 'id = ?',
      whereArgs: [id],
    );
    _notifyChanged(['drug_materials']);
  }

  Future<List<Map<String, dynamic>>> getMaterialsToCache() async {
    return db.query(
      'drug_materials',
      where:
          "local_path IS NOT NULL AND local_path != '' AND (cached_path IS NULL OR cached_path = '')",
    );
  }

  Future<void> updateDrugImageCachedPath(int drugId, String localPath) async {
    await db.update(
      'drugs',
      {'image_cached_path': localPath},
      where: 'id = ?',
      whereArgs: [drugId],
    );
    _notifyChanged(['drugs']);
  }

  Future<List<Map<String, dynamic>>> getDrugImagesToCache() async {
    return db.rawQuery(
      'SELECT id, image_url, image_cached_path FROM drugs '
      "WHERE image_url IS NOT NULL AND TRIM(image_url) != ''",
    );
  }

  Future<void> updateDrugDocumentsCount(int drugId, int count) async {
    await db.update(
      'drugs',
      {'documents_count': count},
      where: 'id = ?',
      whereArgs: [drugId],
    );
    _notifyChanged(['drugs']);
  }

  /// Clears documents_count for every drug. Called before re-applying the fresh
  /// counts from /api/Documents so drugs that no longer have any documents stop
  /// appearing in the knowledge base (which filters on documents_count > 0).
  Future<void> resetAllDrugDocumentsCount() async {
    await db.update('drugs', {'documents_count': 0});
    _notifyChanged(['drugs']);
  }

  Future<void> updateDrugName(int drugId, String name) async {
    await db.update(
      'drugs',
      {'name': name},
      where: 'id = ?',
      whereArgs: [drugId],
    );
    _notifyChanged(['drugs']);
  }

  Future<void> upsertOrganisations(List<Map<String, dynamic>> orgs) async {
    if (orgs.isEmpty) return;
    final batch = db.batch();
    for (final row in orgs) {
      final id = row['id'];
      if (row['is_deleted'] == true || row['is_deleted'] == 1) {
        if (id != null) {
          batch.delete('organisations', where: 'id = ?', whereArgs: [id]);
        }
      } else {
        final r = Map<String, dynamic>.from(row)..remove('is_deleted');
        batch.insert(
          'organisations',
          r,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
    await batch.commit(noResult: true);
    await _applyPendingOrgEdits(db);
    _notifyChanged(['organisations']);
  }

  // ── Drug Materials ────────────────────────────────────────────────────────

  Future<List<Map<String, dynamic>>> getDrugMaterials(int drugId) async {
    return db.query(
      'drug_materials',
      where: 'drug_id = ?',
      whereArgs: [drugId],
      orderBy: 'id',
    );
  }

  // ── Visits ────────────────────────────────────────────────────────────────

  Future<List<Map<String, dynamic>>> getVisits({
    bool? unsyncedOnly,
    bool dueForRetryOnly = false,
  }) async {
    final ownerUserId = await _storedOwnerUserId();
    final ownerWhere = _ownerWhere(ownerUserId);
    final ownerArgs = _ownerWhereArgs(ownerUserId);
    if (unsyncedOnly == true) {
      // When [dueForRetryOnly] is set, skip visits whose backoff window has not
      // elapsed yet (next_retry_at in the future) so the push loop does not
      // hammer the server on every reconcile.
      // Visits marked sync_failed are parked: they stay in the DB but are
      // excluded from automatic pushes until the user retries them manually.
      if (dueForRetryOnly) {
        final nowIso = DateTime.now().toIso8601String();
        return db.query(
          'visits',
          where:
              'is_synced = ? AND (sync_failed IS NULL OR sync_failed = 0) '
              'AND (next_retry_at IS NULL OR next_retry_at <= ?) '
              'AND $ownerWhere',
          whereArgs: [0, nowIso, ...ownerArgs],
          orderBy: 'created_at DESC',
        );
      }
      return db.query(
        'visits',
        where:
            'is_synced = ? AND (sync_failed IS NULL OR sync_failed = 0) '
            'AND $ownerWhere',
        whereArgs: [0, ...ownerArgs],
        orderBy: 'created_at DESC',
      );
    }
    return db.query(
      'visits',
      where: ownerWhere,
      whereArgs: ownerArgs,
      orderBy: 'created_at DESC',
    );
  }

  Future<Map<int, int>> getVisitCountsByDoctorIds(List<int> doctorIds) async {
    if (doctorIds.isEmpty) return const <int, int>{};
    final ownerUserId = await _storedOwnerUserId();
    final placeholders = doctorIds.map((_) => '?').join(', ');
    final rows = await db.rawQuery(
      '''
      SELECT doctor_id, COUNT(*) AS cnt
      FROM visits
      WHERE doctor_id IS NOT NULL AND doctor_id IN ($placeholders)
        AND ${_ownerWhere(ownerUserId)}
      GROUP BY doctor_id
      ''',
      [...doctorIds, ..._ownerWhereArgs(ownerUserId)],
    );

    final result = <int, int>{};
    for (final row in rows) {
      final id = (row['doctor_id'] as num?)?.toInt();
      final cnt = (row['cnt'] as num?)?.toInt() ?? 0;
      if (id != null) {
        result[id] = cnt;
      }
    }
    return result;
  }

  Future<int> insertVisit(Map<String, dynamic> visit) async {
    final ownerUserId = await _storedOwnerUserId();
    final v = Map<String, dynamic>.from(visit);
    v['is_synced'] = 0;
    v['owner_user_id'] = ownerUserId;
    final id = await db.insert(
      'visits',
      v,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _notifyChanged(['visits']);
    return id;
  }

  Future<void> deleteVisit(int id) async {
    await db.delete('visits', where: 'id = ?', whereArgs: [id]);
    _notifyChanged(['visits']);
  }

  /// Parks a visit the push loop gave up on (server rejected it, or all retry
  /// attempts were exhausted). The row is kept so field data is never lost:
  /// it disappears from the automatic push queue and shows up in the sync
  /// screen, where the user can retry or explicitly delete it.
  Future<void> markVisitPushFailedPermanently(int id) async {
    await db.update(
      'visits',
      {'sync_failed': 1, 'next_retry_at': null},
      where: 'id = ?',
      whereArgs: [id],
    );
    _notifyChanged(['visits']);
  }

  /// Returns a parked visit to the push queue with a clean retry slate.
  Future<void> retryFailedVisit(int id) async {
    await db.update(
      'visits',
      {'sync_failed': 0, 'push_attempts': 0, 'next_retry_at': null},
      where: 'id = ?',
      whereArgs: [id],
    );
    _notifyChanged(['visits']);
  }

  Future<List<Map<String, dynamic>>> getFailedVisits() async {
    final ownerUserId = await _storedOwnerUserId();
    return db.query(
      'visits',
      where: 'sync_failed = 1 AND ${_ownerWhere(ownerUserId)}',
      whereArgs: _ownerWhereArgs(ownerUserId),
      orderBy: 'created_at DESC',
    );
  }

  /// One-off migration for visits created before the talked_about_drugs payload
  /// format was fixed. Older builds stored drugs as `{drug_name, status:"..."}`,
  /// which the server rejects (HTTP 400 "не указан статус"), so those visits got
  /// parked and never reached the CRM. This rewrites their raw_json to the
  /// server format `{drug_id, status_id, ...}` and re-queues them for push.
  /// Returns the number of visits repaired.
  Future<int> repairLegacyVisitDrugPayloads() async {
    final ownerUserId = await _storedOwnerUserId();
    // Map known drug names → binding id, to recover drug_id for legacy rows.
    final drugRows = await db.query('drugs', columns: ['id', 'name']);
    final nameToId = <String, int>{};
    for (final r in drugRows) {
      final id = (r['id'] as num?)?.toInt();
      final name = (r['name'] as String?)?.trim().toLowerCase();
      if (id != null && name != null && name.isNotEmpty) {
        nameToId[name] = id;
      }
    }

    int statusIdFor(String? legacy) => switch (legacy) {
      'familiar_prescribes' => 4,
      'familiar_not_prescribes' => 5,
      'not_familiar' => 6,
      'other' => 2,
      _ => 2,
    };

    List<dynamic>? convert(dynamic list) {
      if (list is! List) return null;
      var changed = false;
      final out = <dynamic>[];
      for (final e in list) {
        if (e is! Map) {
          out.add(e);
          continue;
        }
        final m = Map<String, dynamic>.from(e);
        // Already in the new format — leave it.
        final hasStatusId = m['status_id'] != null;
        final hasDrugId = m['drug_id'] != null;
        if (hasStatusId && hasDrugId) {
          out.add(m);
          continue;
        }
        if (!hasStatusId && m['status'] is String) {
          m['status_id'] = statusIdFor(m['status'] as String?);
          changed = true;
        }
        if (!hasDrugId) {
          final name = (m['drug_name'] as String?)?.trim().toLowerCase();
          final id = name == null ? null : nameToId[name];
          if (id != null) {
            m['drug_id'] = id;
            changed = true;
          }
        }
        m.putIfAbsent('ball', () => null);
        m.putIfAbsent('comment', () => '');
        m.putIfAbsent('document_ids', () => const <int>[]);
        out.add(m);
      }
      return changed ? out : null;
    }

    // Candidates: unsynced visits (parked or not) that have a raw_json.
    final rows = await db.query(
      'visits',
      where:
          'is_synced = 0 AND raw_json IS NOT NULL AND raw_json != ? '
          'AND ${_ownerWhere(ownerUserId)}',
      whereArgs: ['', ..._ownerWhereArgs(ownerUserId)],
    );

    var repaired = 0;
    for (final row in rows) {
      final id = (row['id'] as num?)?.toInt();
      final rawJson = row['raw_json'] as String?;
      if (id == null || rawJson == null || rawJson.isEmpty) continue;
      Map<String, dynamic> parsed;
      try {
        final decoded = jsonDecode(rawJson);
        if (decoded is! Map) continue;
        parsed = Map<String, dynamic>.from(decoded);
      } catch (_) {
        continue;
      }

      var dirty = false;
      final talked = convert(parsed['talked_about_drugs']);
      if (talked != null) {
        parsed['talked_about_drugs'] = talked;
        dirty = true;
      }
      final presentations = convert(parsed['presentations']);
      if (presentations != null) {
        parsed['presentations'] = presentations;
        dirty = true;
      }
      if (!dirty) continue;

      await db.update(
        'visits',
        {
          'raw_json': jsonEncode(parsed),
          // Re-queue: clear the parked flag and backoff so the push loop retries.
          'sync_failed': 0,
          'push_attempts': 0,
          'next_retry_at': null,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      repaired++;
    }
    if (repaired > 0) _notifyChanged(['visits']);
    return repaired;
  }

  /// Re-resolves stock ids on parked pharmacy orders. Orders whose products
  /// are no longer in the price list stay parked. Returns repaired order count.
  Future<int> repairParkedPharmacyOrderStockIds() async {
    final ownerUserId = await _storedOwnerUserId();
    final drugRows = await db.query(
      'drugs',
      columns: ['id', 'name', 'binding_drug_id', 'current_stock_id'],
      where: 'current_stock_id IS NOT NULL',
    );
    if (drugRows.isEmpty) return 0;

    final byBindingId = <int, Map<String, Object?>>{};
    final byName = <String, Map<String, Object?>>{};
    for (final row in drugRows) {
      final bindingId =
          (row['binding_drug_id'] as num?)?.toInt() ??
          (row['id'] as num?)?.toInt();
      if (bindingId != null) byBindingId[bindingId] = row;
      final name = (row['name'] as String?)?.trim().toLowerCase();
      if (name != null && name.isNotEmpty) byName.putIfAbsent(name, () => row);
    }

    final rows = await db.query(
      'visits',
      where:
          "visit_type = 'order' AND sync_failed = 1 AND raw_json IS NOT NULL "
          "AND raw_json != ? AND ${_ownerWhere(ownerUserId)}",
      whereArgs: ['', ..._ownerWhereArgs(ownerUserId)],
    );

    var repaired = 0;
    for (final row in rows) {
      final id = (row['id'] as num?)?.toInt();
      final rawJson = row['raw_json'] as String?;
      if (id == null || rawJson == null || rawJson.isEmpty) continue;
      Map<String, dynamic> parsed;
      try {
        final decoded = jsonDecode(rawJson);
        if (decoded is! Map) continue;
        parsed = Map<String, dynamic>.from(decoded);
      } catch (_) {
        continue;
      }

      final lines = parsed['drugs'] ?? parsed['items'];
      if (lines is! List || lines.isEmpty) continue;

      var changed = false;
      var unresolved = false;
      final rebuilt = <dynamic>[];
      for (final line in lines) {
        if (line is! Map) {
          rebuilt.add(line);
          continue;
        }
        final m = Map<String, dynamic>.from(line);
        final drugId = (m['drug_id'] as num?)?.toInt();
        final name = (m['drug_name'] as String?)?.trim().toLowerCase();
        final match =
            (drugId == null ? null : byBindingId[drugId]) ??
            (name == null || name.isEmpty ? null : byName[name]);
        if (match == null) {
          unresolved = true;
          rebuilt.add(m);
          continue;
        }
        final stockId = (match['current_stock_id'] as num?)?.toInt();
        final bindingId =
            (match['binding_drug_id'] as num?)?.toInt() ??
            (match['id'] as num?)?.toInt();
        if (stockId != null && m['income_detailing_id'] != stockId) {
          m['income_detailing_id'] = stockId;
          changed = true;
        }
        if (bindingId != null && drugId != bindingId) {
          m['drug_id'] = bindingId;
          changed = true;
        }
        rebuilt.add(m);
      }

      // A partially repaired order would be submitted with the same rejected
      // line, so leave it parked until its products are back in the price list.
      if (!changed || unresolved) continue;

      parsed['drugs'] = rebuilt;
      if (parsed.containsKey('items')) parsed['items'] = rebuilt;

      await db.update(
        'visits',
        {
          'raw_json': jsonEncode(parsed),
          'sync_failed': 0,
          'push_attempts': 0,
          'next_retry_at': null,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      repaired++;
    }
    if (repaired > 0) _notifyChanged(['visits']);
    return repaired;
  }

  Future<int> failedVisitsCount() async {
    final ownerUserId = await _storedOwnerUserId();
    final rows = await db.query(
      'visits',
      columns: ['COUNT(*) AS cnt'],
      where: 'sync_failed = 1 AND ${_ownerWhere(ownerUserId)}',
      whereArgs: _ownerWhereArgs(ownerUserId),
    );
    return Sqflite.firstIntValue(rows) ?? 0;
  }

  Future<int> deleteLegacyTestVisits() async {
    final ownerUserId = await _storedOwnerUserId();
    final count = await db.delete(
      'visits',
      where:
          '(org_name = ? OR notes LIKE ? OR '
          '(visit_type = ? AND doctor_id IS NULL AND remote_id IS NULL)) '
          'AND ${_ownerWhere(ownerUserId)}',
      whereArgs: [
        'Тестовая организация',
        'Офлайн визит %',
        'lpu',
        ..._ownerWhereArgs(ownerUserId),
      ],
    );
    if (count > 0) _notifyChanged(['visits']);
    return count;
  }

  Future<void> updateVisitStatus(int id, String status, {String? notes}) async {
    final values = <String, dynamic>{
      'status': status,
      'is_synced': 0,
      'updated_at': DateTime.now().toIso8601String(),
    };
    if (notes != null) values['notes'] = notes;

    await db.update('visits', values, where: 'id = ?', whereArgs: [id]);
    _notifyChanged(['visits']);
  }

  Future<void> updateVisitStatusByRemoteId(
    int remoteId,
    String status, {
    String? notes,
  }) async {
    final values = <String, dynamic>{
      'status': status,
      'is_synced': 1,
      'updated_at': DateTime.now().toIso8601String(),
    };
    if (notes != null) values['notes'] = notes;

    await db.update(
      'visits',
      values,
      where: 'remote_id = ?',
      whereArgs: [remoteId],
    );
    _notifyChanged(['visits']);
  }

  Future<void> markSynced(List<int> ids) async {
    if (ids.isEmpty) return;
    final placeholders = ids.map((_) => '?').join(', ');
    // Clear retry bookkeeping on success so the row is fully resolved.
    await db.rawUpdate(
      'UPDATE visits SET is_synced = 1, push_attempts = 0, next_retry_at = NULL '
      'WHERE id IN ($placeholders)',
      ids,
    );
    _notifyChanged(['visits']);
  }

  /// Records a failed (transient) push attempt for a visit: increments
  /// [push_attempts] and schedules [next_retry_at] using an exponential-ish
  /// backoff (1m, 5m, 30m, then 60m). Returns the new attempt count.
  Future<int> recordVisitPushFailure(int visitId) async {
    final rows = await db.query(
      'visits',
      columns: ['push_attempts'],
      where: 'id = ?',
      whereArgs: [visitId],
      limit: 1,
    );
    final current = rows.isEmpty
        ? 0
        : ((rows.first['push_attempts'] as num?)?.toInt() ?? 0);
    final attempts = current + 1;
    final backoff = _retryBackoffFor(attempts);
    final nextRetry = DateTime.now().add(backoff).toIso8601String();
    await db.update(
      'visits',
      {'push_attempts': attempts, 'next_retry_at': nextRetry},
      where: 'id = ?',
      whereArgs: [visitId],
    );
    _notifyChanged(['visits']);
    return attempts;
  }

  static Duration _retryBackoffFor(int attempts) {
    switch (attempts) {
      case 1:
        return const Duration(minutes: 1);
      case 2:
        return const Duration(minutes: 5);
      case 3:
        return const Duration(minutes: 30);
      default:
        return const Duration(minutes: 60);
    }
  }

  Future<void> setVisitPushPayload({
    required int visitId,
    String? requestJson,
    String? responseJson,
  }) async {
    await db.update(
      'visits',
      {
        'last_push_request_json': ?requestJson,
        'last_push_response_json': ?responseJson,
      },
      where: 'id = ?',
      whereArgs: [visitId],
    );
    _notifyChanged(['visits']);
  }

  Future<void> updateVisitRemoteId({
    required int localVisitId,
    required int remoteId,
  }) async {
    await db.update(
      'visits',
      {
        'remote_id': remoteId,
        'is_synced': 1,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [localVisitId],
    );
    _notifyChanged(['visits']);
  }

  Future<void> updateVisitRawJson({
    required int localVisitId,
    required String rawJson,
  }) async {
    await db.update(
      'visits',
      {'raw_json': rawJson, 'updated_at': DateTime.now().toIso8601String()},
      where: 'id = ?',
      whereArgs: [localVisitId],
    );
    _notifyChanged(['visits']);
  }

  Future<int> unsyncedCount() async {
    final ownerUserId = await _storedOwnerUserId();
    // Parked (sync_failed) visits are counted separately via
    // [failedVisitsCount] — they need user attention, not another auto-push.
    final visits = await db.query(
      'visits',
      columns: ['COUNT(*) AS cnt'],
      where:
          'is_synced = 0 AND (sync_failed IS NULL OR sync_failed = 0) '
          'AND ${_ownerWhere(ownerUserId)}',
      whereArgs: _ownerWhereArgs(ownerUserId),
    );
    // Pending plan submissions also count as "ожидают отправки" so the badge
    // accurately reflects everything that still needs to reach the server.
    final plans = await db.query(
      'pending_plans',
      columns: ['COUNT(*) AS cnt'],
      where: _ownerWhere(ownerUserId),
      whereArgs: _ownerWhereArgs(ownerUserId),
    );
    final workdayEvents = await db.query(
      'pending_workday_events',
      columns: ['COUNT(*) AS cnt'],
      where: _ownerWhere(ownerUserId, column: 'user_id'),
      whereArgs: _ownerWhereArgs(ownerUserId),
    );
    return (Sqflite.firstIntValue(visits) ?? 0) +
        (Sqflite.firstIntValue(plans) ?? 0) +
        (Sqflite.firstIntValue(workdayEvents) ?? 0);
  }

  // ── Sync Meta ─────────────────────────────────────────────────────────────

  Future<void> setSyncMeta(String key, String value) async {
    await db.insert('sync_meta', {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<String?> getSyncMeta(String key) async {
    final rows = await db.query(
      'sync_meta',
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['value'] as String?;
  }

  Future<int> getMaxLocalSyncId() async {
    Future<int> maxFrom(String table) async {
      final rows = await db.rawQuery('SELECT MAX(sync_id) AS m FROM $table');
      return Sqflite.firstIntValue(rows) ?? 0;
    }

    final values = await Future.wait([
      maxFrom('organisations'),
      maxFrom('doctors'),
      maxFrom('doctor_organisations'),
      maxFrom('drugs'),
    ]);
    return values.fold<int>(0, (max, value) => value > max ? value : max);
  }
}
