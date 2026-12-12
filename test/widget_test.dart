// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_turbin_app/models/device.dart';
import 'package:smart_turbin_app/services/device_topics.dart';

void main() {
  test('DeviceTopics generates proper MQTT topics and Firebase paths for turbin', () {
    const topics = DeviceTopics('turbin-01');
    expect(topics.data, 'turbin/turbin-01/data');
    expect(topics.status, 'turbin/turbin-01/status');
    expect(topics.relaySet, 'turbin/turbin-01/relay/set');
    expect(topics.relayJadwalSet, 'turbin/turbin-01/relay/jadwal/set');
    expect(topics.firebaseRoot, 'devices/turbin-01');
    expect(topics.firebaseHistoryRelay, 'devices/turbin-01/history/relay');
    expect(topics.firebaseTelemetry('ANGIN-S1'), 'devices/turbin-01/telemetry/ANGIN-S1');
  });

  test('Device serialization works properly for turbin', () {
    const device = Device(id: 'turbin-01', nama: 'Turbin Utama', lokasi: 'Bukit A');
    final json = device.toJson();
    final reconstructed = Device.fromJson(json);

    expect(reconstructed.id, 'turbin-01');
    expect(reconstructed.nama, 'Turbin Utama');
    expect(reconstructed.lokasi, 'Bukit A');
  });
}
