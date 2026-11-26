import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lima/features/offline/domain/entities/sync_data_change.dart';
import 'package:lima/features/visits/domain/repositories/history_repository.dart';
import 'package:lima/features/visits/models/history_records.dart';
import 'package:lima/features/visits/presentation/view_models/history_view_model.dart';

class _HistoryRepository implements HistoryRepository {
  final changesController = StreamController<SyncDataChange>.broadcast();
  Object? error;

  @override
  Stream<SyncDataChange> get changes => changesController.stream;

  @override
  Future<List<HistoryVisitRecord>> getHistoryRecords() async {
    final currentError = error;
    if (currentError != null) throw currentError;
    return const [];
  }
}

void main() {
  test(
    'history load exposes errors and clears them after a successful retry',
    () async {
      final repository = _HistoryRepository()..error = StateError('offline');
      final viewModel = HistoryViewModel(repository);
      addTearDown(() async {
        viewModel.dispose();
        await repository.changesController.close();
      });

      await viewModel.load();
      expect(viewModel.state.isLoading, isFalse);
      expect(viewModel.state.error, contains('offline'));

      repository.error = null;
      await viewModel.load();
      expect(viewModel.state.error, isNull);
      expect(viewModel.state.records, isEmpty);
    },
  );
}
