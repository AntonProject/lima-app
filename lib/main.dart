import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app.dart';
import 'core/network/api_client.dart';
import 'core/services/background_sync_service.dart';
import 'core/services/local_notifications_service.dart';
import 'core/utils/startup_future.dart';

void main() async {
  debugPrint('[MAIN] start');
  WidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;
  debugPrint('[MAIN] binding done');

  final prefs = await _loadPreferencesForStartup();
  debugPrint('[MAIN] prefs done');
  final apiClient = ApiClient(prefs);
  await resolveStartupFuture<void>(
    apiClient.init(),
    timeout: const Duration(seconds: 5),
    onFailure: () {
      // A stale or unavailable secure-storage channel must not keep Android on
      // its native splash. The app can still route through offline credentials.
      debugPrint('[MAIN] auth token unavailable during startup');
    },
  );
  debugPrint('[MAIN] api client startup wait finished');

  runApp(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        apiClientProvider.overrideWithValue(apiClient),
      ],
      child: const LimaApp(),
    ),
  );
  debugPrint('[MAIN] runApp done');

  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(_initializeOptionalStartupServices());
  });
}

Future<void> _initializeOptionalStartupServices() async {
  await resolveStartupFuture<void>(
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]),
    timeout: const Duration(seconds: 3),
    onFailure: () => debugPrint('[MAIN] orientation setup failed/timed out'),
  );

  await resolveStartupFuture<void>(
    BackgroundSyncService.initialize(),
    timeout: const Duration(seconds: 5),
    onFailure: () => debugPrint('[MAIN] background sync init failed/timed out'),
  );
  debugPrint('[MAIN] background sync initialization finished');

  await resolveStartupFuture<void>(
    LocalNotificationsService.instance.init(),
    timeout: const Duration(seconds: 5),
    onFailure: () => debugPrint('[MAIN] notifications init failed/timed out'),
  );
  debugPrint('[MAIN] local notifications initialization finished');
}

Future<SharedPreferences> _loadPreferencesForStartup() async {
  try {
    return await SharedPreferences.getInstance().timeout(
      const Duration(seconds: 5),
    );
  } catch (error) {
    debugPrint(
      '[MAIN] preferences unavailable; using temporary memory store: $error',
    );
    // Keep the Flutter UI usable if the native preferences channel fails.
    // Auth credentials remain in secure storage; these non-auth preferences
    // are temporary until the next process start.
    // This is also the package's supported way to install its in-memory store.
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
    return SharedPreferences.getInstance();
  }
}
