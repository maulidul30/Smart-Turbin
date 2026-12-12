# Smart Turbin App (Flutter)

Dashboard monitoring & kontrol untuk Turbin Angin Hybrid berbasis
ESP32 + INA226 + relay + RTC + jadwal. App Flutter ini mengambil
data realtime dari firmware lewat MQTT, lalu membaca histori &
rekap dari Firebase Realtime Database.

> Firmware ESP32 companion ada di folder `3_anemo_esp32-rtc_6_3ina219/`. 

---

## 1. Arsitektur Singkat

Tiga komponen: ESP32 firmware, Smart Turbin App (Flutter), dan Firebase Realtime Database.

Alur data:

- ESP32 ↔ App lewat MQTT (`broker.emqx.io`, topik `turbin/`). Dua arah: firmware publish data realtime tiap 2 detik, app publish perintah kontrol (relay ON/OFF/AUTO, jadwal).
- ESP32 → Firebase lewat REST API polos (tanpa auth). Tulis histori relay (`history/relay`) dan rekap angin 5-menitan (`telemetry/ANEMO-00x`).
- App → Firebase lewat REST API juga. Hanya baca histori & rekap.

Dua sumber data untuk app:

- Realtime (angin, RPM, daya masuk/keluar, baterai, status relay, jadwal): dari MQTT `broker.emqx.io` topik `turbin/`.
- Histori relay ON/OFF (10 entri terakhir): dari Firebase RTDB path `history/relay`.
- Rekap angin rata-rata 5-menitan: dari Firebase RTDB path `telemetry/ANEMO-00x`.

---

## 2. Topik MQTT

Broker: `broker.emqx.io:1883` (broker publik gratis, MQTT v3.1.1).
App & firmware HARUS pakai broker yang sama.

Daftar topik:

- `turbin/data` — ESP → App, QoS 1, JSON retained, publish tiap 2 detik. Lihat format lengkap di bawah.
- `turbin/status` — ESP → App, QoS 1, LWT. Payload: `online` / `offline` retained.
- `turbin/relay/set` — App → ESP, QoS 1. Plain text: `ON` / `OFF` / `AUTO`.
- `turbin/relay/jadwal/set` — App → ESP, QoS 1. JSON array langsung, maks 10 slot. Contoh payload:

  ```json
  [{"mulai":"2026-07-16 06:00","selesai":"2026-07-16 09:00","aktif":true}]
  ```

### Format JSON `turbin/data` (firmware → app)

```json
{
  "angin":   {"s1": 0.0, "s2": 0.0, "s3": 0.0},
  "rotor":   {"rpm": 0.0},
  "daya":    {
    "masuk":  {"v": 0.0, "i": 0.0, "p": 0.0},
    "keluar": {"v": 0.0, "i": 0.0, "p": 0.0}
  },
  "baterai": {"v": 0.0, "persen": 0, "status": "Unknown", "protect": false, "overload": false},
  "relay":   {"status": "OFF", "mode": "AUTO"},
  "jadwal":  [
    {"mulai": "2026-07-16 06:00", "selesai": "2026-07-16 09:00", "aktif": true}
  ]
}
```

---

## 3. Firebase Realtime Database

### Skema

```
smart-turbin-default-rtdb.../
├── history/
│   └── relay/
│       ├── -Nx...: { aksi: "ON", mode: "MANUAL", epoch: 1700000000, ts: 1700000000000 }
│       └── ...     # 10 entri terakhir (queue FIFO)
└── telemetry/
    └── ANEMO-00x/
        ├── -Ny...: { avg: 3.5, max: 5.2, ts: 1700000000000 }
        └── ...     # rekap 5-menitan
```

### Rules (development)

Firmware ESP32 menulis tanpa autentikasi (REST API polos). Set rules
ini di Firebase Console → Realtime Database → Rules:

```json
{
  "rules": {
    ".read": true,
    ".write": true
  }
}
```

### Pruning otomatis

`FirebaseService.pruneRelayHistory()` menghapus entry tertua ketika
total > 10. Dipanggil otomatis setiap kali tab History membaca data
baru. Match dengan konsep queue FIFO firmware.

---

## 4. Setup — step-by-step

### Prasyarat

