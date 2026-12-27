import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bett_box/clash/clash.dart';
import 'package:bett_box/common/common.dart';
import 'package:bett_box/enum/enum.dart';
import 'package:bett_box/models/models.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

Future<String?> _resolveAppleSystemDnsFallback() async {
  try {
    final addresses = await InternetAddress.lookup(
      'mensura.cdn-apple.com',
    ).timeout(const Duration(seconds: 3));
    for (final addr in addresses) {
      if (utils.classifyIp(addr.address) == IpCategory.public) {
        return addr.address;
      }
    }
  } catch (_) {}
  try {
    final response = await request
        .getTextResponseForUrl(
          'https://223.5.5.5/resolve?name=mensura.cdn-apple.com&type=A',
        )
        .timeout(const Duration(seconds: 5));
    final body = response.data;
    final json = body is Map
        ? body as Map<String, dynamic>
        : (body is String ? jsonDecode(body) as Map<String, dynamic> : null);
    final answers = json?['Answer'];
    if (answers is List) {
      for (final item in answers) {
        final data = item is Map ? item['data']?.toString() ?? '' : '';
        if (utils.classifyIp(data) == IpCategory.public) {
          return data;
        }
      }
    }
  } catch (_) {}
  return null;
}

Future<SpeedTestState?> refineAppleSpeedTestServer({
  required SpeedTestState? state,
  required SpeedTestSettings settings,
  required String proxy,
}) async {
  if (state == null || state.provider != SpeedTestProvider.apple) {
    return state;
  }
  final server = state.server;
  if (server == null) return state;
  if (!settings.useSystemDns && proxy.isNotEmpty && proxy != 'DIRECT') {
    return state;
  }

  var ip = server.ip;
  if ((ip.isEmpty || utils.classifyIp(ip) != IpCategory.public) &&
      settings.useSystemDns) {
    final resolved = await _resolveAppleSystemDnsFallback();
    if (resolved != null && resolved.isNotEmpty) {
      ip = resolved;
    }
  }
  if (ip.isEmpty || utils.classifyIp(ip) != IpCategory.public) {
    return state;
  }

  final res = await request.queryIpDetail(ip);
  final ipInfo = res.data;
  if (ipInfo == null) {
    return state;
  }

  final country = ipInfo.countryCode;
  final city = ipInfo.city?.isNotEmpty == true
      ? ipInfo.city!
      : (ipInfo.province ?? '');
  return state.copyWith(
    server: server.copyWith(
      ip: ip,
      country: country.isNotEmpty ? country : server.country,
      city: city.isNotEmpty ? city : server.city,
      colo: country == 'CN' ? '' : server.colo,
    ),
  );
}

@immutable
class SingleSpeedTestSessionState {
  final bool testing;
  final String proxy;
  final SpeedTestSettings? settings;
  final SpeedTestState? state;
  final List<(double, double)> downloadPoints;
  final List<(double, double)> uploadPoints;
  final int completedSerial;

  const SingleSpeedTestSessionState({
    this.testing = false,
    this.proxy = '',
    this.settings,
    this.state,
    this.downloadPoints = const [],
    this.uploadPoints = const [],
    this.completedSerial = 0,
  });

  SingleSpeedTestSessionState copyWith({
    bool? testing,
    String? proxy,
    SpeedTestSettings? settings,
    SpeedTestState? state,
    bool clearState = false,
    List<(double, double)>? downloadPoints,
    List<(double, double)>? uploadPoints,
    int? completedSerial,
  }) => SingleSpeedTestSessionState(
    testing: testing ?? this.testing,
    proxy: proxy ?? this.proxy,
    settings: settings ?? this.settings,
    state: clearState ? null : (state ?? this.state),
    downloadPoints: downloadPoints ?? this.downloadPoints,
    uploadPoints: uploadPoints ?? this.uploadPoints,
    completedSerial: completedSerial ?? this.completedSerial,
  );
}

class _SingleSpeedTestListener with AppMessageListener {
  final void Function(SpeedTestState state) onUpdate;

