part of '../speed_test.dart';

const _batchDurations = [3, 5, 8, 10];

Future<void> showGroupBatchSpeedTest(
  BuildContext context, {
  required String groupName,
  required List<String> nodes,
}) {
  return showSheet<void>(
    context: context,
    props: const SheetProps(initialFraction: 0.88, maxWidth: 480),
    builder: (_, type) => BatchSpeedTestSheet(
      type: type,
      title: appLocalizations.batchSpeedTest,
      subject: groupName,
      groupName: groupName,
      nodes: nodes,
    ),
  );
}

Future<void> showBatchSpeedTestPicker(
  BuildContext context, {
  required List<Group> groups,
}) async {
  final target = await showBatchOutboundPicker(groups: groups);
  if (target == null || !context.mounted) return;
  if (target.scope == OutboundBatchScope.node) {
    if (globalState.appState.viewMode != ViewMode.mobile) {
      await BaseNavigator.push(
        context,
        SpeedTestPage(initialProxy: target.name),
      );
      return;
    }
    await showSheet<void>(
      context: context,
      props: const SheetProps(initialFraction: 0.86),
      builder: (_, type) => SpeedTestPage(initialProxy: target.name, type: type),
    );
    return;
  }
  final nodes = collectBatchNodes(groups, target);
  final isGroup = target.scope == OutboundBatchScope.group;
  await showSheet<void>(
    context: context,
    props: const SheetProps(initialFraction: 0.88, maxWidth: 480),
    builder: (_, type) => BatchSpeedTestSheet(
      type: type,
      title: appLocalizations.batchSpeedTest,
      subject: isGroup ? target.name : appLocalizations.mediaBatchAll,
      groupName: isGroup ? target.name : null,
      nodes: nodes,
    ),
  );
}

class _BatchSpeedItem {
  final String name;
  final int? cachedDelay;
  final BatchSpeedResult? result;
  final bool testing;
  final bool skipped;

  const _BatchSpeedItem({
    required this.name,
    this.cachedDelay,
    this.result,
    this.testing = false,
    this.skipped = false,
  });

  _BatchSpeedItem copyWith({
    int? cachedDelay,
    BatchSpeedResult? result,
    bool? testing,
    bool? skipped,
  }) => _BatchSpeedItem(
    name: name,
    cachedDelay: cachedDelay ?? this.cachedDelay,
    result: result ?? this.result,
    testing: testing ?? this.testing,
    skipped: skipped ?? this.skipped,
  );

  _BatchSpeedItem reset() => _BatchSpeedItem(
    name: name,
    cachedDelay: cachedDelay,
  );
}

class BatchSpeedTestSheet extends ConsumerStatefulWidget {
  final SheetType type;
  final String title;
  final String subject;
  final String? groupName;
  final List<String> nodes;

  const BatchSpeedTestSheet({
    super.key,
    required this.type,
    required this.title,
    required this.subject,
    required this.groupName,
    required this.nodes,
  });

  @override
  ConsumerState<BatchSpeedTestSheet> createState() =>
      _BatchSpeedTestSheetState();
}

