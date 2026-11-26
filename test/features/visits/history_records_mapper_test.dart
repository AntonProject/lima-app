import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lima/features/visits/data/history_records_mapper.dart';
import 'package:lima/features/visits/models/history_records.dart';

void main() {
  test('deduplicates a remote visit and keeps the richer local row', () {
    final records = HistoryRecordsMapper.fromRows([
      {
        'remote_id': 321,
        'org_id': 8,
        'org_name': 'Clinic',
        'visit_type': 'lpu',
        'status': 'planned',
        'created_at': '2026-07-15T10:00:00',
        'updated_at': '2026-07-15T10:00:00',
        'raw_json': jsonEncode({
          'visit_type': 2,
          'organization_name': 'Clinic',
        }),
      },
      {
        'remote_id': 321,
        'org_id': 8,
        'org_name': 'Clinic',
        'visit_type': 'lpu',
        'status': 'completed',
        'doctor_name': 'Dr. Test',
        'created_at': '2026-07-15T10:00:00',
        'updated_at': '2026-07-15T10:30:00',
        'raw_json': jsonEncode({
          'visit_type': 2,
          'organization_name': 'Clinic',
          'doctor_name': 'Dr. Test',
        }),
      },
    ]);

    expect(records, hasLength(1));
    expect(records.single.id, '321');
    expect(records.single.status, 'completed');
    expect(records.single.doctor, 'Dr. Test');
  });

  test('keeps a locally completed order pending until it is synced', () {
    final records = HistoryRecordsMapper.fromRows([
      {
        'id': 9,
        'org_id': 8,
        'org_name': 'Clinic',
        'visit_type': 'order',
        'status': 'completed',
        'is_synced': 0,
        'created_at': '2026-07-15T10:00:00',
        'updated_at': '2026-07-15T10:00:00',
        'raw_json': jsonEncode({'complete': true}),
      },
    ]);

    expect(records.single.syncStatus, 'pending');
    expect(records.single.status, 'pending');
  });

  test('prefers the order status label over the general visit status', () {
    final records = HistoryRecordsMapper.fromRows([
      {
        'remote_id': 81,
        'org_id': 8,
        'org_name': 'Pharmacy',
        'visit_type': 'order',
        'status': 'completed',
        'created_at': '2026-07-15T10:00:00',
        'raw_json': jsonEncode({
          'visit_type': 1,
          'order_status': 2,
          'status_name': 'Завершён',
          'order_status_name': 'Подтверждён оператором',
        }),
      },
    ]);

    expect(records.single.orderStatus, 'Подтверждён оператором');
  });

  test('uses web visit format and order status rules for history type', () {
    final records = HistoryRecordsMapper.fromRows([
      {
        'remote_id': 82,
        'org_id': 8,
        'org_name': 'Pharmacy',
        'visit_type': 1,
        'status': 'completed',
        'created_at': '2026-07-15T10:00:00',
        'raw_json': jsonEncode({
          'visit_type': 1,
          'visit_format': 0,
          'order_status': 0,
          'organization': {'type_id': 1},
        }),
      },
      {
        'remote_id': 83,
        'org_id': 8,
        'org_name': 'Pharmacy',
        'visit_type': 1,
        'status': 'completed',
        'created_at': '2026-07-15T10:01:00',
        'raw_json': jsonEncode({
          'visit_type': 1,
          'visit_format': 1,
          'organization': {'type_id': 1},
        }),
      },
      {
        'remote_id': 84,
        'org_id': 9,
        'org_name': 'Clinic',
        'visit_type': 2,
        'status': 'completed',
        'created_at': '2026-07-15T10:02:00',
        'raw_json': jsonEncode({
          'visit_type': 2,
          'visit_format': 2,
          'organization': {'type_id': 2},
        }),
      },
    ]);

    final typeById = {
      for (final record in records) record.id: (record.type, record.subType),
    };
    expect(typeById, {
      '82': ('pharmacy', 'presentation'),
      '83': ('pharmacy', 'circle'),
      '84': ('lpu', 'double'),
    });
  });

  test('organization pharmacy history includes its stock records', () {
    const pharmacy = HistoryVisitRecord(
      id: '1',
      org: 'Pharmacy',
      date: '25.11.2026',
      type: 'pharmacy',
    );
    const stock = HistoryVisitRecord(
      id: '2',
      org: 'Pharmacy',
      date: '25.11.2026',
      type: 'stock',
    );

    expect(matchesHistoryVisitTypeFilter(pharmacy, 2), isTrue);
    expect(matchesHistoryVisitTypeFilter(stock, 2), isFalse);
    expect(
      matchesHistoryVisitTypeFilter(
        stock,
        2,
        includeStockWithPharmacyHistory: true,
      ),
      isTrue,
    );
  });

  test(
    'uses nested pharmacy circle participant count when flat count is zero',
    () {
      final records = HistoryRecordsMapper.fromRows([
        {
          'remote_id': 85,
          'org_id': 8,
          'org_name': 'Pharmacy',
          'visit_type': 1,
          'status': 'completed',
          'created_at': '2026-07-15T10:00:00',
          'raw_json': jsonEncode({
            'visit_format': 1,
            'participants_count': 0,
            'visit_pharm_circle': {'number_of_participants': 4},
          }),
        },
      ]);

      expect(records.single.participantsCount, 4);
    },
  );

  test('keeps order quantities, totals and product metadata for export', () {
    final records = HistoryRecordsMapper.fromRows([
      {
        'remote_id': 42,
        'org_id': 8,
        'org_name': 'INTERFARMED',
        'visit_type': 'order',
        'status': 'completed',
        'is_synced': 1,
        'created_at': '2026-09-17T10:00:00',
        'updated_at': '2026-09-17T10:00:00',
        'raw_json': jsonEncode({
          'visit_type': 1,
          'total_sum': 1200000,
          'drugs': [
            {
              'drug': {
                'id': 7,
                'drug_id': 70,
                'name': 'ЭССЕНИКС',
                'producer': {'name': 'TEMUR MED'},
              },
              'package': 10,
              'income_detailing_id': 700,
              'drug_id': 70,
              'sale_price': 120000,
              'margin_percent': 12,
              'serial_no': 'S-10',
              'expire_date': '2027-09-17',
            },
          ],
        }),
      },
    ]);

    final item = records.single.orderItems.single;
    expect(item.name, 'ЭССЕНИКС');
    expect(item.manufacturer, 'TEMUR MED');
    expect(item.quantity, 10);
    expect(item.total, 1200000);
    expect(item.marginPercent, 12);
    expect(records.single.markupPercent, isNull);
    expect(item.serialNumber, 'S-10');
    expect(item.expiryDate, '2027-09-17');
    expect(item.currentStockId, 700);
    expect(item.drugId, 70);
    expect(item.bindingDrugId, 7);
    expect(item.dictionaryDrugId, 70);
  });

  test('matches web order total and zero-package fallback', () {
    final records = HistoryRecordsMapper.fromRows([
      {
        'remote_id': 43,
        'org_id': 8,
        'org_name': 'INTERFARMED',
        'visit_type': 'order',
        'status': 'completed',
        'is_synced': 1,
        'created_at': '2026-09-17T10:00:00',
        'updated_at': '2026-09-17T10:00:00',
        'raw_json': jsonEncode({
          'total_sum': 5,
          'drugs': [
            {'drug_name': 'ЭССЕНИКС', 'package': 0, 'sale_price': 120000},
          ],
        }),
      },
    ]);

    expect(records.single.orderItems.single.quantity, 1);
    expect(records.single.orderItems.single.total, 120000);
    expect(records.single.orderTotal, 120000);
  });
}
