# Bug Audit — Smart Turbin App

Dibuat 2026-09-11. Daftar bug yang diketahui, pemicu, dampak, dan langkah perbaikan.
Dokumen ini sebagai "peta" untuk dikerjakan later, tidak harus langsung selesai semua.

---

## Legenda Severitas

- **CRITICAL** — Bisa crash / leak / data salah saat pemakaian normal.
- **HIGH** — Berpotensi crash atau salah kirim perintah; keamanan longgar.
- **MEDIUM** — UX sedikit off / race condition kecil.
- **LOW** — Deprecation, test coverage, code hygiene.

---

## CRITICAL

### C1 — MQTT listener duplicate setelah reconnect
- **File**: `lib/services/mqtt_service.dart`
- **Pemicu**: MQTT reconnect (broker drop, WiFi turun sebentar, user tekan "Reconnect" via pull-to-refresh).
- **Dampak**: Setiap reconnect menambah listener baru tanpa batalkan lama. Pesan dibaca N kali setelah N reconnect → buffer grafik melipat, state relay salah, sensor angin berganda.
- **Cara reproduce**: Sambungkan app → cabut WiFi / matikan broker → tunggu reconnect → cek log, pesan "MQTT connected" muncul sekali tapi listener menumpuk.
- **Langkah perbaikan**:
  1. Buka `lib/services/mqtt_service.dart`.
  2. Di `_onConnected()`, simpan kembali `_pesanSub` (sudah ada di file, tapi perlu pastikan listener lama dibatalkan sebelum subscribe ulang — baris 83 `_pesanSub?.cancel()` sudah ada).
  3. Pastikan `subscribe()` tidak dipanggil berkali-kali tanpa unsubscribe, karena `_client.subscribe` menambah subscriber baru tiap panggilan.
  4. Test: subscribe 1x saja saat connect, jangan subscribe ulang tiap reconnect.
- **Status**: Belum diperbaiki.

### C2 — Dashboard stream subscriptions tidak pernah dibatalkan
- **File**: `lib/screens/dashboard_screen.dart`
- **Pemicu**: Widget dispose (user pindah tab, hot-reload, atau Navigator pop).
- **Dampak**: Memory leak (listener tetap hidup), dan bisa crash "setState() called after dispose" kalau callback terlambat.
- **Cara reproduce**: Buka Dashboard → pindah ke History → balik → ulangi 5x → cek log.
- **Langkah perbaikan**:
  1. Di `initState()`, simpan `StreamSubscription` dari `dataStream`, `mqttStatusStream`, `espStatusStream`.
  2. Di `dispose()`, panggil `.cancel()` untuk setiap subscription sebelum `_mqtt.dispose()`.
  3. Test: jalankan test atau manual pindah tab berkali-kali, pastikan tidak ada error di log.
- **Status**: Belum diperbaiki.

### C3 — Firebase prune loop
- **File**: `lib/screens/history_jadwal_screen.dart` baris 43–46; `lib/services/firebase_service.dart` baris 34–53.
- **Pencetus**: Buka tab History saat ada >10 entri relay di Firebase.
- **Dampak**: Stream `historiRelay` → `pruneRelayHistory` (tulis hapus) → stream terpicu lagi → `pruneRelayHistory` lagi → loop sampai count ≤ 10. Tiap siklus = 1 baca + 1 tulis ke Firebase RTDB. Dengan 50 entri, itu 40 siklus × 2 operasi = 80 panggilan. Kalau beberapa device bersamaan, RTDB ter-thrashing.
- **Cara reproduce**: Manual masukkan 20+ entri ke `history/relay` via Firebase Console → buka tab History.
- **Langkah perbaikan** (pilih salah satu):
  - **Pilihan A (paling simpel)**: Hapus listener `_fb.historiRelay().listen(...)` di `initState()` dan panggil `_fb.pruneRelayHistory()` sekali saja di `initState()` sebagai Future. Prune bukan untuk realtime — cukup jalan sekali saat tab dibuka.
  - **Pilihan B**: Tambah flag `_pruning` yang diset `true` sebelum panggil prune, dan cek flag di listener (skip kalau sedang pruning). Reset setelah selesai.
- **Status**: Belum diperbaiki.

---

## HIGH

