import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../firebase_options.dart';
import '../models/turbin_data.dart';

/// Akses Firebase RTDB lewat REST API (bukan pakai firebase_database).
///
/// Alasan: plugin `firebase_database` TIDAK punya native implementation untuk
/// Windows desktop, jadi `Query#observe` / `.get()` melempar
/// MissingPluginException saat dijalankan pakai `flutter run -d windows`.
/// REST endpoint (`/<path>.json`) jalan di semua platform tanpa plugin.
class FirebaseService {
  final String _baseUrl =
      DefaultFirebaseOptions.currentPlatform.databaseURL!;

  /// Histori relay, urut terbaru dulu, dibatasi [limit] entri terakhir.
  Stream<List<RelayHistoryItem>> historiRelay({int limit = 10}) async* {
    yield await _coba(() => _ambilList('history/relay',
        (m) => RelayHistoryItem.fromJson(m), (i) => i.waktu, limit: limit));
    // Penuhi KONSEP queue FIFO firmware: otomatis hapus tertua.
    _fireForget(pruneRelayHistory);
  }

  /// Rekap kecepatan angin 5 menitan utk 1 sensor, urut menaik (waktu).
  Stream<List<TelemetryItem>> telemetryAngin(String deviceId,
      {int limit = 50}) async* {
    yield await _coba(() => _ambilList('telemetry/$deviceId',
        (m) => TelemetryItem.fromJson(m), (i) => i.waktu, limit: limit));
  }

  /// Hapus history relay tertua jika total > [maxEntries] (queue FIFO).
  Future<void> pruneRelayHistory({int maxEntries = 10}) async {
    final client = _klien();
    try {
      final data = _map(await _get(client, 'history/relay'));
      if (data == null || data.isEmpty || data.length <= maxEntries) return;

      final tertua = data.entries.toList()
        ..sort((a, b) => _ts(a.value).compareTo(_ts(b.value)));

      final hapus = tertua.take(data.length - maxEntries);
      final patch = <String, dynamic>{
        for (final e in hapus) 'history/relay/${e.key}': null,
      };
      await _patch(client, patch);
    } catch (_) {
      // ga fatal — history aja yg gagal, MQTT tetap jalan
    } finally {
      client.close();
    }
  }

  // ── helper ──────────────────────────────────────────────
  Future<List<T>> _coba<T>(Future<List<T>> Function() f) async {
    try {
      return await f();
    } catch (_) {
      return <T>[];
    }
  }

  void _fireForget(Future<void> Function() f) {
    unawaited(f().catchError((_) {}));
  }

  HttpClient _klien() =>
      HttpClient()..connectionTimeout = const Duration(seconds: 8);

  Future<String> _get(HttpClient client, String path) async {
    final req = await client.getUrl(Uri.parse('$_baseUrl/$path.json'));
    final res = await req.close();
    return res.transform(utf8.decoder).join();
  }

  Future<void> _patch(HttpClient client, Map<String, dynamic> data) async {
    final req = await client.patchUrl(Uri.parse('$_baseUrl/.json'));
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(data));
    await (await req.close()).drain<void>();
  }

  static Map<Object, dynamic>? _map(String body) {
    final data = jsonDecode(body);
    return data is Map ? data.cast<Object, dynamic>() : null;
  }

  static int _ts(dynamic e) {
    if (e is! Map) return 0;
    final ts = e['ts'] ?? e['epoch'] ?? 0;
    return ts is int ? ts : (ts as num).toInt();
  }

  /// Pakai converter & key waktu; sort descending (terbaru dulu), pakai [limit] terakhir.
  Future<List<T>> _ambilList<T>(String path, T Function(Map) bld,
      DateTime Function(T) waktuKey,
      {int limit = 10}) async {
    final client = _klien();
    try {
      final data = _map(await _get(client, path));
      if (data == null) return <T>[];
      final items = data.values
          .cast<Map>()
          .map(bld)
          .toList()
        ..sort((a, b) => waktuKey(b).compareTo(waktuKey(a)));
      return items.length <= limit
          ? items
          : items.take(limit).toList();
    } finally {
      client.close();
    }
  }
}