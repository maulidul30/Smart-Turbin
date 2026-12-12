import 'turbin_data.dart';

/// Model satu perangkat turbin angin yang terdaftar di aplikasi.
class Device {
  final String id;       // ID unik ESP32, mis. "turbin-A1B2C3" atau "turbin-1"
  final String nama;     // Nama ramah pengguna, mis. "Turbin Blok Utara"
  final String lokasi;   // Lokasi, mis. "Bukit Timur"

  const Device({
    required this.id,
    required this.nama,
    required this.lokasi,
  });

  Device copyWith({String? id, String? nama, String? lokasi}) {
    return Device(
      id: id ?? this.id,
      nama: nama ?? this.nama,
      lokasi: lokasi ?? this.lokasi,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'nama': nama,
        'lokasi': lokasi,
      };

  factory Device.fromJson(Map<String, dynamic> json) {
    return Device(
      id: json['id'] as String,
      nama: json['nama'] as String? ?? json['id'] as String,
      lokasi: json['lokasi'] as String? ?? '',
    );
  }

  @override
  bool operator ==(Object other) =>
      other is Device && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// State realtime satu turbin — diisi dari pesan MQTT.
class DeviceState {
  final TurbinData data;
  final bool espOnline;
  final DateTime? waktuDataTerakhir;

  const DeviceState({
    required this.data,
    required this.espOnline,
    this.waktuDataTerakhir,
  });

  factory DeviceState.kosong() => DeviceState(
        data: TurbinData.kosong(),
        espOnline: false,
      );

  DeviceState copyWith({
    TurbinData? data,
    bool? espOnline,
    DateTime? waktuDataTerakhir,
  }) {
    return DeviceState(
      data: data ?? this.data,
      espOnline: espOnline ?? this.espOnline,
      waktuDataTerakhir: waktuDataTerakhir ?? this.waktuDataTerakhir,
    );
  }

  /// True bila data terakhir diterima lebih dari [batas] yang lalu.
  bool dataLama([Duration batas = const Duration(minutes: 3)]) {
    if (waktuDataTerakhir == null) return false;
    return DateTime.now().difference(waktuDataTerakhir!) > batas;
  }
}