- Flutter SDK ≥ 3.x (Dart ≥ 3.0)
- Visual Studio Build Tools (untuk build Windows desktop)
- Akun Firebase project `smart-turbin` (sudah ada)

### Langkah

1. Install FlutterFire CLI

   ```bash
   dart pub global activate flutterfire_cli
   flutterfire configure --project=smart-turbin
   ```

   Akan menimpa `lib/firebase_options.dart` dengan kredensial asli,
   dan generate `google-services.json` (Android) /
   `GoogleService-Info.plist` (iOS) otomatis.

2. Set Firebase RTDB rules 
   ```json
    {
      "rules": {
        ".read": true,
        ".write": true
      }
    }
    ```

3. Install dependencies

   ```bash
   flutter pub get
   ```

4. Pastikan firmware sudah jalan

   Upload `3_anemo_esp32-rtc_6_3ina219/3_anemo_esp32-rtc_6_3ina219.ino`
   ke ESP32 via Arduino IDE. ESP32 harus online & publish ke
   `broker.emqx.io` sebelum app bisa lihat data.

5. Jalankan

   ```bash
   flutter run            # device default
   flutter run -d windows # desktop Windows
   flutter run -d android # Android
   ```

### Build Windows desktop (release)

Pakai script `run.bat` di root — sudah termasuk patch Firebase SDK
CMake version (3.1 → 3.5, workaround untuk `flutter build windows`):

```cmd
run.bat
```

Output: `C:\Program Files\smart_turbin_app\smart_turbin_app.exe`

---

## 5. Struktur Kode

```
lib/
├── main.dart                              # entry point, init Firebase + theme
├── firebase_options.dart                  # GENERATED — jangan edit manual
│
├── models/
│   └── turbin_data.dart                   # TurbinData, DayaInfo, JadwalSlot,
│                                          # RelayHistoryItem, TelemetryItem
│
├── services/
│   ├── mqtt_service.dart                  # koneksi MQTT, parse payload,
│   │                                      # kirim perintah relay/jadwal
│   └── firebase_service.dart              # REST RTDB (bukan plugin)
│                                          # histori relay, telemetry angin,
│                                          # prune FIFO
│
├── screens/
│   ├── dashboard_screen.dart              # tab Dashboard (realtime)
│   └── history_jadwal_screen.dart         # tab History & Jadwal
│
├── widgets/
│   ├── app_header.dart                    # logo + status + toggle tema
│   ├── wind_card.dart                     # 3 sensor kecepatan angin
│   ├── rotor_card.dart                    # RPM rotor
│   ├── power_card.dart                    # tegangan/arus/daya (masuk & keluar)
│   ├── battery_gauge.dart                 # gauge + tegangan + status
│   ├── relay_card.dart                    # mode (Jadwal/Manual) + switch ON/OFF
│   └── monitoring_chart.dart              # grafik realtime 30 titik
│
└── theme/
    └── app_theme.dart                     # dark + light palette
```

---

## 6. Behavior Penting

### Timeout deteksi offline

App anggap ESP offline kalau 6 detik tidak ada pesan `turbin/data`
masuk. Jauh lebih cepat dari LWT broker (15 detik+). Data publish
tiap 2 detik di firmware, jadi seharusnya reset terus.

### Proteksi otomatis

Kondisi firmware & aksi app:

- `baterai.protect = true` → Auto-kirim `OFF` ke relay + tampil SnackBar warning.
- `baterai.overload = true` → Auto-kirim `OFF` ke relay + tampil SnackBar warning.
- Mode `Jadwal` & ada slot aktif → Pakai `relayOn` dari firmware (tidak di-override).
- Mode `Manual` → Switch ON/OFF kirim perintah langsung ke firmware.

### Konfirmasi optimistic update

Saat user pencet tombol, app langsung update UI lalu tunggu
firmasi dari firmware via MQTT (`_pendingRelay`). Data MQTT stale
tidak akan menimpa sebelumfirmasi cocok. Mencegah UI "bouncing".

### Batas jadwal

Maks 10 slot jadwal — sinkron dengan konstanta
`JUMLAH_SLOT_JADWAL` di firmware. Slot non-aktif diserialisasi sebagai
`{"mulai":"00:00","selesai":"00:00","aktif":false}`.

---