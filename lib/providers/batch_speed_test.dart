import 'dart:async';
import 'dart:math';

import 'package:bett_box/clash/clash.dart';
import 'package:bett_box/common/common.dart';
import 'package:bett_box/enum/enum.dart';
import 'package:bett_box/models/models.dart';
import 'package:bett_box/providers/app.dart';
import 'package:bett_box/providers/bandwidth.dart';
import 'package:bett_box/providers/config.dart';
import 'package:bett_box/providers/state.dart';
import 'package:bett_box/state.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

@immutable
class BatchSpeedItem {
  final String name;
  final int? cachedDelay;
  final BatchSpeedResult? result;
  final bool testing;
  final bool skipped;

  const BatchSpeedItem({
    required this.name,
    this.cachedDelay,
    this.result,
    this.testing = false,
    this.skipped = false,
  });

  BatchSpeedItem copyWith({
    int? cachedDelay,
    BatchSpeedResult? result,
    bool? testing,
    bool? skipped,
  }) => BatchSpeedItem(
    name: name,
    cachedDelay: cachedDelay ?? this.cachedDelay,
    result: result ?? this.result,
    testing: testing ?? this.testing,
    skipped: skipped ?? this.skipped,
  );

  BatchSpeedItem reset() => BatchSpeedItem(
    name: name,
    cachedDelay: cachedDelay,
  );
}

@immutable
class BatchSpeedTestState {
  final bool running;
  final bool stoppedEarly;
  final String subject;
  final String? groupName;
  final List<String> nodes;
  final List<BatchSpeedItem> items;
  final int duration;
  final bool downloadOnly;
  final bool skipFailedDelay;
  final bool quickLatency;
  final bool autoSort;
  final int totalBytes;
  final int currentBytes;
  final SpeedTestState? liveState;

  const BatchSpeedTestState({
    this.running = false,
    this.stoppedEarly = false,
    this.subject = '',
    this.groupName,
    this.nodes = const [],
    this.items = const [],
    this.duration = 5,
    this.downloadOnly = true,
    this.skipFailedDelay = true,
    this.quickLatency = true,
    this.autoSort = true,
    this.totalBytes = 0,
    this.currentBytes = 0,
    this.liveState,
  });

  int get targetCount => items.where((item) => !item.skipped).length;

  int get doneCount =>
      items.where((item) => !item.skipped && item.result != null).length;

  int get okCount => items
      .where((item) => !item.skipped && (item.result?.ok ?? false))
      .length;

  int get usedBytes => totalBytes + currentBytes;

  double? get progress => targetCount == 0 ? null : doneCount / targetCount;

  bool matches(String? otherGroupName, String otherSubject) =>
      groupName == otherGroupName && subject == otherSubject;

  BatchSpeedTestState copyWith({
    bool? running,
    bool? stoppedEarly,
    String? subject,
    String? groupName,
    bool clearGroupName = false,
    List<String>? nodes,
    List<BatchSpeedItem>? items,
    int? duration,
    bool? downloadOnly,
    bool? skipFailedDelay,
    bool? quickLatency,
    bool? autoSort,
    int? totalBytes,
    int? currentBytes,
    SpeedTestState? liveState,
    bool clearLiveState = false,
  }) => BatchSpeedTestState(
    running: running ?? this.running,
    stoppedEarly: stoppedEarly ?? this.stoppedEarly,
    subject: subject ?? this.subject,
    groupName: clearGroupName ? null : (groupName ?? this.groupName),
    nodes: nodes ?? this.nodes,
    items: items ?? this.items,
    duration: duration ?? this.duration,
    downloadOnly: downloadOnly ?? this.downloadOnly,
    skipFailedDelay: skipFailedDelay ?? this.skipFailedDelay,
    quickLatency: quickLatency ?? this.quickLatency,
    autoSort: autoSort ?? this.autoSort,
    totalBytes: totalBytes ?? this.totalBytes,
    currentBytes: currentBytes ?? this.currentBytes,
    liveState: clearLiveState ? null : (liveState ?? this.liveState),
  );
}

class _BatchSpeedListener with AppMessageListener {
  final void Function(SpeedTestState state) onUpdate;

  _BatchSpeedListener(this.onUpdate);

  @override
  void onSpeedTest(SpeedTestState state) => onUpdate(state);
}

class BatchSpeedTestController extends Notifier<BatchSpeedTestState> {
  int _serial = 0;
  int _activeIndex = -1;
  _BatchSpeedListener? _listener;

  @override
  BatchSpeedTestState build() {
    ref.onDispose(() {
      _serial++;
      _detachListener();
    });
    return const BatchSpeedTestState();
  }

  void _attachListener(int serial) {
    _detachListener();
    final listener = _BatchSpeedListener((speedState) {
      if (!ref.mounted || !state.running || serial != _serial) return;
      if (_activeIndex < 0) return;
      state = state.copyWith(
        liveState: speedState,
        currentBytes: max(state.currentBytes, speedState.bytes),
      );
    });
    _listener = listener;
    clashMessage.addListener(listener);
  }

  void _detachListener() {
    final listener = _listener;
    if (listener != null) {
      clashMessage.removeListener(listener);
      _listener = null;
    }
  }

  void setOptions({
    int? duration,
    bool? downloadOnly,
    bool? skipFailedDelay,
    bool? quickLatency,
    bool? autoSort,
  }) {
    if (state.running) return;
    state = state.copyWith(
      duration: duration,
      downloadOnly: downloadOnly,
      skipFailedDelay: skipFailedDelay,
      quickLatency: quickLatency,
      autoSort: autoSort,
    );
  }

