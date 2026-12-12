/// Kelas tunggal yang memegang SEMUA topik MQTT dan path Firebase
/// untuk satu perangkat turbin angin berdasarkan ID-nya.
class DeviceTopics {
  final String id;

  const DeviceTopics(this.id);

  // ── Topik MQTT Subscribe (ESP → App) ──────────────────────────────────────
  /// JSON status lengkap, retained.
  String get data => 'turbin/$id/data';

  /// Teks "online"/"offline" (LWT), retained.
  String get status => 'turbin/$id/status';

  // ── Topik MQTT Publish (App → ESP) ────────────────────────────────────────
  /// Perintah relay: "ON" | "OFF" | "AUTO"
  String get relaySet => 'turbin/$id/relay/set';

  /// Array jadwal relay (JSON).
  String get relayJadwalSet => 'turbin/$id/relay/jadwal/set';

  // ── Path Firebase Realtime Database ───────────────────────────────────────
  /// Root node perangkat ini di Firebase: "devices/<id>"
  String get firebaseRoot => 'devices/$id';

  /// Telemetri rekap 5 menit: "devices/<id>/telemetry/<subKey>"
  String firebaseTelemetry(String subKey) => 'devices/$id/telemetry/$subKey';

  /// Histori relay: "devices/<id>/history/relay"
  String get firebaseHistoryRelay => 'devices/$id/history/relay';

  @override
  String toString() => 'DeviceTopics($id)';
}
