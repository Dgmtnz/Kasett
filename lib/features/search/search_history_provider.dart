import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/app_providers.dart';

/// Exposes the persisted search history as a simple list; refreshes on
/// every invalidation.
final searchHistoryProvider = Provider<List<String>>((ref) {
  return ref.watch(settingsServiceProvider).searchHistory;
});
