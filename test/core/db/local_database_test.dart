import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lima/core/db/local_database.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Map<String, dynamic> _priceListRow({
  required int id,
  required String name,
  double price = 1000,
  int? currentStockId,
  int? bindingDrugId,
  int? dictionaryDrugId,
}) => <String, dynamic>{
  'id': id,
  'name': name,
  'manufacturer': 'TEMUR MED',
  'price': price,
  'serial_number': 'S-$id',
  'expiry_date': '2027-09-17',
  'main_stock': 10,
  'stock': 10,
  'remains_stock': 10,
  'current_stock_id': currentStockId ?? id * 10,
  'binding_drug_id': bindingDrugId ?? id,
  'dictionary_drug_id': dictionaryDrugId ?? id,
  'updated_at': '2026-09-17T00:00:00.000',
};

Map<String, dynamic> _orderVisitRow(List<Map<String, dynamic>> lines) {
  final payload = <String, dynamic>{
    'organization_id': 5,
    'organization_name': '"INTERFARMED"',
    'visit_type': 1,
    'status': 'pending',
    'drugs': lines,
    'items': lines,
  };
  return <String, dynamic>{
    'org_id': 5,
    'org_name': '"INTERFARMED"',
    'visit_type': 'order',
    'status': 'pending',
    'created_at': '2026-09-17T00:00:00.000',
    'updated_at': '2026-09-17T00:00:00.000',
    'raw_json': jsonEncode(payload),
  };
}

Map<String, dynamic> _orderLine({
  required int drugId,
  required int incomeDetailingId,
  required String drugName,
}) => <String, dynamic>{
  'income_detailing_id': incomeDetailingId,
  'drug_id': drugId,
  'drug_name': drugName,
  'package': 10,
  'quantity': 10,
  'sale_price': 120000,
};

