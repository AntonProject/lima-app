import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/remote_api_service.dart';
import '../../../core/providers/connectivity_provider.dart';
import '../../knowledge/providers/knowledge_repository_provider.dart';
import '../presentation/view_models/pharmacy_stock_view_model.dart';

final pharmacyStockViewModelProvider =
    StateNotifierProvider.autoDispose<
      PharmacyStockViewModel,
      PharmacyStockViewState
    >((ref) {
      return PharmacyStockViewModel(
        ref.watch(knowledgeRepositoryProvider),
        fetchPharmacyStock: (organizationId, {query}) => ref
            .read(remoteApiServiceProvider)
            .getStockPriceListDrugs(
              organizationId: organizationId,
              query: query,
            ),
        isOffline: () => ref.read(isOfflineProvider),
      );
    });
