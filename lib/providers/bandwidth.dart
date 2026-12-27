import 'dart:async';
import 'dart:convert';

import 'package:bett_box/clash/clash.dart';
import 'package:bett_box/enum/enum.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

@immutable
class BatchSpeedResult {
  final double download;
  final double upload;
  final double latency;
  final int time;
  final String error;

  const BatchSpeedResult({
    required this.download,
    this.upload = 0,
    this.latency = 0,
    required this.time,
    this.error = '',
  });

  bool get ok => error.isEmpty && download > 0;

  String get formattedDownload {
    final mbps = download / 1e6;
    if (mbps >= 1000) return '${(mbps / 1000).toStringAsFixed(2)} Gbps';
    return '${mbps.toStringAsFixed(1)} Mbps';
  }

  Map<String, Object?> toJson() => {
    'download': download,
    if (upload > 0) 'upload': upload,
    if (latency > 0) 'latency': latency,
    'time': time,
    if (error.isNotEmpty) 'error': error,
  };

  factory BatchSpeedResult.fromJson(Map<String, Object?> json) =>
      BatchSpeedResult(
        download: (json['download'] as num?)?.toDouble() ?? 0,
        upload: (json['upload'] as num?)?.toDouble() ?? 0,
        latency: (json['latency'] as num?)?.toDouble() ?? 0,
        time: (json['time'] as num?)?.toInt() ?? 0,
        error: json['error'] as String? ?? '',
      );
}

class BatchSpeedResultsNotifier
    extends Notifier<Map<String, BatchSpeedResult>> {
  static const _storageKey = 'batchSpeedResults';
  static const _maxEntries = 500;

  bool _loaded = false;
  bool _loading = false;

  @override
  Map<String, BatchSpeedResult> build() {
    Future.microtask(ensureLoaded);
    return const {};
  }

  Future<void> ensureLoaded() async {
    if (_loaded || _loading) return;
    _loading = true;
    try {
      final raw = await clashCore.storeGet(StoreSpace.toolbox, _storageKey);
      if (!ref.mounted) return;
      _loaded = true;
      if (raw.isEmpty) return;
      final decoded = json.decode(raw);
      if (decoded is! Map) return;
      final loaded = <String, BatchSpeedResult>{};
      for (final entry in decoded.entries) {
        final value = entry.value;
        if (entry.key is String && value is Map) {
          loaded[entry.key as String] = BatchSpeedResult.fromJson(
            Map<String, Object?>.from(value),
          );
        }
      }
      if (loaded.isEmpty) return;
      // Preserve any fresh results written while loading from disk.
      state = {...loaded, ...state};
    } catch (_) {
      // Core may not be ready during startup or tests; keep in-memory state.
    } finally {
      _loading = false;
    }
  }

  void setResult(String name, BatchSpeedResult result) {
    state = {...state, name: result};
  }

  void setResults(Map<String, BatchSpeedResult> results, {bool save = true}) {
    if (results.isEmpty) return;
    state = _trim({...state, ...results});
    if (save) {
      unawaited(persist());
    }
  }

  Future<void> persist() async {
    try {
      final trimmed = _trim(state);
      await clashCore.storeSet(StoreSpace.toolbox, _storageKey, {
        for (final entry in trimmed.entries) entry.key: entry.value.toJson(),
      });
    } catch (_) {}
  }

  Future<void> clear() async {
    state = const {};
    await persist();
  }

  Map<String, BatchSpeedResult> _trim(Map<String, BatchSpeedResult> input) {
    if (input.length <= _maxEntries) return input;
    final entries = input.entries.toList()
      ..sort((a, b) => b.value.time.compareTo(a.value.time));
    return {for (final entry in entries.take(_maxEntries)) entry.key: entry.value};
  }
}

final batchSpeedResultsProvider =
    NotifierProvider<BatchSpeedResultsNotifier, Map<String, BatchSpeedResult>>(
      BatchSpeedResultsNotifier.new,
    );

String formatByteSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}
