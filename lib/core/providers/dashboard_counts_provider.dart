import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lima/core/db/local_database.dart';
import 'package:lima/core/utils/swallowed.dart';

class DashboardCounts {
  final int visitsTodayCount;
  final int lpuTodayCount;
  final int pharmacyTodayCount;
  final int visitsTotalCount;
  final int uniqueVisitedDoctorsCount;
  final double? salesTodayAmount;

  /// False when the local visits read itself failed (e.g. DB error), so the
  /// counts below are a fallback zero rather than a genuinely empty day —
  /// the UI should show that distinction instead of a plain "0".
  final bool isReliable;

  const DashboardCounts({
    required this.visitsTodayCount,
    required this.lpuTodayCount,
    required this.pharmacyTodayCount,
    required this.visitsTotalCount,
    required this.uniqueVisitedDoctorsCount,
    this.salesTodayAmount,
    this.isReliable = true,
  });
}

final dashboardCountsProvider = FutureProvider.autoDispose<DashboardCounts>((
  ref,
) async {
  final db = ref.watch(localDatabaseProvider);
  int cachedToday = 0;
  int cachedLpu = 0;
  int cachedPharmacy = 0;
  int localToday = 0;
  int localLpu = 0;
  int localPharmacy = 0;
  int totalVisits = 0;
  int uniqueDoctors = 0;
  double? salesTodayAmount;

  try {
    final stats = await db.getCachedStat('daily_stats');
    if (stats != null) {
      salesTodayAmount = parseDailySalesTotal(stats);
      final lpu =
          (stats['lpu'] as num?)?.toInt() ??
          (stats['total_lpu_visits'] as num?)?.toInt() ??
          0;
      final pharmacy =
          (stats['pharmacy'] as num?)?.toInt() ??
          (stats['pharmacy_visits_with_orders'] as num?)?.toInt() ??
          0;
      final total = stats['total'] ?? stats['count'] ?? stats['visits_count'];
      if (total is num && lpu == 0 && pharmacy == 0) {
        cachedToday = total.toInt();
      } else {
        cachedLpu = lpu;
        cachedPharmacy = pharmacy;
        cachedToday = lpu + pharmacy;
      }
    }
  } catch (error) {
    logSwallowed(error, 'DashboardCounts.remoteStatistics');
  }

  final localRows = <Map<String, dynamic>>[];
  var isReliable = true;
  try {
    final rows = await db.getVisits();
    localRows.addAll(rows.map((e) => Map<String, dynamic>.from(e)));
    totalVisits = rows.length;
    final now = DateTime.now();
    final todayRows = rows.where((row) {
      final parsed = DateTime.tryParse('${row['created_at'] ?? ''}');
      final dt = parsed?.toLocal();
      if (dt == null) return false;
      return dt.year == now.year && dt.month == now.month && dt.day == now.day;
    }).toList();

    localToday = todayRows.length;
    final localCategories = countLocalVisitCategories(todayRows);
    localLpu = localCategories.lpu;
    localPharmacy = localCategories.pharmacy;

    final doctorIds = rows
        .map((row) => (row['doctor_id'] as num?)?.toInt())
        .whereType<int>()
        .toSet();
    uniqueDoctors = doctorIds.length;
  } catch (error) {
    // The local visits read itself failed — the zero counts below aren't a
    // genuinely empty day, they're a fallback. Surfaced via [isReliable] so
    // the UI can show "—" instead of a misleading "0".
    isReliable = false;
    logSwallowed(error, 'DashboardCounts.localVisits');
  }

  // Count unique doctors from local rows only
  try {
    final doctorKeys = <String>{};
    for (final row in localRows.take(500)) {
      final doctorId = (row['doctor_id'] as num?)?.toInt();
      if (doctorId != null) {
        doctorKeys.add('id:$doctorId');
        continue;
      }
      final doctorName = _safeString(row['doctor_name']);
      if (doctorName.isNotEmpty) {
        doctorKeys.add('name:${doctorName.toLowerCase()}');
      }
    }
    if (doctorKeys.isNotEmpty) uniqueDoctors = doctorKeys.length;
  } catch (error) {
    logSwallowed(error, 'DashboardCounts.uniqueDoctors');
  }

  final useLocal = localToday >= cachedToday;
  return DashboardCounts(
    visitsTodayCount: useLocal ? localToday : cachedToday,
    lpuTodayCount: useLocal ? localLpu : cachedLpu,
    pharmacyTodayCount: useLocal ? localPharmacy : cachedPharmacy,
    visitsTotalCount: totalVisits,
    uniqueVisitedDoctorsCount: uniqueDoctors,
    salesTodayAmount: salesTodayAmount,
    isReliable: isReliable,
  );
});

({int lpu, int pharmacy}) countLocalVisitCategories(
  Iterable<Map<String, dynamic>> rows,
) {
  var lpu = 0;
  var pharmacy = 0;
  for (final row in rows) {
    final type = '${row['visit_type'] ?? ''}'.toLowerCase();
    if (type == 'lpu') {
      lpu++;
    } else if (type.isNotEmpty) {
      // Pharmacy circles and other pharmacy visit types match the web's
      // visit-format classification.
      pharmacy++;
    }
  }
  return (lpu: lpu, pharmacy: pharmacy);
}

double? parseDailySalesTotal(Map<String, dynamic> stats) {
  final value = stats['total_orders_sum'] ?? stats['totalOrdersSum'];
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value.trim());
  return null;
}

String _safeString(Object? v, {String fallback = ''}) {
  if (v == null) return fallback;
  final s = '$v'.trim();
  return s.isEmpty ? fallback : s;
}
