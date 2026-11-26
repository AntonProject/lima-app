import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lima/features/visits/dialogs/visit_detail_dialog.dart';
import 'package:lima/core/i18n/app_i18n.dart';
import 'package:lima/core/theme/app_theme.dart';
import 'package:lima/core/widgets/app_widgets.dart';
import 'package:lima/features/visits/models/history_records.dart';
import 'package:lima/features/visits/providers/history_repository_provider.dart';
import 'package:lima/shell/nav_bar_layout.dart';

class HistoryScreen extends ConsumerStatefulWidget {
  const HistoryScreen({super.key});

  @override
  ConsumerState<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends ConsumerState<HistoryScreen> {
  static const int _pageSize = 10;
  bool _routeParamsApplied = false;
  bool _didAutoOpen = false;
  int? _orgIdFilter;
  String? _visitIdToOpen;
  bool _autoOpenFirst = false;
  List<HistoryVisitRecord> get _records =>
      ref.read(historyViewModelProvider).records;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadVisits());
  }

  Future<void> _loadVisits() async {
    await ref.read(historyViewModelProvider.notifier).load();
    if (mounted) _tryAutoOpenVisit();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_routeParamsApplied) return;
    final params = GoRouterState.of(context).uri.queryParameters;
    final range = params['range'];
    final type = params['type'];
    final orgId = params['orgId'];
    if (orgId != null) _orgIdFilter = int.tryParse(orgId);
    _visitIdToOpen = params['visitId'];
    _autoOpenFirst =
        params['openFirst'] == '1' || params['openFirst'] == 'true';
    if (_orgIdFilter != null && !_autoOpenFirst) {
      // By default, when opening history from a specific organisation
      // we show details immediately for the latest record.
      _autoOpenFirst = true;
    }
    _routeParamsApplied = true;
    // Route parameters are available while Flutter is building this page.
    // Applying them synchronously mutates a provider during build and crashes
    // when a recent-visit card opens this screen with a `type` query parameter.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final viewModel = ref.read(historyViewModelProvider.notifier);
      if (range == 'today') viewModel.setTodayOnly(true);
      switch (type) {
        case 'lpu':
          viewModel.setFilterIndex(1);
        case 'pharmacy':
          viewModel.setFilterIndex(2);
        case 'stock':
          viewModel.setFilterIndex(3);
      }
      _tryAutoOpenVisit();
    });
  }

  bool _isTodayRecord(HistoryVisitRecord visit) {
    try {
      final parts = visit.date.split('.');
      if (parts.length != 3) return false;
      final day = int.parse(parts[0]);
      final month = int.parse(parts[1]);
      final year = int.parse(parts[2]);
      final parsed = DateTime(year, month, day);
      final now = DateTime.now();
      return parsed.year == now.year &&
          parsed.month == now.month &&
          parsed.day == now.day;
    } catch (_) {
      return false;
    }
  }

  List<HistoryVisitRecord> get _filtered {
    final filter = ref.read(historyViewModelProvider).filter;
    var list = _records.where((visit) {
      if (_orgIdFilter != null && visit.orgId != _orgIdFilter) return false;
      return matchesHistoryVisitTypeFilter(
        visit,
        filter.filterIndex,
        includeStockWithPharmacyHistory: _orgIdFilter != null,
      );
    });

    if (filter.todayOnly) {
      list = list.where(_isTodayRecord);
    }

    if (filter.query.isNotEmpty) {
      list = list.where(
        (visit) =>
            visit.org.toLowerCase().contains(filter.query.toLowerCase()) ||
            visit.id.contains(filter.query),
      );
    }

    return list.toList();
  }

  int _totalPages(int total) {
    if (total <= 0) return 1;
    return (total / _pageSize).ceil();
  }

  List<HistoryVisitRecord> _pageItems(
    List<HistoryVisitRecord> source,
    int pageIndex,
  ) {
    if (source.isEmpty) return const <HistoryVisitRecord>[];
    final start = pageIndex * _pageSize;
    if (start >= source.length) return const <HistoryVisitRecord>[];
    final end = math.min(start + _pageSize, source.length);
    return source.sublist(start, end);
  }

  void _tryAutoOpenVisit() {
    if (!mounted || _didAutoOpen || _records.isEmpty) return;
    final list = _filtered;
    if (list.isEmpty) return;

    final requestedVisitId = _visitIdToOpen?.trim();
    final hasRequestedVisitId =
        requestedVisitId != null && requestedVisitId.isNotEmpty;
    HistoryVisitRecord? target;
    if (hasRequestedVisitId) {
      for (final v in list) {
        if (v.id == requestedVisitId) {
          target = v;
          break;
        }
      }
      // A concrete visit ID must never silently resolve to another record.
      // This is especially important when the list is filtered by organization
      // type and the requested record has not been loaded locally yet.
      if (target == null) return;
    } else if (_autoOpenFirst) {
      target = list.first;
    }
    if (target == null) return;

    _didAutoOpen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showVisitDetailDialog(context, visit: target!);
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(historyViewModelProvider, (previous, next) {
      if (_routeParamsApplied && !_didAutoOpen && next.records.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _tryAutoOpenVisit();
        });
      }
    });
    ref.watch(historyViewModelProvider);
    final historyState = ref.read(historyViewModelProvider);
    final filterState = historyState.filter;
    final filtered = _filtered;
    final totalPages = _totalPages(filtered.length);
    final effectivePage = filterState.pageIndex.clamp(0, totalPages - 1);
    final paged = _pageItems(filtered, effectivePage);
    final filters = [
      context.l10n.t('all'),
      context.l10n.t('lpu'),
      context.l10n.t('pharmacies'),
      context.l10n.t('stockRests'),
    ];

    return Scaffold(
      backgroundColor: AppColors.primaryBg,
      body: Column(
        children: [
          Container(
            decoration: BoxDecoration(
              color: AppColors.secondaryBg,
              boxShadow: shadowSm,
            ),
            padding: EdgeInsets.fromLTRB(
              12,
              MediaQuery.of(context).padding.top + 8,
              12,
              0,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    AppTapScale(
                      onTap: () => context.pop(),
                      pressedScale: 0.9,
                      child: const Icon(
                        Icons.arrow_back_rounded,
                        color: AppColors.primaryText,
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        context.l10n.t('visitHistoryTitle'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.manrope(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: AppColors.primaryText,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (filterState.todayOnly) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.iconBgBlue,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.today_rounded,
                          color: AppColors.primary,
                          size: 14,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          context.l10n.t('filterToday'),
                          style: GoogleFonts.manrope(
                            fontSize: 12,
                            color: AppColors.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                SizedBox(
                  height: 36,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: filters.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (_, i) {
                      final active = filterState.filterIndex == i;
                      return AppTapScale(
                        onTap: () => ref
                            .read(historyViewModelProvider.notifier)
                            .setFilterIndex(i),
                        pressedScale: 0.93,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: active
                                ? AppColors.primary
                                : AppColors.primaryBg,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            filters[i],
                            style: GoogleFonts.manrope(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: active
                                  ? Colors.white
                                  : AppColors.secondaryText,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 10),
                TextFormField(
                  onChanged: (value) => ref
                      .read(historyViewModelProvider.notifier)
                      .setQuery(value),
                  decoration: InputDecoration(
                    hintText: context.l10n.t('searchByNameOrId'),
                    prefixIcon: const Icon(
                      Icons.search_rounded,
                      color: AppColors.hintText,
                      size: 20,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
              ],
            ),
          ),
          Expanded(
            child: historyState.isLoading && historyState.records.isEmpty
                ? const Center(child: CircularProgressIndicator())
                : historyState.error != null && filtered.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.error_outline_rounded,
                          size: 48,
                          color: AppColors.hintText,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          context.l10n.t('failedToLoad'),
                          style: GoogleFonts.manrope(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: AppColors.secondaryText,
                          ),
                        ),
                        TextButton(
                          onPressed: () => ref
                              .read(historyViewModelProvider.notifier)
                              .load(),
                          child: Text(context.l10n.t('retry')),
                        ),
                      ],
                    ),
                  )
                : filtered.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.history_rounded,
                          size: 56,
                          color: AppColors.hintText,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          context.l10n.t('noResults'),
                          style: GoogleFonts.manrope(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: AppColors.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  )
                : Column(
                    children: [
                      Expanded(
                        child: ListView.builder(
                          padding: EdgeInsets.fromLTRB(
                            12,
                            12,
                            12,
                            LimaNavBarLayout.scrollBottomPadding(context) + 40,
                          ),
                          itemCount: paged.length + (totalPages > 1 ? 1 : 0),
                          itemBuilder: (_, i) {
                            if (totalPages > 1 && i == paged.length) {
                              return Padding(
                                padding: const EdgeInsets.only(top: 10),
                                child: Column(
                                  children: [
                                    Text(
                                      context.l10n.plural(
                                        filtered.length,
                                        'records',
                                      ),
                                      style: GoogleFonts.manrope(
                                        fontSize: 12,
                                        color: AppColors.hintText,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        _pageBtn(
                                          icon: Icons.chevron_left_rounded,
                                          enabled: effectivePage > 0,
                                          onTap: () => ref
                                              .read(
                                                historyViewModelProvider
                                                    .notifier,
                                              )
                                              .setPage(effectivePage - 1),
                                        ),
                                        const SizedBox(width: 12),
                                        Text(
                                          '${effectivePage + 1}/$totalPages',
                                          style: GoogleFonts.manrope(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                            color: AppColors.secondaryText,
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        _pageBtn(
                                          icon: Icons.chevron_right_rounded,
                                          enabled:
                                              effectivePage < totalPages - 1,
                                          onTap: () => ref
                                              .read(
                                                historyViewModelProvider
                                                    .notifier,
                                              )
                                              .setPage(effectivePage + 1),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              );
                            }
                            final visit = paged[i];
                            return _VisitItem(
                              visit: visit,
                              onTap: () =>
                                  showVisitDetailDialog(context, visit: visit),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _pageBtn({
    required IconData icon,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    return AppTapScale(
      onTap: enabled ? onTap : null,
      pressedScale: 0.9,
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: enabled ? Colors.white : AppColors.primaryBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.border, width: 0.5),
        ),
        child: Icon(
          icon,
          color: enabled ? AppColors.secondaryText : AppColors.hintText,
          size: 20,
        ),
      ),
    );
  }
}

class _VisitItem extends StatelessWidget {
  final HistoryVisitRecord visit;
  final VoidCallback onTap;

  const _VisitItem({required this.visit, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final isStock = visit.type == 'stock';
    final isCircle = visit.subType == 'circle';
    final isOrder = visit.subType == 'order';
    final isPharmacy = visit.type == 'pharmacy';
    final isLpu = visit.type == 'lpu';
    final isGroupPresentation = isLpu && visit.subType == 'group';
    final isDoubleVisit = isLpu && visit.subType == 'double';
    final labelText = isCircle
        ? context.l10n.t('pharmCircle')
        : isStock
        ? context.l10n.t('removeStockTitle')
        : isOrder
        ? context.l10n.t('bron')
        : isGroupPresentation
        ? context.l10n.t('groupPresentation')
        : isDoubleVisit
        ? context.l10n.t('doubleVisit')
        : context.l10n.t('presentation');
    final labelBg = isCircle
        ? const Color(0xFFDDF5E6)
        : isStock
        ? const Color(0xFFFFF3DB)
        : isOrder
        ? const Color(0xFFDDF5E6)
        : isGroupPresentation
        ? const Color(0xFFEFE9FF)
        : const Color(0xFFEAF0FF);
    final labelFg = isCircle
        ? const Color(0xFF34A36A)
        : isStock
        ? const Color(0xFFE3A335)
        : isOrder
        ? const Color(0xFF34A36A)
        : isGroupPresentation
        ? const Color(0xFF7A63E8)
        : const Color(0xFF5B84F4);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AppTapScale(
        onTap: onTap,
        pressedScale: 0.95,
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.secondaryBg,
            borderRadius: BorderRadius.circular(AppUi.cardRadius),
            boxShadow: shadowSm,
          ),
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: isCircle
                      ? const Color(0xFFE6F7EE)
                      : isStock
                      ? const Color(0xFFFEF5E6)
                      : isPharmacy
                      ? AppColors.iconBgGreen
                      : AppColors.iconBgBlue,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  isCircle
                      ? Icons.add_circle_outline_rounded
                      : isStock
                      ? Icons.inventory_2_rounded
                      : isPharmacy
                      ? Icons.local_pharmacy_rounded
                      : Icons.home_work_rounded,
                  color: isCircle
                      ? const Color(0xFF34A36A)
                      : isStock
                      ? const Color(0xFFCC7A22)
                      : isPharmacy
                      ? AppColors.success
                      : AppColors.primary,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            visit.org,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.manrope(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: AppColors.primaryText,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        if (visit.hasServerId)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.primaryBg,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              '#${visit.id}',
                              style: GoogleFonts.manrope(
                                fontSize: 11,
                                color: AppColors.secondaryText,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    if (isCircle) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: labelBg,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          labelText,
                          style: GoogleFonts.manrope(
                            fontSize: 11,
                            color: labelFg,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(height: 3),
                    ] else ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: labelBg,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          labelText,
                          style: GoogleFonts.manrope(
                            fontSize: 11,
                            color: labelFg,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(height: 3),
                    ],
                    Text(
                      isLpu && visit.doctor != '—'
                          ? '${visit.date}  •  ${visit.doctor}'
                          : visit.date,
                      maxLines: isLpu ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.manrope(
                        fontSize: 12,
                        color: AppColors.hintText,
                      ),
                    ),
                    if (isCircle && visit.pharmacistsFio != '—') ...[
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          const Icon(
                            Icons.groups_2_rounded,
                            size: 14,
                            color: Color(0xFF6AAE87),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: RichText(
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              text: TextSpan(
                                style: GoogleFonts.manrope(fontSize: 12),
                                children: [
                                  TextSpan(
                                    text: visit.pharmacistsFio,
                                    style: const TextStyle(
                                      color: Color(0xFF6AAE87),
                                    ),
                                  ),
                                  if (visit.participantsCount > 0)
                                    TextSpan(
                                      text:
                                          ' (${context.l10n.t('participantsN', args: {'count': '${visit.participantsCount}'})})',
                                      style: const TextStyle(
                                        color: Color(0xFF8390A3),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              const Icon(
                Icons.chevron_right_rounded,
                color: AppColors.hintText,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
