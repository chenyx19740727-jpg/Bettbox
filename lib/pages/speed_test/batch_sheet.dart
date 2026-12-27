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

Future<void> showRunningBatchSpeedTest(
  BuildContext context,
  BatchSpeedTestState job,
) {
  return showSheet<void>(
    context: context,
    props: const SheetProps(initialFraction: 0.88, maxWidth: 480),
    builder: (_, type) => BatchSpeedTestSheet(
      type: type,
      title: appLocalizations.batchSpeedTest,
      subject: job.subject,
      groupName: job.groupName,
      nodes: job.nodes,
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

class BatchSpeedTestProgressButton extends ConsumerWidget {
  final VoidCallback onPressed;

  const BatchSpeedTestProgressButton({
    super.key,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final job = ref.watch(batchSpeedTestControllerProvider);
    final colorScheme = context.colorScheme;
    final done = job.doneCount;
    final total = job.targetCount;
    final label = total > 0 ? '$done/$total' : '...';
    return Tooltip(
      message: appLocalizations.batchSpeedTestRunningOther(
        job.subject,
        done,
        total,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Material(
          color: colorScheme.primaryContainer,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(
                      value: job.progress,
                      strokeWidth: 2,
                      color: colorScheme.onPrimaryContainer,
                      backgroundColor: colorScheme.onPrimaryContainer
                          .withValues(alpha: 0.2),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    label,
                    style: context.textTheme.labelMedium?.copyWith(
                      color: colorScheme.onPrimaryContainer,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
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

class _BatchSpeedTestSheetState extends ConsumerState<BatchSpeedTestSheet> {
  List<BatchSpeedItem> _initialItems([
    Map<String, BatchSpeedResult>? preloaded,
  ]) {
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
    final existing =
        preloaded ??
        ref.read<Map<String, BatchSpeedResult>>(batchSpeedResultsProvider);
    return [
      for (final name in widget.nodes)
        BatchSpeedItem(
          name: name,
          cachedDelay: delayLookup(name, group?.testUrl),
          result: existing[name],
        ),
    ];
  }

  Future<void> _start() async {
    final job = ref.read(batchSpeedTestControllerProvider);
    if (job.running || widget.nodes.isEmpty) return;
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
    final items = _initialItems();
    unawaited(
      ref
          .read(batchSpeedTestControllerProvider.notifier)
          .start(
            subject: widget.subject,
            groupName: widget.groupName,
            items: items,
          ),
    );
  }

  int _rank(BatchSpeedItem item) {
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

  Widget _buildControls(
    BuildContext context,
    BatchSpeedTestState job,
    bool runningAny,
  ) {
    final colorScheme = context.colorScheme;
    final controller = ref.read(batchSpeedTestControllerProvider.notifier);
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
                      selected: job.duration == sec,
                      visualDensity: VisualDensity.compact,
                      onSelected: runningAny
                          ? null
                          : (_) => controller.setOptions(duration: sec),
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
                selected: job.downloadOnly,
                visualDensity: VisualDensity.compact,
                onSelected: runningAny
                    ? null
                    : (v) => controller.setOptions(downloadOnly: v),
              ),
              FilterChip(
                label: Text(appLocalizations.batchSpeedTestSkipTimeout),
                selected: job.skipFailedDelay,
                visualDensity: VisualDensity.compact,
                onSelected: runningAny
                    ? null
                    : (v) => controller.setOptions(skipFailedDelay: v),
              ),
              FilterChip(
                label: Text(appLocalizations.batchSpeedTestQuickLatency),
                selected: job.quickLatency,
                visualDensity: VisualDensity.compact,
                onSelected: runningAny
                    ? null
                    : (v) => controller.setOptions(quickLatency: v),
              ),
              FilterChip(
                label: Text(appLocalizations.batchSpeedTestAutoSort),
                selected: job.autoSort,
                visualDensity: VisualDensity.compact,
                onSelected: runningAny
                    ? null
                    : (v) => controller.setOptions(autoSort: v),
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
    final job = ref.watch(batchSpeedTestControllerProvider);
    final controller = ref.read(batchSpeedTestControllerProvider.notifier);
    final matchesJob = job.matches(widget.groupName, widget.subject);
    final runningThis = job.running && matchesJob;
    final runningOther = job.running && !matchesJob;

    final items = matchesJob && job.items.isNotEmpty
        ? job.items
        : _initialItems(ref.watch(batchSpeedResultsProvider));
    final selectedName = widget.groupName != null
        ? (ref.watch(getSelectedProxyNameProvider(widget.groupName!)) ?? '')
        : '';

    final targets = items.where((item) => !item.skipped).toList();
    final doneCount = targets.where((item) => item.result != null).length;
    final okCount = targets.where((item) => item.result?.ok ?? false).length;
    final usedBytes = matchesJob ? job.usedBytes : 0;
    final stoppedEarly = matchesJob && job.stoppedEarly;

    final sorted = [...items]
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
        if (!job.running && okCount > 0)
          IconButton(
            tooltip: appLocalizations.batchSpeedTestApplySort,
            onPressed: () => controller.applyBandwidthSort(notify: true),
            icon: const AppIcon(Icons.sort_rounded),
          ),
        if (!job.running && items.any((item) => item.result != null))
          IconButton(
            tooltip: appLocalizations.batchSpeedTestClear,
            onPressed: controller.clearResults,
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
                  onPressed: runningThis
                      ? controller.stop
                      : (!runningOther && coreRunning && items.isNotEmpty
                            ? _start
                            : null),
                  icon: AppIcon(
                    runningThis
                        ? Icons.stop_rounded
                        : Icons.play_arrow_rounded,
                    size: 18,
                  ),
                  label: Text(
                    runningThis
                        ? appLocalizations.stop
                        : (doneCount > 0
                              ? appLocalizations.speedTestAgain
                              : appLocalizations.speedTestStart),
                  ),
                ),
              ],
            ),
          ),
          _buildControls(context, job, job.running),
          if (runningOther)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: ToolNote(
                      icon: Icons.info_outline_rounded,
                      text: appLocalizations.batchSpeedTestRunningOther(
                        job.subject,
                        job.doneCount,
                        job.targetCount,
                      ),
                      color: colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: controller.stop,
                    child: Text(appLocalizations.stop),
                  ),
                ],
              ),
            ),
          if (!coreRunning)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: ToolNote(
                icon: Icons.info_outline_rounded,
                text: appLocalizations.batchSpeedTestCoreRequired,
                color: colorScheme.error,
              ),
            ),
          if (stoppedEarly && !runningThis && okCount > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => controller.applyBandwidthSort(notify: true),
                  icon: const AppIcon(Icons.sort_rounded, size: 18),
                  label: Text(appLocalizations.batchSpeedTestApplySort),
                ),
              ),
            ),
          if (runningThis)
            LinearProgressIndicator(
              minHeight: 2,
              value: targets.isEmpty ? null : doneCount / targets.length,
            )
          else
            const SizedBox(height: 2),
          Expanded(
            child: items.isEmpty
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
                      final latencyMs = (result?.latency ?? 0) > 0
                          ? result!.latency.round()
                          : (item.cachedDelay != null && item.cachedDelay! > 0
                                ? item.cachedDelay
                                : null);
                      final live = runningThis && item.testing
                          ? job.liveState
                          : null;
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