  void applyBandwidthSort({bool notify = true}) {
    ref
        .read(proxiesStyleSettingProvider.notifier)
        .updateState(
          (current) => current.copyWith(sortType: ProxiesSortType.bandwidth),
        );
    globalState.appController.addSortNum();
    if (notify) {
      globalState.showNotifier(appLocalizations.batchSpeedTestSortedTip);
    }
  }

  Future<void> clearResults() async {
    if (state.running) return;
    await ref.read(batchSpeedResultsProvider.notifier).clear();
    if (!ref.mounted) return;
    state = state.copyWith(
      items: [for (final item in state.items) item.reset()],
      totalBytes: 0,
      currentBytes: 0,
      stoppedEarly: false,
      clearLiveState: true,
    );
  }

  Future<void> stop() async {
    if (!state.running) return;
    _serial++;
    _activeIndex = -1;
    _detachListener();
    state = state.copyWith(
      running: false,
      stoppedEarly: true,
      totalBytes: state.totalBytes + state.currentBytes,
      currentBytes: 0,
      clearLiveState: true,
      items: [
        for (final item in state.items)
          item.testing ? item.copyWith(testing: false) : item,
      ],
    );
    await clashCore.cancelSpeedTest();
    await ref.read(batchSpeedResultsProvider.notifier).persist();
  }

  Future<void> start({
    required String subject,
    required String? groupName,
    required List<BatchSpeedItem> items,
  }) async {
    if (state.running || items.isEmpty) return;
    if (ref.read(runTimeProvider) == null) {
      globalState.showNotifier(appLocalizations.batchSpeedTestCoreRequired);
      return;
    }

    final serial = ++_serial;
    final options = state;
    final savedData = await speedTestStore.load();
    if (!ref.mounted || serial != _serial) return;

    final runSettings = savedData.settings.normalized.copyWith(
      duration: options.duration,
    );
    final freshItems = [
      for (final item in items)
        options.skipFailedDelay &&
                (item.cachedDelay != null && item.cachedDelay! < 0)
            ? item.reset().copyWith(skipped: true)
            : item.reset(),
    ];

    state = options.copyWith(
      running: true,
      stoppedEarly: false,
      subject: subject,
      groupName: groupName,
      clearGroupName: groupName == null,
      nodes: [for (final item in freshItems) item.name],
      items: freshItems,
      totalBytes: 0,
      currentBytes: 0,
      clearLiveState: true,
    );

    _attachListener(serial);

    final hadWakelock = ref.read(wakelockStateProvider);
    if (!hadWakelock) {
      try {
        await WakelockPlus.enable();
      } catch (_) {}
    }

    final resultsNotifier = ref.read(batchSpeedResultsProvider.notifier);
    var completedAny = false;
    var okCount = 0;

    try {
      for (var i = 0; i < state.items.length; i++) {
        if (!ref.mounted || serial != _serial) break;
        final item = state.items[i];
        if (item.skipped) continue;

        final hasDelay = item.cachedDelay != null && item.cachedDelay! > 0;
        final latencyCount = options.quickLatency
            ? (hasDelay ? -1 : 2)
            : null;

        _activeIndex = i;
        state = state.copyWith(
          currentBytes: 0,
          liveState: SpeedTestState(provider: runSettings.provider),
          items: [...state.items]..[i] = item.copyWith(testing: true),
        );

        SpeedTestState? testState;
        try {
          testState = await clashCore.startSpeedTest(
            settings: runSettings,
            proxy: item.name,
            downloadOnly: options.downloadOnly,
            latencyCount: latencyCount,
            skipExitIp: true,
          );
        } catch (_) {
          testState = null;
        }

        if (!ref.mounted || serial != _serial) break;

        final error = testState == null ? 'unavailable' : testState.error;
        if (error == 'cancelled') {
          state = state.copyWith(
            items: [...state.items]..[i] = item.copyWith(testing: false),
          );
          break;
        }

        final usedBytes = max(testState?.bytes ?? 0, state.currentBytes);
        final measuredLatency = (testState?.latency ?? 0) > 0
            ? testState!.latency
            : (hasDelay ? item.cachedDelay!.toDouble() : 0.0);
        final result = BatchSpeedResult(
          download: error.isEmpty ? (testState?.download ?? 0) : 0,
          upload: error.isEmpty && !options.downloadOnly
              ? (testState?.upload ?? 0)
              : 0,
          latency: measuredLatency,
          time: DateTime.now().millisecondsSinceEpoch,
          error: error,
        );
        completedAny = true;
        if (result.ok) okCount++;
        resultsNotifier.setResult(item.name, result);

        _activeIndex = -1;
        state = state.copyWith(
          totalBytes: state.totalBytes + usedBytes,
          currentBytes: 0,
          clearLiveState: true,
          items: [...state.items]
            ..[i] = item.copyWith(testing: false, result: result),
        );
      }
    } finally {
      if (serial == _serial) {
        _activeIndex = -1;
        _detachListener();
      }
      if (!hadWakelock) {
        try {
          await WakelockPlus.disable();
        } catch (_) {}
      }
    }

    if (completedAny) {
      await resultsNotifier.persist();
    }
    if (!ref.mounted || serial != _serial) return;

    state = state.copyWith(running: false, clearLiveState: true);

    if (options.autoSort && okCount > 0) {
      applyBandwidthSort(notify: true);
    }
  }
}

final batchSpeedTestControllerProvider =
    NotifierProvider<BatchSpeedTestController, BatchSpeedTestState>(
      BatchSpeedTestController.new,
    );