### H1 — MQTT broker tanpa autentikasi
- **File**: `lib/services/mqtt_service.dart` baris 12–13.
- **Pemicu**: Tidak ada (selalu aktif).
- **Dampak**: Siapa saja bisa subscribe `turbin/data` (baca semua data sensor) atau publish ke `turbin/relay/set` (hidupkan/matikan relay fisik). Perangkat di internet bisa mengontrol turbin.
- **Langkah perbaikan**:
  - Gunakan broker MQTT privat (misal VM sendiri, HiveMQ Cloud gratis tier, atau EMQX Cloud).
  - Atau set username/password di broker dan tambahkan di `MqttService` (`_username`, `_password`).
  - Catatan: ini butuh change firmware ESP32 juga (agar subscribe ke topik protected).
- **Status**: Diketahui, belum ada rencana fix (didesain untuk skripsi/internal).

### H2 — Firebase RTDB rules terbuka + API key tercommit
- **File**: `lib/firebase_options.dart` (API key), `README.md` (rules).
- **Dampak**: API key Firebase di Git → siapa saja bisa baca/tulis RTDB sesuai rules `"read": true, "write": true`. Data histori bisa diubah, relay history bisa dibikin-bikin.
- **Langkah perbaikan**:
  1. Regenerate API key di Firebase Console (Constraint dengan restriction).
  2. Atau tambahkan App Check + authentication (banyak sekali workload).
  3. Jangka pendek: ubah rules RTDB hanya bisa tulis dari service account, dan tambah validasi di firmware (karena firmware yang tulis).
- **Status**: Diketahui, belum ada rencana fix.

### H3 — TurbinData.fromJson crash pada tipe data salah
- **File**: `lib/models/turbin_data.dart` baris 58–66 (dan `DayaInfo.fromJson` baris 124–127).
- **Pemicu**: Firmware mengirim string alih-alih number di field number (misal `"tegangan": "12.5"` alih-alih `12.5`).
- **Dampak**: Crash `NoSuchMethodError: method not found: 'toDouble'` → `_parseDataMessage` catch, data tidak update di dashboard (tapi app tidak crash total karena catch).
- **Langkah perbaikan**:
  1. Tambah helper di `TurbinData`:
     ```dart
     static double _toDouble(dynamic v) => v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '') ?? 0;
     ```
  2. Ganti semua `(json['xxx'] ?? 0).toDouble()` jadi `TurbinData._toDouble(json['xxx'])`.
  3. Test: kirim payload MQTT dengan string, pastikan data tetap stabil (nol, bukan crash).
- **Status**: Belum diperbaiki.

### H4 — AUTO mode salah tampilkan relay state
- **File**: `lib/screens/dashboard_screen.dart` baris 232–236.
- **Pemicu**: User tekan tombol "AUTO" pada RelayCard.
- **Dampak**: `relayOn` diset `false` walaupun firmware sedang menjalankan jadwal (relay mungkin ON). UI menampilkan OFF padahal relay hidup. Data ESP berikutnya (≤2 detik) akan menimpa dengan benar, tapi user bisa bingung atau salah klik.
- **Langkah perbaikan**:
  1. Hapus `relayOn: false` dari `copyWith` saat AUTO. Cukup `relayMode: 'AUTO'`.
  2. `relayOn` mengikuti data ESP selanjutnya (firmware yang bertanggung jawab).
  3. Test: tekan AUTO → cek UI → tunggu 2 detik → pastikan status ikut ESP.
- **Status**: Belum diperbaiki.

---

## MEDIUM

### M1 — Topik MQTT hardcoded string tidak dipakai field
- **File**: `lib/services/mqtt_service.dart` baris 26, 91.
- **Dampak**: `_topicStatus` didefinisikan tapi di listener dan subscribe tetap pakai string literal `'turbin/status'`. Kalau topik berubah, edit mungkin terlewat.
- **Langkah perbaikan**: Ganti `'turbin/status'` dengan `_topicStatus` di baris 91 dan 98.
- **Status**: Rendah, tapi mudah diperbaiki.

### M2 — `_client.updates?.listen` gagal senyap kalau null
- **File**: `lib/services/mqtt_service.dart` baris 84.
- **Dampak**: Kalau `updates` null (edge case library), data MQTT tidak pernah diproses, tapi tidak ada log error. App tampil "Waiting for data".
- **Langkah perbaiki**: Tambah log kalau `_client.updates == null`, atau guard dengan `?? Stream.empty()`.
- **Status**: Rendah.