  _SingleSpeedTestListener(this.onUpdate);

  @override
  void onSpeedTest(SpeedTestState state) => onUpdate(state);
}

class SingleSpeedTestController extends Notifier<SingleSpeedTestSessionState> {
  int _serial = 0;
  _SingleSpeedTestListener? _listener;
  Map<String, dynamic>? _activeExitInfo;
  SpeedTestServer? _activeServer;

  @override
  SingleSpeedTestSessionState build() {
    ref.onDispose(() {
      _serial++;
      _detachListener();
    });
    return const SingleSpeedTestSessionState();
  }

  void _attachListener(int serial) {
    _detachListener();
    final listener = _SingleSpeedTestListener((speedState) {
      if (!ref.mounted || !state.testing || serial != _serial) return;
      final merged = speedState.copyWith(
        exitInfo: _activeExitInfo,
        server: _activeServer ?? speedState.server,
      );
      final point = (speedState.progress, speedState.speed);
      var downloadPoints = state.downloadPoints;
      var uploadPoints = state.uploadPoints;
      if (speedState.phase == SpeedTestPhase.download) {
        if (downloadPoints.isEmpty || downloadPoints.last != point) {
          downloadPoints = [...downloadPoints, point];
        }
      } else if (speedState.phase == SpeedTestPhase.upload) {
        if (uploadPoints.isEmpty || uploadPoints.last != point) {
          uploadPoints = [...uploadPoints, point];
        }
      }
      state = state.copyWith(
        state: merged,
        downloadPoints: downloadPoints,
        uploadPoints: uploadPoints,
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

  void clearDisplay() {
    if (state.testing) return;
    state = state.copyWith(
      clearState: true,
      downloadPoints: const [],
      uploadPoints: const [],
    );
  }

  Future<void> stop() async {
    if (!state.testing) return;
    await clashCore.cancelSpeedTest();
  }

  Future<void> start({
    required SpeedTestSettings settings,
    required String proxy,
    required bool isStart,
    SpeedTestState? probe,
  }) async {
    if (state.testing) return;
    final serial = ++_serial;
    _activeExitInfo = probe?.exitInfo;
    _activeServer = probe?.server;

    final initial = SpeedTestState(
      provider: settings.provider,
      direct: !isStart,
      outbound: probe?.outbound,
      server: probe?.server,
      exitInfo: probe?.exitInfo,
    );

    state = state.copyWith(
      testing: true,
      proxy: proxy,
      settings: settings,
      state: initial,
      downloadPoints: const [],
      uploadPoints: const [],
    );

    _attachListener(serial);
    SpeedTestState? result;
    try {
      result = await clashCore.startSpeedTest(
        settings: settings,
        proxy: proxy,
      );
    } catch (_) {
      result = null;
    } finally {
      if (serial == _serial) {
        _detachListener();
      }
    }

    if (!ref.mounted || serial != _serial) return;

    final finalState = (result ?? (state.state ?? initial)).copyWith(
      error: result == null ? 'unavailable' : result.error,
      exitInfo: _activeExitInfo,
      server: _activeServer ?? result?.server,
    );
    final refined =
        await refineAppleSpeedTestServer(
          state: finalState,
          settings: settings,
          proxy: proxy,
        ) ??
        finalState;
    if (!ref.mounted || serial != _serial) return;

    final succeeded =
        refined.phase == SpeedTestPhase.done && refined.error.isEmpty;
    if (succeeded) {
      await speedTestStore.addRecord(
        SpeedTestRecord(
          time: DateTime.now().millisecondsSinceEpoch,
          proxy: proxy,
          result: refined,
        ),
      );
    }
    if (!ref.mounted || serial != _serial) return;

    state = state.copyWith(
      testing: false,
      state: refined,
      completedSerial: state.completedSerial + (succeeded ? 1 : 0),
    );
  }
}

final singleSpeedTestControllerProvider =
    NotifierProvider<SingleSpeedTestController, SingleSpeedTestSessionState>(
      SingleSpeedTestController.new,
    );
