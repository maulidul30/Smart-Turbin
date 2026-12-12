import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/device.dart';

/// Simpan dan muat daftar turbin yang terdaftar menggunakan shared_preferences.
class DeviceStorage {
  static const String _kKey = 'smart_turbin_devices_v1';

  /// Muat daftar turbin dari penyimpanan lokal.
  static Future<List<Device>> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kKey);
      if (raw == null || raw.isEmpty) return [];
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map<String, dynamic>>()
          .map(Device.fromJson)
          .toList();
    } catch (e) {
      return [];
    }
  }

  /// Simpan daftar turbin ke penyimpanan lokal.
  static Future<void> save(List<Device> devices) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = jsonEncode(devices.map((d) => d.toJson()).toList());
    await prefs.setString(_kKey, raw);
  }
}
