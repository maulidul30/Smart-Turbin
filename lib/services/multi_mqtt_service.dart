import 'dart:async';
import 'dart:convert';

import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

import '../models/device.dart';
import '../models/turbin_data.dart';
import 'device_topics.dart';

/// Konfigurasi broker MQTT smart turbin
class MqttConfig {
  static const String host = 'broker.emqx.io';
  static const int port = 1883;
  static const String username = '';
  static const String password = '';

  static String generateClientId() =>
      'smart_turbin_app_${DateTime.now().microsecondsSinceEpoch}';
}

/// Service MQTT multi-turbin
class MultiMqttService {
  late final MqttServerClient _client;
  bool _isConnecting = false;

  final Set<String> _subscribedIds = {};
  final Map<String, DeviceState> _states = {};
  final Map<String, Timer> _offlineTimers = {};
  static const Duration _espTimeout = Duration(seconds: 6);

  final StreamController<Map<String, DeviceState>> _statesController =
      StreamController<Map<String, DeviceState>>.broadcast();

  final StreamController<bool> _mqttStatusController =
      StreamController<bool>.broadcast();

  Stream<Map<String, DeviceState>> get statesStream => _statesController.stream;
  Stream<bool> get mqttStatusStream => _mqttStatusController.stream;

  bool get isConnected =>
      _client.connectionStatus?.state == MqttConnectionState.connected;

  Map<String, DeviceState> get states => Map.unmodifiable(_states);

  StreamSubscription<dynamic>? _pesanSub;

  MultiMqttService() {
    _client = MqttServerClient(MqttConfig.host, MqttConfig.generateClientId());
    _client.port = MqttConfig.port;
    _client.keepAlivePeriod = 20;
    _client.onConnected = _onConnected;
    _client.onDisconnected = _onDisconnected;
    _client.autoReconnect = true;
    _client.logging(on: false);
    _client.setProtocolV311();
  }

  Future<void> connect() async {
    if (_isConnecting || isConnected) return;
    _isConnecting = true;
    try {
      await _client.connect(
        MqttConfig.username.isEmpty ? null : MqttConfig.username,
        MqttConfig.password.isEmpty ? null : MqttConfig.password,
      );
    } catch (_) {
      _client.disconnect();
      _mqttStatusController.add(false);
    } finally {
      _isConnecting = false;
    }
  }

  void dispose() {
    for (final t in _offlineTimers.values) {
      t.cancel();
    }
    _offlineTimers.clear();
    _pesanSub?.cancel();
    _client.disconnect();
    _statesController.close();
    _mqttStatusController.close();
  }

  void syncDevices(List<String> deviceIds) {
    final newIds = deviceIds.toSet();
    for (final id in newIds.difference(_subscribedIds)) {
      _subscribeDevice(id);
    }
    for (final id in _subscribedIds.difference(newIds)) {
      _unsubscribeDevice(id);
    }
  }

  void _subscribeDevice(String id) {
    if (!isConnected) {
      _subscribedIds.add(id);
      _states.putIfAbsent(id, DeviceState.kosong);
      return;
    }
    final topics = DeviceTopics(id);
    _client.subscribe(topics.data, MqttQos.atLeastOnce);
    _client.subscribe(topics.status, MqttQos.atLeastOnce);
    _subscribedIds.add(id);
    _states.putIfAbsent(id, DeviceState.kosong);
    _notify();
  }

  void _unsubscribeDevice(String id) {
    final topics = DeviceTopics(id);
    if (isConnected) {
      _client.unsubscribe(topics.data);
      _client.unsubscribe(topics.status);
    }
    _subscribedIds.remove(id);
    _states.remove(id);
    _offlineTimers[id]?.cancel();
    _offlineTimers.remove(id);
    _notify();
  }

  void _onConnected() {
    _mqttStatusController.add(true);

    _pesanSub?.cancel();
    _pesanSub = _client.updates?.listen(_onPesan);

    for (final id in List.of(_subscribedIds)) {
      final topics = DeviceTopics(id);
      _client.subscribe(topics.data, MqttQos.atLeastOnce);
      _client.subscribe(topics.status, MqttQos.atLeastOnce);
    }
  }

  void _onDisconnected() {
    _mqttStatusController.add(false);
    for (final id in _subscribedIds) {
      _states[id] = (_states[id] ?? DeviceState.kosong())
          .copyWith(espOnline: false);
    }
    _notify();
  }