void main() {
  final db = LocalDatabase();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    await db.initForTesting(inMemoryDatabasePath);
  });

  Future<List<Map<String, Object?>>> drugsById() =>
      db.db.query('drugs', orderBy: 'id');

  test('lists every linked organisation for a doctor', () async {
    await db.upsertDoctors([
      {
        'id': 901,
        'full_name': 'Test Doctor',
        'organisation_id': 458,
        'is_favorite': 1,
      },
    ]);
    await db.upsertDoctorOrganisationLinks([
      {'doctor_id': 901, 'organisation_id': 458},
      {'doctor_id': 901, 'organisation_id': 771},
    ]);

    expect(
      await db.getOrganizationIdsForDoctor(901),
      unorderedEquals([458, 771]),
    );
  });

  group('legacy visit ownership', () {
    test('same authenticated login claims legacy unowned visits', () async {
      await db.setCurrentUserOwner(userId: 7, login: 'rep-a', role: 'mp');
      await db.db.insert(
        'visits',
        _orderVisitRow([
          _orderLine(drugId: 11, incomeDetailingId: 111, drugName: 'Drug'),
        ]),
      );

      await db.setCurrentUserOwner(userId: 7, login: 'rep-a', role: 'mp');

      final rows = await db.db.query('visits');
      expect(rows.single['owner_user_id'], 7);
      expect(await db.getVisits(), hasLength(1));
    });

    test('account switch leaves ambiguous legacy visits unassigned', () async {
      await db.setCurrentUserOwner(userId: 7, login: 'rep-a', role: 'mp');
      await db.db.insert(
        'visits',
        _orderVisitRow([
          _orderLine(drugId: 11, incomeDetailingId: 111, drugName: 'Drug'),
        ]),
      );

      await db.clearUserScopedData();
      await db.setCurrentUserOwner(
        userId: 8,
        login: 'rep-b',
        role: 'mp',
        claimLegacyRows: false,
      );

      final rows = await db.db.query('visits');
      expect(rows.single['owner_user_id'], isNull);
      expect(await db.getVisits(), isEmpty);
    });
  });

  group('pharma circle catalogue bindings', () {
    test(
      'keeps only the latest binding snapshot in the catalogue filter',
      () async {
        await db.replaceDrugCatalogueBindings([
          {'id': 10, 'name': 'Binding drug', 'manufacturer': 'A'},
        ]);
        await db.upsertDrugs([
          {'id': 20, 'name': 'Price-list only', 'manufacturer': 'B'},
        ]);

        expect(
          await db.getDrugs(
            onlyWithPositivePrice: false,
            onlyCatalogueBindings: true,
          ),
          hasLength(1),
        );

        await db.replaceDrugCatalogueBindings([
          {'id': 20, 'name': 'Now bound', 'manufacturer': 'B'},
        ]);
        final bindings = await db.getDrugs(
          onlyWithPositivePrice: false,
          onlyCatalogueBindings: true,
        );
        expect(bindings.map((row) => row['id']), [20]);
        expect(
          (await db.db.query('drugs', where: 'id = 10')).single['name'],
          'Binding drug',
        );
      },
    );
  });

  group('drug material snapshots', () {
    test(
      'removes stale documents and retains cache paths for current files',
      () async {
        await db.upsertDrugMaterials([
          {
            'drug_id': 1,
            'title': 'Still available',
            'local_path': '/files/current.pdf',
            'cached_path': '/cache/current.pdf',
          },
          {
            'drug_id': 2,
            'title': 'Removed',
            'local_path': '/files/removed.pdf',
            'cached_path': '/cache/removed.pdf',
          },
        ]);

        await db.replaceDrugMaterialsSnapshot([
          {
            'drug_id': 1,
            'title': 'Still available',
            'local_path': '/files/current.pdf',
          },
        ]);

        final current = await db.getDrugMaterials(1);
        expect(current, hasLength(1));
        expect(current.single['cached_path'], '/cache/current.pdf');
        expect(await db.getDrugMaterials(2), isEmpty);
      },
    );
  });

  Future<Map<String, Object?>> firstVisit() async =>
      (await db.db.query('visits', orderBy: 'id')).first;

  Future<List<dynamic>> visitLines(Map<String, Object?> visit) async {
    final decoded = jsonDecode(visit['raw_json'] as String) as Map;
    return decoded['drugs'] as List<dynamic>;
  }

  group('replaceOrderPriceList', () {
    test(
      'caches multiple pharmacy lots independently by organization',
      () async {
        await db.setCurrentUserOwner(userId: 7, login: 'rep-a', role: 'mp');
        await db.replacePharmacyPriceLots(
          organizationId: 458,
          lots: [
            _priceListRow(id: 7, name: 'Drug', currentStockId: 701),
            _priceListRow(id: 7, name: 'Drug', price: 120, currentStockId: 702),
          ],
        );

        final cached = await db.getPharmacyPriceLots(458);
        expect(cached, hasLength(2));
        expect(cached.map((row) => row['stock_id']), [701, 702]);
        expect(await db.getPharmacyPriceLots(459), isEmpty);

        await db.setCurrentUserOwner(
          userId: 8,
          login: 'rep-b',
          role: 'mp',
          claimLegacyRows: false,
        );
        expect(await db.getPharmacyPriceLots(458), isEmpty);
        await db.setCurrentUserOwner(
          userId: 7,
          login: 'rep-a',
          role: 'mp',
          claimLegacyRows: false,
        );
        expect(await db.getPharmacyPriceLots(458), hasLength(2));

        await db.replacePharmacyPriceLots(organizationId: 458, lots: const []);
        expect(await db.getPharmacyPriceLots(458), hasLength(2));
        await db.replacePharmacyPriceLots(
          organizationId: 458,
          lots: [_priceListRow(id: 7, name: 'Drug', currentStockId: 703)],
        );
        expect(
          (await db.getPharmacyPriceLots(458)).map((row) => row['stock_id']),
          [703],
        );
      },
    );

    test('drops products the new snapshot no longer offers', () async {
      await db.replaceOrderPriceList([
        _priceListRow(id: 1, name: 'ЭССЕНИКС'),
        _priceListRow(id: 2, name: 'гепатопротем'),
      ]);

      final replaced = await db.replaceOrderPriceList([
        _priceListRow(id: 1, name: 'ЭССЕНИКС', price: 120000),
      ]);

      expect(replaced, isTrue);
      final rows = await drugsById();
      expect(rows.first['price'], 120000);
      // Still in the catalogue for knowledge screens, but not orderable.
      expect(rows.last['price'], 0);
      expect(rows.last['current_stock_id'], isNull);
      final orderable = await db.getDrugs();
      expect(orderable.map((row) => row['id']), [1]);
    });

    test(
      'stores the list price flag and clears it with the old list',
      () async {
        await db.replaceOrderPriceList([
          {..._priceListRow(id: 1, name: 'ЭССЕНИКС'), 'has_list_price': 1},
          _priceListRow(id: 2, name: 'гепатопротем'),
        ]);
        await db.upsertDrugs([
          {'id': 1, 'name': 'ЭССЕНИКС', 'manufacturer': 'M'},
        ]);

        var rows = await drugsById();
        expect(rows.first['has_list_price'], 1);
        expect(rows.last['has_list_price'], 0);

        await db.replaceOrderPriceList([
          _priceListRow(id: 2, name: 'гепатопротем'),
        ]);

        rows = await drugsById();
        expect(rows.first['has_list_price'], 0);
      },
    );

    test(
      'merges instead of wiping when the snapshot looks truncated',
      () async {
        await db.replaceOrderPriceList([
          _priceListRow(id: 1, name: 'ЭССЕНИКС'),
          _priceListRow(id: 2, name: 'гепатопротем'),
          _priceListRow(id: 3, name: 'метокс'),
          _priceListRow(id: 4, name: 'цефтриаксон'),
        ]);

        final replaced = await db.replaceOrderPriceList([
          _priceListRow(id: 1, name: 'ЭССЕНИКС', price: 999),
        ]);

        expect(replaced, isFalse);
        final orderable = await db.getDrugs();
        expect(orderable.length, 4);
        expect(orderable.first['price'], 999);
      },
    );

    test('replaces when nothing is orderable yet', () async {
      final replaced = await db.replaceOrderPriceList([
        _priceListRow(id: 1, name: 'ЭССЕНИКС'),
      ]);

      expect(replaced, isTrue);
      expect(await db.getDrugs(), hasLength(1));
    });

    test('ignores an empty response', () async {
      await db.replaceOrderPriceList([_priceListRow(id: 1, name: 'ЭССЕНИКС')]);

      expect(await db.replaceOrderPriceList(const []), isFalse);
      expect(await db.getDrugs(), hasLength(1));
    });
  });

  group('repairParkedPharmacyOrderStockIds', () {
    test('re-resolves the stock id and re-queues the order', () async {
      await db.replaceOrderPriceList([
        _priceListRow(id: 11, name: 'ЭССЕНИКС', currentStockId: 999),
      ]);
      final visitId = await db.insertVisit(
        _orderVisitRow([
          _orderLine(drugId: 11, incomeDetailingId: 2666, drugName: 'ЭССЕНИКС'),
        ]),
      );
      await db.markVisitPushFailedPermanently(visitId);

      expect(await db.repairParkedPharmacyOrderStockIds(), 1);

      final visit = await firstVisit();
      expect(visit['sync_failed'], 0);
      final lines = await visitLines(visit);
      expect((lines.single as Map)['income_detailing_id'], 999);
      expect((lines.single as Map)['drug_id'], 11);
      // The legacy alias has to stay in step with the repaired lines.
      final decoded = jsonDecode(visit['raw_json'] as String) as Map;
      expect(decoded['items'], decoded['drugs']);
    });

    test('recovers the binding id by name when the id changed', () async {
      await db.replaceOrderPriceList([
        _priceListRow(
          id: 77,
          name: 'метокс',
          currentStockId: 555,
          bindingDrugId: 77,
        ),
      ]);
      final visitId = await db.insertVisit(
        _orderVisitRow([
          _orderLine(drugId: 2666, incomeDetailingId: 2666, drugName: 'метокс'),
        ]),
      );
      await db.markVisitPushFailedPermanently(visitId);

      expect(await db.repairParkedPharmacyOrderStockIds(), 1);

      final lines = await visitLines(await firstVisit());
      expect((lines.single as Map)['drug_id'], 77);
      expect((lines.single as Map)['income_detailing_id'], 555);
    });

    test('leaves the order parked when one product is gone', () async {
      await db.replaceOrderPriceList([
        _priceListRow(id: 11, name: 'ЭССЕНИКС', currentStockId: 999),
      ]);
      final visitId = await db.insertVisit(
        _orderVisitRow([
          _orderLine(drugId: 11, incomeDetailingId: 2666, drugName: 'ЭССЕНИКС'),
          _orderLine(drugId: 42, incomeDetailingId: 4242, drugName: 'снятый'),
        ]),
      );
      await db.markVisitPushFailedPermanently(visitId);

      expect(await db.repairParkedPharmacyOrderStockIds(), 0);

      final visit = await firstVisit();
      expect(visit['sync_failed'], 1);
      final lines = await visitLines(visit);
      expect((lines.first as Map)['income_detailing_id'], 2666);
    });

    test('does not touch orders that are still queued', () async {
      await db.replaceOrderPriceList([
        _priceListRow(id: 11, name: 'ЭССЕНИКС', currentStockId: 999),
      ]);
      await db.insertVisit(
        _orderVisitRow([
          _orderLine(drugId: 11, incomeDetailingId: 2666, drugName: 'ЭССЕНИКС'),
        ]),
      );

      expect(await db.repairParkedPharmacyOrderStockIds(), 0);

      final lines = await visitLines(await firstVisit());
      expect((lines.single as Map)['income_detailing_id'], 2666);
    });

    test(
      'leaves a parked order alone when its ids are already current',
      () async {
        await db.replaceOrderPriceList([
          _priceListRow(id: 11, name: 'ЭССЕНИКС', currentStockId: 999),
        ]);
        final visitId = await db.insertVisit(
          _orderVisitRow([
            _orderLine(
              drugId: 11,
              incomeDetailingId: 999,
              drugName: 'ЭССЕНИКС',
            ),
          ]),
        );
        await db.markVisitPushFailedPermanently(visitId);

        expect(await db.repairParkedPharmacyOrderStockIds(), 0);
        expect((await firstVisit())['sync_failed'], 1);
      },
    );
  });

  test('schema v25 upgrade adds dictionary drug id column', () async {
    final path =
        '${Directory.systemTemp.path}/lima_v25_${DateTime.now().microsecondsSinceEpoch}.db';
    addTearDown(() async {
      if (db.db.isOpen) await db.db.close();
      await databaseFactory.deleteDatabase(path);
    });

    await db.initForTesting(path);
    await db.setCurrentUserOwner(userId: 7, login: 'legacy', role: 'mp');
    await db.insertVisit(
      _orderVisitRow([
        _orderLine(drugId: 11, incomeDetailingId: 111, drugName: 'ЭССЕНИКС'),
      ]),
    );
    await db.enqueuePendingPlan(
      localPlanId: 1,
      orgId: 5,
      orgType: 'lpu',
      doctorIds: const [3],
      visitFormatId: 1,
      visitDate: DateTime(2026, 9, 17),
    );

    for (final table in const [
      'visits',
      'planned_visits',
      'pending_plans',
      'pending_organizations',
    ]) {
      await db.db.execute('ALTER TABLE $table DROP COLUMN owner_user_id');
    }
    for (final column in const [
      'attempts',
      'last_error',
      'status',
      'next_retry_at',
      'parked_at',
      'http_status',
    ]) {
      await db.db.execute('ALTER TABLE pending_plans DROP COLUMN $column');
    }
    await db.db.execute('ALTER TABLE drugs DROP COLUMN dictionary_drug_id');
    await db.db.execute('PRAGMA user_version = 24');
    await db.db.close();

    await db.initForTesting(path);

    final planColumns = await db.db.rawQuery(
      'PRAGMA table_info(pending_plans)',
    );
    expect(
      planColumns.map((row) => row['name']),
      containsAll([
        'owner_user_id',
        'attempts',
        'last_error',
        'status',
        'next_retry_at',
        'parked_at',
        'http_status',
      ]),
    );
    expect((await db.getVisits()).single['owner_user_id'], 7);
    expect((await db.getPendingPlans()).single['owner_user_id'], 7);
    expect((await db.getPendingPlans()).single['visit_format_id'], 1);
    expect(
      (planColumns.singleWhere(
        (row) => row['name'] == 'visit_format_id',
      ))['notnull'],
      0,
    );
    final drugColumns = await db.db.rawQuery('PRAGMA table_info(drugs)');
    expect(
      drugColumns.map((row) => row['name']),
      containsAll(['dictionary_drug_id', 'is_catalogue_binding']),
    );
    final lotTables = await db.db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
      ['pharmacy_price_lots'],
    );
    expect(lotTables, hasLength(1));
  });

  test(
    'schema v28 upgrade makes pending plan format nullable and preserves rows',
    () async {
      final path =
          '${Directory.systemTemp.path}/lima_v28_${DateTime.now().microsecondsSinceEpoch}.db';
      addTearDown(() async {
        if (db.db.isOpen) await db.db.close();
        await databaseFactory.deleteDatabase(path);
      });

      await db.initForTesting(path);
      await db.setCurrentUserOwner(
        userId: 7,
        login: 'plan-migration',
        role: 'mp',
      );
      await db.enqueuePendingPlan(
        localPlanId: 12,
        orgId: 4201,
        orgType: 'lpu',
        doctorIds: const [],
        visitFormatId: 2,
        visitDate: DateTime(2026, 11, 25),
      );
      await db.db.execute(
        'ALTER TABLE pending_plans RENAME TO pending_plans_current',
      );
      await db.db.execute('''
        CREATE TABLE pending_plans (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          owner_user_id INTEGER,
          local_plan_id INTEGER NOT NULL,
          org_id INTEGER NOT NULL,
          org_type TEXT,
          doctor_ids_json TEXT,
          visit_format_id INTEGER NOT NULL,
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
      await db.db.execute('''
        INSERT INTO pending_plans SELECT * FROM pending_plans_current
      ''');
      await db.db.execute('DROP TABLE pending_plans_current');
      await db.db.execute('PRAGMA user_version = 28');
      await db.db.close();

      await db.initForTesting(path);

      final column = (await db.db.rawQuery(
        'PRAGMA table_info(pending_plans)',
      )).singleWhere((row) => row['name'] == 'visit_format_id');
      expect(column['notnull'], 0);
      final preserved = await db.db.query('pending_plans');
      expect(preserved, hasLength(1));
      expect(preserved.single['local_plan_id'], 12);
      expect(preserved.single['visit_format_id'], 2);

      await db.enqueuePendingPlan(
        localPlanId: 13,
        orgId: 4201,
        orgType: 'lpu',
        doctorIds: const [],
        visitFormatId: null,
        visitDate: DateTime(2026, 11, 25),
      );
      expect((await db.getPendingPlans()).last['visit_format_id'], isNull);
    },
  );
}
