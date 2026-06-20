import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../data/models/song.dart';
import '../../providers/app_providers.dart';

@immutable
class SearchState {
  const SearchState({
    this.query = '',
    this.results = const [],
    this.isLoading = false,
    this.error,
  });

  final String query;
  final List<Song> results;
  final bool isLoading;
  final Object? error;

  SearchState copyWith({
    String? query,
    List<Song>? results,
    bool? isLoading,
    Object? error,
    bool clearError = false,
  }) {
    return SearchState(
      query: query ?? this.query,
      results: results ?? this.results,
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class SearchController extends StateNotifier<SearchState> {
  SearchController(this._ref) : super(const SearchState());

  final Ref _ref;
  Timer? _debounce;
  int _seq = 0;

  void setQuery(String query) {
    _debounce?.cancel();
    state = state.copyWith(query: query);
    if (query.trim().isEmpty) {
      state = const SearchState();
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 400), () {
      _runSearch(query);
    });
  }

  Future<void> retry() async {
    if (state.query.trim().isEmpty) return;
    await _runSearch(state.query);
  }

  Future<void> _runSearch(String query) async {
    final seq = ++_seq;
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final yt = _ref.read(youtubeServiceProvider);
      final results = await yt.search(query);
      if (seq != _seq) return;
      state = state.copyWith(results: results, isLoading: false);
      // Record successful searches in history.
      unawaited(
        _ref.read(settingsServiceProvider).pushSearchHistory(query),
      );
    } catch (e) {
      if (seq != _seq) return;
      state = state.copyWith(isLoading: false, error: e);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }
}

final searchControllerProvider =
    StateNotifierProvider<SearchController, SearchState>((ref) {
  return SearchController(ref);
});
