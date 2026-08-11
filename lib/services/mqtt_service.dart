import 'dart:async';
import 'dart:convert';

import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

import '../models/turbin_data.dart';

/// Service untuk koneksi MQTT ke broker (data realtime dari ESP32)
class MqttService {
  // Konfigurasi broker MQTT - HARUS SAMA dengan firmware ESP32
  static const String _broker = 'broker.emqx.io';
  static const int _port = 1883;

  // ClientId WAJIB unik per koneksi (MQTT spec). Kalau sama (misal 2 dashboard:
  // Windows + Android), broker emqx.io akan KICK koneksi lama → salah satu tampil
  // ESP off walau online. Tambah random suffix biar aman multi-instance.
  static final String _clientId =
      'smart_turbin_app_${DateTime.now().millisecondsSinceEpoch}_${_acak()}';
  static String _acak() => DateTime.now().microsecondsSinceEpoch.remainder(100000).toString();

  // Topics MQTT - HARUS SAMA dengan firmware ESP32
  static const String _topicData = 'turbin/data';
  static const String _topicRelaySet = 'turbin/relay/set';
  static const String _topicJadwalSet = 'turbin/relay/jadwal/set';
  static const String _topicStatus = 'turbin/status'; // LWT

  late MqttServerClient _client;
  bool _isConnecting = false;
  StreamSubscription<dynamic>? _pesanSub;

  final StreamController<bool> _espStatusController = StreamController<bool>.broadcast();
  final StreamController<bool> _mqttStatusController = StreamController<bool>.broadcast();
  final StreamController<TurbinData> _dataController = StreamController<TurbinData>.broadcast();

  /// Stream status ESP device (online/offline dari turbin/status)
  Stream<bool> get espStatusStream => _espStatusController.stream;

  /// Stream status koneksi MQTT (dashboard terhubung ke broker)
  Stream<bool> get mqttStatusStream => _mqttStatusController.stream;

  /// Stream data turbin realtime dari MQTT
  Stream<TurbinData> get dataStream => _dataController.stream;

  MqttService() {
    _client = MqttServerClient(_broker, _clientId);
    _client.port = _port;
    _client.keepAlivePeriod = 20;
    _client.onConnected = _onConnected;
    _client.onDisconnected = _onDisconnected;
    _client.onSubscribed = _onSubscribed;
    _client.autoReconnect = true;
    _client.logging(on: false);
    _client.setProtocolV311();
  }

  Future<void> connect() async {
    if (_isConnecting || _client.connectionStatus?.state == MqttConnectionState.connected) {
      return;
    }
    _isConnecting = true;
    try {
      await _client.connect();
    } catch (e) {
      print('MQTT connect error: $e');
      _client.disconnect();
      _mqttStatusController.add(false);
      _espStatusController.add(false);
    } finally {
      _isConnecting = false;
    }
  }

  void _onConnected() {
    print('MQTT connected to $_broker');
    _mqttStatusController.add(true);

    // Setiap connect() membuat `subscriptionsManager` BARU → `updates` mengembalikan
    // stream BARU (lihat mqtt_client: connect() -> SubscriptionsManager baru,
    // disconnect() -> manager di-null). Jadi listener lama (stream lama) mati
    // setelah reconnect. Cancel dulu lalu re-listen ke stream baru; ini juga
    // mencegah penumpukan listener -> pesan tidak di-parse dobel.
    _pesanSub?.cancel();
    _pesanSub = _client.updates?.listen((List<MqttReceivedMessage<MqttMessage>> messages) {
      for (var message in messages) {
        final recMessage = message.payload as MqttPublishMessage;
        final payload = MqttPublishPayload.bytesToStringAsString(recMessage.payload.message);

        if (message.topic == _topicData) {
          _parseDataMessage(payload);
        } else if (message.topic == 'turbin/status') {
          _handleStatusMessage(payload);
        }
      }
    });

    _client.subscribe(_topicData, MqttQos.atLeastOnce);
    _client.subscribe(_topicStatus, MqttQos.atLeastOnce);
  }

  void _handleStatusMessage(String payload) {
    final isOnline = payload.trim().toLowerCase() == 'online';
    print('MQTT device status: $payload');
    _espStatusController.add(isOnline);
  }

  void _onDisconnected() {
    print('MQTT disconnected');
    _mqttStatusController.add(false);
  }