class _BatchSpeedTestSheetState extends ConsumerState<BatchSpeedTestSheet>
    with AppMessageListener {
  SpeedTestSettings _settings = const SpeedTestSettings();
  List<_BatchSpeedItem> _items = const [];
  int _duration = 5;
  bool _downloadOnly = true;
  bool _skipFailedDelay = true;
  bool _quickLatency = true;
  bool _autoSort = true;
  bool _running = false;
  bool _stoppedEarly = false;
  int _serial = 0;
  int _activeIndex = -1;
  int _totalBytes = 0;
  int _currentBytes = 0;
  SpeedTestState? _liveState;

  @override
  void initState() {
    super.initState();
    clashMessage.addListener(this);
    _initItems();
    _loadSettings();
  }

  @override
  void dispose() {
    clashMessage.removeListener(this);
    if (_running) {
      _serial++;
      clashCore.cancelSpeedTest();
    }
    super.dispose();
  }

  void _initItems() {
    final groups = ref.read(groupsProvider);
    final group = widget.groupName != null
        ? groups.getGroup(widget.groupName!)
        : null;
    final delayLookup = createDelayLookup(
      groups: groups,
      selectedMap: ref.read(selectedMapProvider),
      delayMap: ref.read(delayDataSourceProvider),
      defaultTestUrl: ref.read(appSettingProvider).testUrl,
      overrideTestUrl: ref.read(appSettingProvider).overrideTestUrl,
    );
    final existing = ref.read(batchSpeedResultsProvider);
    _items = [
      for (final name in widget.nodes)
        _BatchSpeedItem(
          name: name,
          cachedDelay: delayLookup(name, group?.testUrl),
          result: existing[name],
        ),
    ];
  }

  Future<void> _loadSettings() async {
    final data = await speedTestStore.load();
    if (!mounted) return;
    setState(() {
      _settings = data.settings.normalized;
    });
  }

  @override
  void onSpeedTest(SpeedTestState state) {
    if (!_running || !mounted || _activeIndex < 0) return;
    setState(() {
      _liveState = state;
      if (state.bytes > _currentBytes) {
        _currentBytes = state.bytes;
      }
    });
  }

  Future<void> _stop() async {
    if (!_running) return;
    _serial++;
    setState(() {
      _running = false;
      _stoppedEarly = true;
      _activeIndex = -1;
      _liveState = null;
      _totalBytes += _currentBytes;
      _currentBytes = 0;
      _items = [
        for (final item in _items)
          item.testing ? item.copyWith(testing: false) : item,
      ];
    });
    await clashCore.cancelSpeedTest();
    await ref.read(batchSpeedResultsProvider.notifier).persist();
  }

  void _applyBandwidthSort({bool notify = true}) {
    ref
        .read(proxiesStyleSettingProvider.notifier)
        .updateState(
          (state) => state.copyWith(sortType: ProxiesSortType.bandwidth),
        );
    globalState.appController.addSortNum();
    if (notify) {
      globalState.showNotifier(appLocalizations.batchSpeedTestSortedTip);
    }
  }

  Future<void> _start() async {
    if (_running || _items.isEmpty) return;
    if (ref.read(runTimeProvider) == null) {
      globalState.showNotifier(appLocalizations.batchSpeedTestCoreRequired);
      return;
    }
    if (await utils.isCellularNetwork()) {
      final confirmed = await globalState.showMessage(
        message: TextSpan(text: appLocalizations.batchSpeedTestMobileDataTip),
        confirmText: appLocalizations.speedTestStart,
      );
      if (confirmed != true || !mounted) return;
    }

    final serial = ++_serial;
    final runSettings = _settings.copyWith(duration: _duration);
    final freshItems = [
      for (final item in _items)
        _skipFailedDelay && (item.cachedDelay != null && item.cachedDelay! < 0)
            ? item.reset().copyWith(skipped: true)
            : item.reset(),
    ];

    setState(() {
      _running = true;
      _stoppedEarly = false;
      _activeIndex = -1;
      _liveState = null;
      _totalBytes = 0;
      _currentBytes = 0;
      _items = freshItems;
    });

    final hadWakelock = ref.read(wakelockStateProvider);
    if (!hadWakelock) {
      try {
        await WakelockPlus.enable();
      } catch (_) {}
    }

    final notifier = ref.read(batchSpeedResultsProvider.notifier);
    final batchResults = <String, BatchSpeedResult>{};
    var okCount = 0;

    try {
      for (var i = 0; i < _items.length; i++) {
        if (!mounted || serial != _serial) break;
        final item = _items[i];
        if (item.skipped) continue;

        final hasDelay = item.cachedDelay != null && item.cachedDelay! > 0;
        final latencyCount = _quickLatency ? (hasDelay ? -1 : 2) : null;

        setState(() {
          _activeIndex = i;
          _currentBytes = 0;
          _liveState = SpeedTestState(provider: runSettings.provider);
          _items = [..._items]..[i] = item.copyWith(testing: true);
        });

        SpeedTestState? state;
        try {
          state = await clashCore.startSpeedTest(
            settings: runSettings,
            proxy: item.name,
            downloadOnly: _downloadOnly,
            latencyCount: latencyCount,
            skipExitIp: true,
          );
        } catch (_) {
          state = null;
        }

        if (!mounted || serial != _serial) break;

        final error = state == null ? 'unavailable' : state.error;
        if (error == 'cancelled') {
          setState(() {
            _items = [..._items]..[i] = item.copyWith(testing: false);
          });
          break;
        }

        final usedBytes = max(state?.bytes ?? 0, _currentBytes);
        final measuredLatency = (state?.latency ?? 0) > 0
            ? state!.latency
            : (hasDelay ? item.cachedDelay!.toDouble() : 0.0);
        final result = BatchSpeedResult(
          download: error.isEmpty ? (state?.download ?? 0) : 0,
          upload: error.isEmpty && !_downloadOnly ? (state?.upload ?? 0) : 0,
          latency: measuredLatency,
          time: DateTime.now().millisecondsSinceEpoch,
          error: error,
        );
        if (result.ok) okCount++;
        batchResults[item.name] = result;
        notifier.setResult(item.name, result);

        setState(() {
          _totalBytes += usedBytes;
          _currentBytes = 0;
          _liveState = null;
          _activeIndex = -1;
          _items = [..._items]
            ..[i] = item.copyWith(testing: false, result: result);
        });
      }
    } finally {
      if (!hadWakelock) {
        try {
          await WakelockPlus.disable();
        } catch (_) {}
      }
    }

    if (batchResults.isNotEmpty) {
      await notifier.persist();
    }
    if (!mounted || serial != _serial) return;

    setState(() {
      _running = false;
      _activeIndex = -1;
      _liveState = null;
    });

    if (_autoSort && okCount > 0) {
      _applyBandwidthSort(notify: true);
    }
  }

  int _rank(_BatchSpeedItem item) {
    if (item.result?.ok ?? false) return 0;
    if (item.testing) return 1;
    if (item.result == null && !item.skipped) return 2;
    if (item.skipped) return 4;
    return 3;
  }

  String _errorText(String code) => switch (code) {
    'rejected' => appLocalizations.speedTestErrorRejected,
    'blocked' => appLocalizations.speedTestErrorBlocked,
    'timeout' => appLocalizations.speedTestErrorTimeout,
    'cancelled' => appLocalizations.batchSpeedTestSkipped,
    _ => appLocalizations.speedTestErrorUnavailable,
  };

  void _selectNode(String name) {
    final groupName = widget.groupName;
    if (groupName == null) return;
    final group = ref.read(groupsProvider).getGroup(groupName);
    if (group == null) return;
    final selectable =
        group.type == GroupType.Selector || group.type.isComputedSelected;
    if (!selectable) {
      globalState.showNotifier(appLocalizations.notSelectedTip);
      return;
    }
    final appController = globalState.appController;
    appController.updateCurrentSelectedMap(groupName, name);
    appController.changeProxyDebounce(groupName, name);
    globalState.showNotifier(appLocalizations.batchSpeedTestSwitched(name));
  }

  Widget _buildControls(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                Text(
                  appLocalizations.speedTestDuration,
                  style: context.textTheme.labelMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 8),
                for (final sec in _batchDurations)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text('${sec}s'),
                      selected: _duration == sec,
                      visualDensity: VisualDensity.compact,
                      onSelected: _running
                          ? null
                          : (_) => setState(() => _duration = sec),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              FilterChip(
                label: Text(appLocalizations.batchSpeedTestDownloadOnly),
                selected: _downloadOnly,
                visualDensity: VisualDensity.compact,
                onSelected: _running
                    ? null
                    : (v) => setState(() => _downloadOnly = v),
              ),
              FilterChip(
                label: Text(appLocalizations.batchSpeedTestSkipTimeout),
                selected: _skipFailedDelay,
                visualDensity: VisualDensity.compact,
                onSelected: _running
                    ? null
                    : (v) => setState(() => _skipFailedDelay = v),
              ),
              FilterChip(
                label: Text(appLocalizations.batchSpeedTestQuickLatency),
                selected: _quickLatency,
                visualDensity: VisualDensity.compact,
                onSelected: _running
                    ? null
                    : (v) => setState(() => _quickLatency = v),
              ),
              FilterChip(
                label: Text(appLocalizations.batchSpeedTestAutoSort),
                selected: _autoSort,
                visualDensity: VisualDensity.compact,
                onSelected: _running
                    ? null
                    : (v) => setState(() => _autoSort = v),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final coreRunning = ref.watch(
      runTimeProvider.select((state) => state != null),
    );
    final selectedName = widget.groupName != null
        ? (ref.watch(getSelectedProxyNameProvider(widget.groupName!)) ?? '')
        : '';

    final targets = _items.where((item) => !item.skipped).toList();
    final doneCount = targets.where((item) => item.result != null).length;
    final okCount = targets.where((item) => item.result?.ok ?? false).length;
    final usedBytes = _totalBytes + _currentBytes;

    final sorted = [..._items]
      ..sort((a, b) {
        final rankCmp = _rank(a).compareTo(_rank(b));
        if (rankCmp != 0) return rankCmp;
        if (rankCmp == 0 && (a.result?.ok ?? false)) {
          return b.result!.download.compareTo(a.result!.download);
        }
        return 0;
      });

    var okRank = 0;

    return AdaptiveSheetScaffold(
      type: widget.type,
      title: widget.title,
      actions: [
        if (!_running && okCount > 0)
          IconButton(
            tooltip: appLocalizations.batchSpeedTestApplySort,
            onPressed: () => _applyBandwidthSort(notify: true),
            icon: const AppIcon(Icons.sort_rounded),
          ),
        if (!_running && _items.any((item) => item.result != null))
          IconButton(
            tooltip: appLocalizations.batchSpeedTestClear,
            onPressed: () async {
              await ref.read(batchSpeedResultsProvider.notifier).clear();
              if (!mounted) return;
              setState(() {
                _items = [for (final item in _items) item.reset()];
                _totalBytes = 0;
                _currentBytes = 0;
                _stoppedEarly = false;
              });
            },
            icon: const AppIcon(Icons.delete_outline_rounded),
          ),
      ],
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      EmojiText(
                        widget.subject,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          appLocalizations.batchSpeedTestSummary(
                            doneCount,
                            targets.length,
                            okCount,
                          ),
                          if (usedBytes > 0)
                            appLocalizations.batchSpeedTestTraffic(
                              formatByteSize(usedBytes),
                            ),
                        ].join(' · '),
                        style: context.textTheme.labelMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: _running
                      ? _stop
                      : (coreRunning && _items.isNotEmpty ? _start : null),
                  icon: AppIcon(
                    _running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                    size: 18,
                  ),
                  label: Text(
                    _running
                        ? appLocalizations.stop
                        : (doneCount > 0
                              ? appLocalizations.speedTestAgain
                              : appLocalizations.speedTestStart),
                  ),
                ),
              ],
            ),
          ),
          _buildControls(context),
          if (!coreRunning)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: ToolNote(
                icon: Icons.info_outline_rounded,
                text: appLocalizations.batchSpeedTestCoreRequired,
                color: colorScheme.error,
              ),
            ),
          if (_stoppedEarly && !_running && okCount > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => _applyBandwidthSort(notify: true),
                  icon: const AppIcon(Icons.sort_rounded, size: 18),
                  label: Text(appLocalizations.batchSpeedTestApplySort),
                ),
              ),
            ),
          if (_running)
            LinearProgressIndicator(
              minHeight: 2,
              value: targets.isEmpty ? null : doneCount / targets.length,
            )
          else
            const SizedBox(height: 2),
          Expanded(
            child: _items.isEmpty
                ? Center(
                    child: Text(
                      appLocalizations.batchSpeedTestNoNodes,
                      style: context.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: EdgeInsets.fromLTRB(
                      16,
                      8,
                      16,
                      24 + MediaQuery.paddingOf(context).bottom,
                    ),
                    itemCount: sorted.length,
                    itemBuilder: (context, index) {
                      final item = sorted[index];
                      final result = item.result;
                      final isOk = result?.ok ?? false;
                      final rank = isOk ? ++okRank : null;
                      final isSelected =
                          selectedName.isNotEmpty && selectedName == item.name;
                      final latencyMs =
                          (result?.latency ?? 0) > 0
                              ? result!.latency.round()
                              : (item.cachedDelay != null &&
                                        item.cachedDelay! > 0
                                    ? item.cachedDelay
                                    : null);
                      final live = item.testing ? _liveState : null;
                      final liveText = live == null
                          ? ''
                          : switch (live.phase) {
                              SpeedTestPhase.download =>
                                '↓ ${formatSpeedValue(live.speed)} ${formatSpeedUnit(live.speed)}',
                              SpeedTestPhase.upload =>
                                '↑ ${formatSpeedValue(live.speed)} ${formatSpeedUnit(live.speed)}',
                              _ => _phaseLabel(live.phase),
                            };
                      final valueColor = isOk
                          ? colorScheme.primary
                          : (item.testing
                                ? colorScheme.tertiary
                                : (item.skipped || result == null
                                      ? colorScheme.onSurfaceVariant
                                      : colorScheme.error));
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Material(
                          color: isSelected
                              ? colorScheme.primaryContainer.withValues(
                                  alpha: 0.45,
                                )
                              : colorScheme.onSurface.withValues(alpha: 0.04),
                          borderRadius: BorderRadius.circular(12),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: widget.groupName != null
                                ? () => _selectNode(item.name)
                                : null,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  child: Row(
                                    children: [
                                      SizedBox(
                                        width: 28,
                                        child: Text(
                                          rank != null ? '#$rank' : '—',
                                          style: context.textTheme.labelSmall
                                              ?.copyWith(
                                                color: rank != null
                                                    ? colorScheme.primary
                                                    : colorScheme
                                                          .onSurfaceVariant,
                                                fontWeight: FontWeight.w600,
                                                fontFeatures: const [
                                                  FontFeature.tabularFigures(),
                                                ],
                                              ),
                                        ),
                                      ),
                                      Expanded(
                                        child: EmojiText(
                                          item.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: context.textTheme.bodyMedium
                                              ?.copyWith(
                                                fontWeight: isSelected
                                                    ? FontWeight.w600
                                                    : null,
                                              ),
                                        ),
                                      ),
                                      if (latencyMs != null) ...[
                                        const SizedBox(width: 8),
                                        Text(
                                          '${latencyMs}ms',
                                          style: context.textTheme.labelSmall
                                              ?.copyWith(
                                                color: utils.getDelayColor(
                                                  latencyMs,
                                                ),
                                                fontFeatures: const [
                                                  FontFeature.tabularFigures(),
                                                ],
                                              ),
                                        ),
                                      ],
                                      const SizedBox(width: 10),
                                      Text(
                                        item.testing
                                            ? liveText
                                            : item.skipped
                                            ? appLocalizations
                                                  .batchSpeedTestSkipped
                                            : isOk
                                            ? result!.formattedDownload
                                            : result != null
                                            ? _errorText(result.error)
                                            : '—',
                                        style: context.textTheme.labelSmall
                                            ?.copyWith(
                                              color: valueColor,
                                              fontWeight: FontWeight.bold,
                                              fontFeatures: const [
                                                FontFeature.tabularFigures(),
                                              ],
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (item.testing)
                                  LinearProgressIndicator(
                                    minHeight: 2,
                                    value:
                                        (live?.phase ==
                                                SpeedTestPhase.download ||
                                            live?.phase ==
                                                SpeedTestPhase.upload)
                                        ? live!.progress.clamp(0.0, 1.0)
                                        : null,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
