import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../firebase_options.dart';
import '../models/turbin_data.dart';
import 'device_topics.dart';

/// Akses Firebase RTDB lewat REST API multi-turbin dengan polling periodik.
class MultiFirebaseService {
  final String _baseUrl =
      DefaultFirebaseOptions.currentPlatform.databaseURL!;

  // ── Histori Relay ──────────────────────────────────────────────────────────
  final Map<String, StreamController<List<RelayHistoryItem>>>
      _historyControllers = {};
  final Map<String, Timer> _historyTimers = {};
  final Set<String> _historyBusy = {};

  /// Stream histori relay untuk [deviceId] dengan polling otomatis tiap 5 detik.
  Stream<List<RelayHistoryItem>> historiRelay(
    String deviceId, {
    int limit = 10,
  }) {
    if (_historyControllers.containsKey(deviceId)) {
      return _historyControllers[deviceId]!.stream;
    }

    late StreamController<List<RelayHistoryItem>> ctrl;
    ctrl = StreamController<List<RelayHistoryItem>>.broadcast(
      onCancel: () {
        _historyTimers[deviceId]?.cancel();
        _historyTimers.remove(deviceId);
        _historyControllers.remove(deviceId);
      },
    );
    _historyControllers[deviceId] = ctrl;

    final path = DeviceTopics(deviceId).firebaseHistoryRelay;

    Future<void> poll() async {
      if (_historyBusy.contains(deviceId)) return;
      _historyBusy.add(deviceId);
      try {
        final items = await _ambilList(
          path,
          (m) => RelayHistoryItem.fromJson(m),
          (i) => i.waktu,
          limit: limit,
        );
        if (!ctrl.isClosed) {
          ctrl.add(items);
        }
      } catch (e) {
        if (!ctrl.isClosed) {
          ctrl.addError(e);
        }
      } finally {
        _historyBusy.remove(deviceId);
      }
      _fireForget(() => pruneRelayHistory(deviceId, maxEntries: limit));
    }

    poll();
    _historyTimers[deviceId] =
        Timer.periodic(const Duration(seconds: 5), (_) => poll());
    return ctrl.stream;
  }

  // ── Telemetri Angin ────────────────────────────────────────────────────────
  final Map<String, StreamController<List<TelemetryItem>>>
      _telemetryControllers = {};
  final Map<String, Timer> _telemetryTimers = {};

  /// Rekap kecepatan angin 5 menitan untuk [deviceId] dan [subKey].
  Stream<List<TelemetryItem>> telemetryAngin(
    String deviceId,
    String subKey, {
    int limit = 50,
  }) {
    final key = '$deviceId/$subKey';
    if (_telemetryControllers.containsKey(key)) {
      return _telemetryControllers[key]!.stream;
    }

    late StreamController<List<TelemetryItem>> ctrl;
    ctrl = StreamController<List<TelemetryItem>>.broadcast(
      onCancel: () {
        _telemetryTimers[key]?.cancel();
        _telemetryTimers.remove(key);
        _telemetryControllers.remove(key);
      },
    );
    _telemetryControllers[key] = ctrl;

    final path = DeviceTopics(deviceId).firebaseTelemetry(subKey);

    Future<void> poll() async {
      try {
        final items = await _ambilList(
          path,
          (m) => TelemetryItem.fromJson(m),
          (i) => i.waktu,
          limit: limit,
        );
        if (!ctrl.isClosed) {
          ctrl.add(items);
        }
      } catch (e) {
        if (!ctrl.isClosed) {
          ctrl.addError(e);
        }
      }
    }

    poll();
    _telemetryTimers[key] =
        Timer.periodic(const Duration(seconds: 5), (_) => poll());
    return ctrl.stream;
  }

  /// Pruning histori relay (queue FIFO) agar tidak melebihi [maxEntries].
  Future<void> pruneRelayHistory(String deviceId, {int maxEntries = 10}) async {
    final client = _klien();
    try {
      final path = DeviceTopics(deviceId).firebaseHistoryRelay;
      final data = _map(await _get(client, path));
      if (data == null || data.isEmpty || data.length <= maxEntries) return;

      final tertua = data.entries.toList()
        ..sort((a, b) => _ts(a.value).compareTo(_ts(b.value)));

      final hapus = tertua.take(data.length - maxEntries);
      final patch = <String, dynamic>{
        for (final e in hapus) '$path/${e.key}': null,
      };
      await _patch(client, patch);
    } catch (_) {
    } finally {
      client.close();
    }
  }

  void _fireForget(Future<void> Function() f) {
    unawaited(f().catchError((_) {}));
  }

  HttpClient _klien() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 4);

  Future<dynamic> _get(HttpClient c, String path) async {
    final req = await c.getUrl(Uri.parse('$_baseUrl/$path.json'));
    final res = await req.close();
    if (res.statusCode != 200) return null;
    final body = await res.transform(utf8.decoder).join();
    return jsonDecode(body);
  }

  Future<void> _patch(HttpClient c, Map<String, dynamic> data) async {
    final req = await c.patchUrl(Uri.parse('$_baseUrl/.json'));
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(data));
    final res = await req.close();
    await res.drain();
  }

  Map<String, dynamic>? _map(dynamic v) =>
      v is Map ? v.cast<String, dynamic>() : null;

  int _ts(dynamic v) {
    if (v is! Map) return 0;
    final m = v.cast<String, dynamic>();
    int ts = (m['ts'] ?? m['epoch'] ?? 0) as int;
    if (ts > 0 && ts < 1000000000000) {
      ts *= 1000;
    }
    return ts;
  }

  Future<List<T>> _ambilList<T>(
    String path,
    T Function(Map<String, dynamic>) fromJson,
    DateTime Function(T) waktu, {
    int limit = 10,
  }) async {
    final client = _klien();
    try {
      final raw = _map(await _get(client, path));
      if (raw == null) return [];
      final list = raw.values
          .whereType<Map>()
          .map((m) => fromJson(m.cast<String, dynamic>()))
          .toList()
        ..sort((a, b) => waktu(b).compareTo(waktu(a)));
      return list.take(limit).toList();
    } finally {
      client.close();
    }
  }

  void dispose() {
    for (final t in _historyTimers.values) {
      t.cancel();
    }
    for (final t in _telemetryTimers.values) {
      t.cancel();
    }
    for (final c in _historyControllers.values) {
      c.close();
    }
    for (final c in _telemetryControllers.values) {
      c.close();
    }
    _historyTimers.clear();
    _telemetryTimers.clear();
    _historyControllers.clear();
    _telemetryControllers.clear();
  }
}