  void _onSubscribed(String topic) {
    print('MQTT subscribed to $topic');
  }

  /// Parse pesan JSON dari ESP32 menjadi TurbinData
  /// Format dari firmware: {angin:{s1,s2,s3}, daya:{masuk:{v,i,p}, keluar:{v,i,p}},
  /// baterai:{v,persen,status}, relay:{status,mode}, jadwal:[...]}
  void _parseDataMessage(String payload) {
    try {
      final json = jsonDecode(payload) as Map<String, dynamic>;

      // Konversi format firmware ke format model Flutter
      final angin = json['angin'] as Map<String, dynamic>? ?? {};
      final rotor = json['rotor'] as Map<String, dynamic>? ?? {};
      final daya = json['daya'] as Map<String, dynamic>? ?? {};
      final masuk = daya['masuk'] as Map<String, dynamic>? ?? {};
      final keluar = daya['keluar'] as Map<String, dynamic>? ?? {};
      final baterai = json['baterai'] as Map<String, dynamic>? ?? {};
      final relay = json['relay'] as Map<String, dynamic>? ?? {};

      final convertedJson = {
        'anginS1': angin['s1'] ?? 0,
        'anginS2': angin['s2'] ?? 0,
        'anginS3': angin['s3'] ?? 0,
        'rotorRpm': rotor['rpm'] ?? 0,
        'dayaMasuk': {
          'tegangan': masuk['v'] ?? 0,
          'arus': masuk['i'] ?? 0,
          'daya': masuk['p'] ?? 0,
        },
        'dayaKeluar': {
          'tegangan': keluar['v'] ?? 0,
          'arus': keluar['i'] ?? 0,
          'daya': keluar['p'] ?? 0,
        },
        'teganganBaterai': baterai['v'] ?? 0,
        'persenBaterai': baterai['persen'] ?? 0,
        'statusBaterai': baterai['status'] ?? 'Unknown',
        'batteryProtect': baterai['protect'] ?? false,
        'overloadProtect': baterai['overload'] ?? false,
        'relayOn': relay['status'] == 'ON',
        'relayMode': relay['mode'] ?? 'AUTO',
        'jadwal': json['jadwal'] ?? [],
      };

      final data = TurbinData.fromJson(convertedJson);
      _dataController.add(data);
    } catch (e) {
      print('Error parsing MQTT data: $e');
    }
  }

  /// Kirim perintah relay: "ON", "OFF", atau "AUTO"
  /// Firmware mengharapkan payload plain text, bukan JSON
  void setRelay(String perintah) {
    if (_client.connectionStatus?.state != MqttConnectionState.connected) {
      print('MQTT not connected, cannot send relay command');
      return;
    }

    // Firmware ESP32 expects plain text "ON", "OFF", or "AUTO"
    final builder = MqttClientPayloadBuilder();
    builder.addString(perintah);

    _client.publishMessage(
      _topicRelaySet,
      MqttQos.atLeastOnce,
      builder.payload!,
    );

    print('MQTT sent relay command: $perintah');
  }

  /// Kirim jadwal relay ke ESP32
  /// Firmware mengharapkan JSON array langsung: [{"mulai":"2026-07-16 06:00","selesai":"2026-07-16 09:00","aktif":true},...]
  void setJadwal(List<Map<String, dynamic>> slots) {
    if (_client.connectionStatus?.state != MqttConnectionState.connected) {
      print('MQTT not connected, cannot send jadwal');
      return;
    }

    // Firmware ESP32 expects JSON array directly, not wrapped in object
    final message = jsonEncode(slots);
    final builder = MqttClientPayloadBuilder();
    builder.addString(message);

    _client.publishMessage(
      _topicJadwalSet,
      MqttQos.atLeastOnce,
      builder.payload!,
    );

    print('MQTT sent jadwal: ${slots.length} slots');
  }

  /// Reconnect MQTT — disconnect dulu, biarkan autoReconnect sambung ulang
  void reconnect() {
    if (_client.connectionStatus?.state == MqttConnectionState.connected) {
      _client.disconnect();
    } else {
      connect();
    }
  }

  /// Cleanup saat service di-dispose
  void dispose() {
    _client.disconnect();
    _espStatusController.close();
    _mqttStatusController.close();
    _dataController.close();
  }
}