### M3 — Filter jadwal aktif sembunyikan slot firmware
- **File**: `lib/screens/history_jadwal_screen.dart` baris 77–81.
- **Dampak**: Slot `mulai='00:00'` otomatis di-filter keluar dari UI. Padahal firmware punya 10 slot (ada active/non-active). User bisa salah kira masih ada slot kosong, padahal semua 10 sudah terisi (hanya saja tidak aktif).
- **Langkah perbaiki**: Tampilkan juga slot non-aktif dengan UI berbeda (greyed), atau ganti counter jadi `${_totalSlot}/${$_kMaxSlot}$ dengan informasi aktif/nonaktif.
- **Status**: Rendah.

### M4 — RelayHistoryItem timestamp tipe rapuh
- **File**: `lib/models/turbin_data.dart` baris 201.
- **Dampak**: Kalau Firebase return `ts` sebagai `double` (bisa terjadi beberapa platform), assign ke `int` → `TypeError`.
- **Langkah perbaiki**: `int timestamp = (json['ts'] as num?)?.toInt() ?? (json['epoch'] as num?)?.toInt() ?? 0;`
- **Status**: Rendah.

### M5 — pruneRelayHistory non-atomic
- **File**: `lib/services/firebase_service.dart` baris 34–53.
- **Dampak**: Banyak app instance bisa baca snapshot sama, masing-masing putuskan hapus berbeda, tulis overlap. Akibatnya lebih banyak entry terhapus dari seharusnya.
- **Langkah perbaiki**: Transaksi RTDB (jika support), atau ambil keputusan hapus sekali lalu patch sekali (bukan per-instance).
- **Status**: Rendah.

---

## LOW

### L1 — 39× `withOpacity()` deprecated
- **File**: Semua widget file (dashboard_screen, history_jadwal_screen, app_header, battery_gauge, monitoring_chart, power_card, relay_card, wind_card).
- **Dampak**: Warning bukan error sekarang, tapi akan error di Flutter versi depan.
- **Langkah perbaiki**: Ganti `Color.withOpacity(x)` jadi `Color.withValues(alpha: x)`. Bisa pakai regex find-and-replace di IDE.
- **Status**: Rendah, teknisnya gampang tapi ribet.

### L2 — Test coverage hampir nol
- **File**: `test/widget_test.dart`.
- **Dampak**: Tidak ada uji unit untuk service/model/schedule logic. Bug baru tidak tertangkap otomatis.
- **Langkah perbaiki**: Mulai dengan test untuk `TurbinData.fromJson` (validasi tipe) dan helper `_toDouble`. Lalu test schedule logic.
- **Status**: Rendah.

### L3 — `print()` di production code (10×)
- **File**: `lib/services/mqtt_service.dart`.
- **Dampak**: Di Android, log bisa dibaca aplikasi lain. Untuk skripsi/internal tidak masalah.
- **Langkah perbaiki**: Ganti ke proper logging (misal `logger` package) saat mau produksi.
- **Status**: Rendah.

### L4 — `flutter_lints: ^3.0.0` deprecated
- **File**: `pubspec.yaml` baris 31.
- **Langkah perbaiki**: Update ke `flutter_lints: ^5.0.0` (atau `lints`) dan sesuaikan `analysis_options.yaml`.
- **Status**: Rendah.

### L5 — `firebase_options.dart` komentar "placeholder" tapi ada kunci asli
- **File**: `lib/firebase_options.dart` baris 1–17.
- **Dampak**: Menyesatkan developer baru (komentar bilang placeholder, tapi field lain benar).
- **Langkah perbaiki**: Hapus komentar placeholder, atau tambah catatan "kunci sudah diganti sesuai proyek".
- **Status**: Rendah.

---

## Urutan Prioritas Rekomendasi

1. **C2** — paling gampang, mencegah crash pindah tab. (~5 baris edit di dashboard_screen.dart).
2. **C3** — cukup hapus listener historiRelay di initState, cukup panggil pruneRelayHistory sekali saja. (~2 baris edit).
3. **H3** — bantu stabilitas parsing data firmware.
4. **H4** — perbaiki tampilan mode AUTO.
5. **C1** — sudah ada `_pesanSub?.cancel()` dan cek connection, tapi mungkin perlu verify subscribe tidak duplikat.
6. Lainnya kapan saja.

---

## Catatan Tambahan

- Firmware (`3_anemo_esp32-rtc_6_3ina219/`) menggunakan INA226 bacaan realtime (bukan dummy). Pastikan firmware versi yang sama dengan versi app.
- Broker MQTT `broker.emqx.io` publik — cocok untuk uji coba, tidak cocok untuk produksi.
- Semua bug di atas diasumsikan kondisi saat ini (2026-09-11), mungkin berubah setelah ada perbaikan.