  void _onPesan(List<MqttReceivedMessage<MqttMessage>> messages) {
    for (final msg in messages) {
      final pub = msg.payload as MqttPublishMessage;
      final payload =
          MqttPublishPayload.bytesToStringAsString(pub.payload.message);
      final topic = msg.topic;

      final parts = topic.split('/');
      if (parts.length < 3 || parts[0] != 'turbin') continue;
      final id = parts[1];
      if (!_subscribedIds.contains(id)) continue;

      if (topic == DeviceTopics(id).data) {
        _parseData(id, payload);
      } else if (topic == DeviceTopics(id).status) {
        _parseStatus(id, payload);
      }
    }
  }

  void _parseStatus(String id, String payload) {
    final online = payload.trim().toLowerCase() == 'online';
    _states[id] =
        (_states[id] ?? DeviceState.kosong()).copyWith(espOnline: online);
    _notify();
  }

  void _parseData(String id, String payload) {
    try {
      final json = jsonDecode(payload) as Map<String, dynamic>;

      final angin = json['angin'] as Map<String, dynamic>? ?? {};
      final rotor = json['rotor'] as Map<String, dynamic>? ?? {};
      final daya = json['daya'] as Map<String, dynamic>? ?? {};
      final masuk = daya['masuk'] as Map<String, dynamic>? ?? {};
      final keluar = daya['keluar'] as Map<String, dynamic>? ?? {};
      final baterai = json['baterai'] as Map<String, dynamic>? ?? {};
      final relay = json['relay'] as Map<String, dynamic>? ?? {};

      double parseNum(dynamic val) {
        if (val == null) return 0.0;
        if (val is num) return val.toDouble();
        if (val is String) return double.tryParse(val) ?? 0.0;
        return 0.0;
      }

      final converted = {
        'dayaMasuk': {
          'tegangan': parseNum(masuk['v']),
          'arus': parseNum(masuk['i']),
          'daya': parseNum(masuk['p']),
        },
        'dayaKeluar': {
          'tegangan': parseNum(keluar['v']),
          'arus': parseNum(keluar['i']),
          'daya': parseNum(keluar['p']),
        },
        'teganganBaterai': parseNum(baterai['v']),
        'arusBaterai': parseNum(baterai['i']),
        'dayaBaterai': parseNum(baterai['p']),
        'persenBaterai': parseNum(baterai['persen']),
        'statusBaterai': baterai['status']?.toString() ?? 'Unknown',
        'batteryProtect': baterai['protect'] == true,
        'overloadProtect': baterai['overload'] == true,
        'anginS1': parseNum(angin['s1']),
        'anginS2': parseNum(angin['s2']),
        'anginS3': parseNum(angin['s3']),
        'rotorRpm': parseNum(rotor['rpm']),
        'relayOn': relay['status'] == 'ON',
        'relayMode': _parseMode(relay['mode']),
        'jadwal': json['jadwal'] ?? [],
      };

      final data = TurbinData.fromJson(converted);
      final prev = _states[id] ?? DeviceState.kosong();
      _states[id] = prev.copyWith(
        data: data,
        espOnline: true,
        waktuDataTerakhir: DateTime.now(),
      );

      _offlineTimers[id]?.cancel();
      _offlineTimers[id] = Timer(_espTimeout, () {
        if (_states.containsKey(id)) {
          _states[id] = _states[id]!.copyWith(espOnline: false);
          _notify();
        }
      });

      _notify();
    } catch (_) {}
  }

  static String _parseMode(dynamic mode) {
    if (mode == null) return 'AUTO';
    final s = mode.toString().toUpperCase();
    if (s == 'MANUAL_ON' || s == 'MANUAL') return 'MANUAL_ON';
    if (s == 'MANUAL_OFF') return 'MANUAL_OFF';
    return 'AUTO';
  }

  void _notify() {
    if (!_statesController.isClosed) {
      _statesController.add(Map.of(_states));
    }
  }

  void publish(String topic, String message) {
    if (!isConnected) return;
    final builder = MqttClientPayloadBuilder();
    builder.addString(message);
    _client.publishMessage(topic, MqttQos.atLeastOnce, builder.payload!);
  }

  void publishJson(String topic, dynamic data) {
    publish(topic, jsonEncode(data));
  }

  void setRelay(String deviceId, String perintah) {
    publish(DeviceTopics(deviceId).relaySet, perintah);
  }

  void setJadwal(String deviceId, List<Map<String, dynamic>> slots) {
    publishJson(DeviceTopics(deviceId).relayJadwalSet, slots);
  }

  void updateStateOptimistic(String id, DeviceState newState) {
    _states[id] = newState;
    _notify();
  }
}
