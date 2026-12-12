#include <WiFi.h>
#include <WiFiClientSecure.h>
#include <WiFiManager.h>
#include <PubSubClient.h>
#include <HTTPClient.h>
#include <Wire.h>
#include <INA219.h>
#include <RTClib.h>
#include <time.h>
#include <Preferences.h>
#include <ArduinoJson.h>
#include <esp_task_wdt.h>   // [ANTISIPASI] watchdog
#include <esp_system.h>     // [ANTISIPASI] penyebab reset
#include <SPI.h>
#include <TFT_eSPI.h>

TFT_eSPI tft = TFT_eSPI();

// ================= FIREBASE =================
const char* FIREBASE_HOST = "https://smart-turbin-default-rtdb.asia-southeast1.firebasedatabase.app/";

// ================= MQTT =================
const char* MQTT_SERVER = "broker.emqx.io";
const int   MQTT_PORT   = 1883;

// =====================================================================
// ID UNIK PER TURBIN ANGIN
// Program ini SAMA untuk semua ESP. Yang membedakan tiap turbin hanya ID-nya:
//   MQTT     : turbin/<ID>/data , turbin/<ID>/status , turbin/<ID>/relay/set , dst.
//   Firebase : devices/<ID>/telemetry/... , devices/<ID>/history/relay
//
// ID_MANUAL dikosongkan ("")  -> ID dibuat OTOMATIS dari chip ESP, contoh: turbin-A1B2C3
// ID_MANUAL diisi, mis. "turbin-1" -> ID selalu itu
// =====================================================================
#define ID_MANUAL "Project-1"

String idPerangkat;   // diisi di siapkanIdPerangkat()
String topikDasar;    // otomatis menjadi "turbin/<ID>/"
// [MEMORI 2/4] Topik dibuat SEKALI di siapkanIdPerangkat(), bukan disusun ulang tiap publish (mencegah memori terfragmentasi)
String topikData, topikStatus, topikRelaySet, topikJadwalSet;

// ================= ANEMOMETER RS485 (MODBUS RTU) =================
// Wiring modul RS485 auto-direction: TXD modul -> GPIO16, RXD modul -> GPIO17
#define RS485_RX_PIN   33
#define RS485_TX_PIN   32
#define RS485_BAUD     9600           // datasheet: 9600 8N1
#define REG_WIND_SPEED 0x002A         // datasheet: register kecepatan angin
// Alamat Modbus tiap sensor (bawaan pabrik semua = 2, harus diganti satu per satu)
#define ANEMO_ADDR1    0x02
#define ANEMO_ADDR2    0x03
#define ANEMO_ADDR3    0x04

const float alpha = 0.15;             // masih dipakai hitungRPM()

static uint16_t modbusCRC(const uint8_t *d, size_t n) {
  uint16_t crc = 0xFFFF;
  for (size_t i = 0; i < n; i++) {
    crc ^= d[i];
    for (int j = 0; j < 8; j++) crc = (crc & 1) ? (crc >> 1) ^ 0xA001 : (crc >> 1);
  }
  return crc;
}

// Kirim frame ke sensor, lalu kumpulkan SEMUA byte yang masuk sampai jalur diam 30 ms
// (jeda ini sekaligus memberi sensor waktu istirahat sebelum sensor berikutnya ditanya),
// atau sampai timeout. Cara ini sama dengan program tes yang terbukti membaca 3 sensor.
static size_t modbusKirimTerima(const uint8_t *req, size_t reqLen, uint8_t *buf, size_t bufLen,
                                uint32_t timeoutMs = 150) {
  while (Serial2.available()) Serial2.read();
  Serial2.write(req, reqLen);
  Serial2.flush();
  uint32_t t0 = millis(), lastRx = 0;
  size_t n = 0;
  while ((millis() - t0) < timeoutMs) {
    while (Serial2.available() && n < bufLen) { buf[n++] = Serial2.read(); lastRx = millis(); }
    if (n > 0 && (millis() - lastRx) > 30) break;   // jalur sudah diam
    delay(1);
  }
  return n;
}

// Baca kecepatan angin (m/s) dari satu sensor. false jika timeout/CRC salah.
static bool bacaAnginModbus(uint8_t addr, float &ms) {
  uint8_t req[8] = {addr, 0x03, (uint8_t)(REG_WIND_SPEED >> 8), (uint8_t)(REG_WIND_SPEED & 0xFF), 0x00, 0x01, 0, 0};
  uint16_t c = modbusCRC(req, 6);
  req[6] = c & 0xFF;
  req[7] = c >> 8;
  // Coba maksimal 2x. Balasan dicari DI DALAM data yang masuk (kebal terhadap byte sampah/echo di depan).
  for (uint8_t percobaan = 0; percobaan < 2; percobaan++) {
    uint8_t buf[40];
    size_t n = modbusKirimTerima(req, 8, buf, sizeof(buf));
    for (size_t i = 0; i + 7 <= n; i++) {
      if (buf[i] == addr && buf[i + 1] == 0x03 && buf[i + 2] == 0x02) {
        uint16_t rc = buf[i + 5] | (buf[i + 6] << 8);
        if (rc == modbusCRC(&buf[i], 5)) {
          ms = ((buf[i + 3] << 8) | buf[i + 4]) / 100.0f;   // 0..3000 = 0..30,00 m/s
          return true;
        }
      }
    }
    delay(20);
  }
  return false;
}

// Jika gagal baca: pakai nilai terakhir; setelah 5x gagal beruntun -> 0 dan peringatan.
static float anginTerakhir[3] = {0, 0, 0};
static uint8_t anginGagal[3]  = {0, 0, 0};
static float ambilAngin(uint8_t idx, uint8_t addr) {
  float v;
  if (bacaAnginModbus(addr, v)) {
    anginTerakhir[idx] = v;
    anginGagal[idx] = 0;
  } else {
    if (anginGagal[idx] < 255) anginGagal[idx]++;
    if (anginGagal[idx] >= 5) anginTerakhir[idx] = 0;
    Serial.printf("[ANEMO %u] gagal baca (addr %u, gagal beruntun: %u)\n", idx + 1, addr, anginGagal[idx]);
  }
  return anginTerakhir[idx];
}

// Nilai angin realtime terakhir (dipakai untuk publish JSON gabungan)
float anginS1 = 0, anginS2 = 0, anginS3 = 0;

// ================= PIN SENSOR ROTOR (KY-003 HALL EFFECT) =================
#define ROTOR_PIN 34

const float ROTOR_JUMLAH_MAGNET = 1.0;

volatile unsigned long pulseRotor = 0;
float filteredRotorRPM = 0;
float rotorRPM = 0; // nilai realtime terakhir (dipakai untuk publish JSON gabungan)

// ================= VARIABEL HISTORI ANGIN (5 MENIT) =================
float sum1 = 0, sum2 = 0, sum3 = 0;
float max1 = 0, max2 = 0, max3 = 0;
int readCountAngin = 0;

// ================= PIN RELAY =================
#define RELAY_PIN 25
#define RELAY_AKTIF_LOW false  

// ============== LCD ===============
#define WARNA_BG       0xEF5D 
#define WARNA_KARTU    TFT_WHITE 
#define WARNA_TEKS     TFT_BLACK 
#define WARNA_AKSEN    TFT_BLUE  
#define WARNA_HIJAU    0x05E0    
#define WARNA_MERAH    TFT_RED   
#define WARNA_KUNING   0xFC00    
#define WARNA_ABU      0x39E7    

int halamanAtas = 0;                 
const int JUMLAH_HALAMAN_ATAS = 2;
unsigned long lastGantiHalamanMillis = 0;
const unsigned long intervalGantiHalaman = 10000; 

unsigned long lastTftUpdate = 0;
const long intervalTft = 2000; 

const int Y_JAM = 10;
const int Y_LABEL_ANGIN = 36, Y_VAL_ANGIN = 48, Y_VAL_RPM = 66;
const int Y_LABEL_DAYA = 96,  Y_VAL_IN = 108,  Y_VAL_OUT = 126;
const int Y_LABEL_BAT = 156,  Y_VAL_BAT = 168;
const int Y_LABEL_RELAY = 198, Y_VAL_RELAY = 210, Y_VAL_KONEKSI = 232;

// ================= I2C / INA226 =================
#define I2C_SDA 21
#define I2C_SCL 22

#define INA_MASUK_ADDR  0x40   
#define INA_BATT_ADDR   0x44   
#define INA_KELUAR_ADDR 0x41   

const float INA_SHUNT_OHM  = 0.01;   
const float INA_MAX_AMPERE = 3.2;   


INA219 ina219Masuk(INA_MASUK_ADDR);
INA219 ina219Baterai(INA_BATT_ADDR);
INA219 ina219Keluar(INA_KELUAR_ADDR);


float teganganMasuk = 0, arusMasuk = 0, dayaMasuk = 0;
float teganganKeluar = 0, arusKeluar = 0, dayaKeluar = 0;

float arusBaterai = 0, dayaBaterai = 0;

// ================= BATERAI =================
float teganganBaterai = 0;
float persenBaterai = 0;  
String statusBaterai = "TIDAK DIKETAHUI";   
String kondisiBaterai = "IDLE";             
bool batteryProtect = false;      
bool overloadProtect = false;     

const float KAPASITAS_BATERAI_AH = 200.0;   

const float BATTERY_HARD_CUTOFF_V  = 11.50;  
const float BATTERY_HARD_RECOVER_V = 12.50;  

const unsigned long BATTERY_CUTOFF_DEBOUNCE_MS = 3000;
unsigned long waktuMulaiTeganganRendah = 0;
bool sedangDibawahCutoff = false;


// Satu skala saja = tegangan ISTIRAHAT (tanpa sumber pengisi, tanpa beban).
// CATATAN: 11.9 / 12.4 V adalah setengah dari angka owner sistem 24 V (23.8 / 24.8) -> GANTI dengan angka owner turbin!
const float BATT_V_KOSONG        = 11.3;  // 0%
const float BATT_V_PENUH         = 12.4;  // 100%
const float BATT_OFFSET_CHARGING = 0.5;   // V, pengisi "mengangkat" bacaan saat charging -> KALIBRASI di lapangan
const float BATT_R_INTERNAL      = 0.015; // ohm, koreksi tegangan akibat arus (perkiraan)
const float BATT_ARUS_AMBANG     = 0.5;
float vBateraiFilter = 0;
bool  vFilterSiap = false;

const float OVERLOAD_PROTECT_AMPERE = 5.0;  
const float OVERLOAD_RECOVER_AMPERE = 4.5;  

bool batProtectSentRelay = false;
bool overloadProtectSentRelay = false;
bool recoverySentRelay = false;  

// ================= RELAY: MODE, JADWAL (dengan TANGGAL), HISTORY =================
int relayMode = 0;
bool statusRelay = false;

struct JadwalRelay {
  uint16_t tahunMulai;
  uint8_t bulanMulai;
  uint8_t hariMulai;
  uint8_t jamMulai;
  uint8_t menitMulai;
  uint16_t tahunSelesai;
  uint8_t bulanSelesai;
  uint8_t hariSelesai;
  uint8_t jamSelesai;
  uint8_t menitSelesai;
  bool aktif;
};

#define JUMLAH_SLOT_JADWAL 10
JadwalRelay jadwal[JUMLAH_SLOT_JADWAL] = {
  {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, false},            
  {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, false},
  {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, false},
  {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, false},
  {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, false},
  {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, false},
  {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, false},
  {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, false},
  {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, false},
  {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, false}
};

// ================= RTC (DS3231) =================
RTC_DS3231 rtc;
bool rtcSiap = false;
const long WIB_OFFSET_SECONDS = 7 * 3600;

bool waktuSekarangJamMenit(int &jam, int &menit) {
  struct tm t;
  if (getLocalTime(&t, 100)) { 
    jam = t.tm_hour;
    menit = t.tm_min;
    return true;
  }
  if (rtcSiap) {
    DateTime now = rtc.now();
    jam = now.hour();
    menit = now.minute();
    return true;
  }
  return false; 
}

bool waktuSekarangLengkap(int &tahun, int &bulan, int &hari, int &jam, int &menit) {
  struct tm t;
  if (getLocalTime(&t, 100)) {
    tahun = t.tm_year + 1900;
    bulan = t.tm_mon + 1;
    hari = t.tm_mday;
    jam = t.tm_hour;
    menit = t.tm_min;
    return true;
  }
  if (rtcSiap) {
    DateTime now = rtc.now();
    tahun = now.year();
    bulan = now.month();
    hari = now.day();
    jam = now.hour();
    menit = now.minute();
    return true;
  }
  return false;
}

unsigned long epochUtcSekarang() {
  struct tm t;
  if (getLocalTime(&t, 100)) {
    time_t utc;
    time(&utc); 
    return (unsigned long)utc;
  }
  if (rtcSiap) {
    return (unsigned long)(rtc.now().unixtime() - WIB_OFFSET_SECONDS);
  }
  return 0; 
}

Preferences preferensi;

// ================= TIMER =================
unsigned long lastReadMillis = 0;
unsigned long lastFirebaseMillis = 0;
unsigned long lastPowerReadMillis = 0;
unsigned long lastJadwalCekMillis = 0;
int x = 0;
const long interval2s   = 2000;            
const long interval5m   = 5 * 60 * 1000;   
const long intervalJadwal = 5 * 1000;      

// ================= NETWORK CLIENT =================
WiFiClient espClient;
PubSubClient mqtt(espClient);
WiFiClientSecure secureClient;

// ================= INTERRUPT (ESP32 pakai IRAM_ATTR, bukan ICACHE_RAM_ATTR) =====
void IRAM_ATTR isrRotor() { pulseRotor++; }

// =====================================================================
// ===== DATA DUMMY BERGERAK (untuk komponen yang belum terpasang) =====
// MODE_DUMMY false -> semua dummy mati, program kembali memakai sensor asli.
// Tiap saklar di bawah bisa dimatikan SATU-SATU begitu komponennya terpasang
// (ganti true -> false, upload ulang). Data dummy saling konsisten:
// angin -> RPM rotor -> daya turbin -> arus pengisian -> tegangan & persen baterai.
// =====================================================================
#define MODE_DUMMY          true    // saklar utama
#define DUMMY_ANGIN         false    // 3 anemometer
#define DUMMY_ROTOR         false    // sensor rotor (RPM)
#define DUMMY_INA_MASUK     false    // INA219 turbin/masuk (0x40)
#define DUMMY_INA_BATERAI   false    // INA219 baterai (0x44)
#define DUMMY_INA_KELUAR    true    // INA219 beban (0x41)
#define DUMMY_PERCEPAT      1000.0f // baterai dummy terisi/terkuras 1000x lebih cepat supaya terlihat bergerak (1.0 = waktu nyata)

// ================= DEKLARASI FUNGSI
void dummyAngin(float &s1, float &s2, float &s3, float &rpm);
void dummyDaya();
void ina226SetupSensor();
void bacaSensorDaya();
void hitungStatusBaterai();
void cekProteksiBaterai();
void hitungPersenBaterai();
void tulisRelay(bool nyala);
void catatHistory(bool state, uint8_t mode);
void setRelay(bool nyala, uint8_t mode);
bool cekDalamJadwal(int tahunSekarang, int bulanSekarang, int hariSekarang, int jamSekarang, int menitSekarangArg);
void hapusJadwalKadaluarsa();
void cekJadwalRelay();
void simpanJadwal();
void muatJadwal();
void siapkanIdPerangkat();
void mqttCallback(char *topic, byte *payload, unsigned int length);
void reconnectMQTT();
float hitungRPM(unsigned long pulsa, float &filteredVal, float dt);
void pushToFirebase(const char* deviceId, float avgSpeed, float mGust);
void kirimHistoryKeFirebase(bool state, uint8_t mode, time_t waktu);
void publishDataGabungan();
void gambarLayoutStatis();
void gambarHalamanAtas(int halaman);
void updateHalamanAtas(int halaman);
void updateBaterauRelay();
void antrePush(const char* sensorId, float avg, float mx);        // [ANTISIPASI 9/9]
void antreHistory(bool state, uint8_t mode, unsigned long epoch); // [ANTISIPASI 9/9]
void firebaseTask(void *param);                                   // [ANTISIPASI 9/9]

void siapkanIdPerangkat() {
  String idManual = String(ID_MANUAL);
  idManual.trim();

  if (idManual.length() > 0) {
    idPerangkat = idManual;
  } else {
    preferensi.begin("sys", false);
    idPerangkat = preferensi.getString("devid", "");
    if (idPerangkat == "") {
      uint64_t mac = ESP.getEfuseMac();
      char buf[16];
      snprintf(buf, sizeof(buf), "turbin-%06X", (uint32_t)(mac >> 24) & 0xFFFFFF);
      idPerangkat = String(buf);
      preferensi.putString("devid", idPerangkat);
    }
    preferensi.end();
  }

  topikDasar = "turbin/" + idPerangkat + "/";
  topikData      = topikDasar + "data";            // [MEMORI 2/4]
  topikStatus    = topikDasar + "status";
  topikRelaySet  = topikDasar + "relay/set";
  topikJadwalSet = topikDasar + "relay/jadwal/set";
  Serial.println("=====================================");
  Serial.println("ID PERANGKAT : " + idPerangkat);
  Serial.println("TOPIK DASAR  : " + topikDasar);
  Serial.println("=====================================");
}

// =====================================================================
// [ANTISIPASI 0/8]  BLOK KETAHANAN SISTEM (BARU)
// Tujuan: ESP yang dipasang di lokasi bisa PULIH SENDIRI dari gangguan,
// dan meninggalkan jejak penyebab gangguan (bisa dilihat dari aplikasi).
// Semua angka di bawah boleh disesuaikan.
// =====================================================================
#define WDT_TIMEOUT_DETIK         60                    // program menggantung > 60 dtk -> restart otomatis
#define WIFI_RECONNECT_RINGAN_MS  5000UL                // putus: coba WiFi.reconnect() tiap 5 dtk
#define WIFI_RESET_STACK_MS       (3UL * 60UL * 1000UL) // putus > 3 menit: ulang WiFi dari awal (disconnect + begin)
#define RESTART_WIFI_OFFLINE_MS   (60UL * 60UL * 1000UL) // WiFi putus > 60 menit: restart ESP (langkah terakhir)
#define RESTART_MQTT_OFFLINE_MS   (60UL * 60UL * 1000UL) // WiFi ada tapi MQTT/internet gagal > 60 menit: restart ESP
#define HEAP_MINIMUM_BYTE         30000                 // memori bebas < ini (3 cek beruntun) -> restart. Cek nilai "Heap bebas saat boot" di Serial dulu!
#define NTP_ULANG_MS              (24UL * 60UL * 60UL * 1000UL) // sinkron jam RTC dari internet tiap 24 jam
#define WIFI_TANPA_SLEEP          true                  // true = WiFi tidak "tidur" (lebih stabil, sedikit lebih boros daya)

// ---- SAKLAR FITUR (karena belum sempat diuji di board) ----
// Kalau di lapangan ESP malah sering restart, matikan saklar yang dicurigai lalu upload ulang.
#define WATCHDOG_AKTIF            true    // restart otomatis kalau loop() menggantung
#define HEAP_RESTART_AKTIF        false   // false = memori hanya DILAPORKAN (sistem.heap), tidak memicu restart.
                                          // Ubah ke true setelah Anda tahu angka heap normal dari Serial/aplikasi.

String   alasanReset = "-";            // penyebab boot terakhir (ditampilkan di data -> sistem.reset)
bool     bootOtomatis = false;         // true = boot ini akibat restart pemulihan otomatis (JANGAN buka portal setelan)
uint32_t jumlahBoot = 0;               // total boot sejak firmware pertama dipasang
uint32_t jumlahPutusWifi = 0;          // berapa kali WiFi putus sejak boot
bool wifiPutus = false;
unsigned long wifiPutusMulai = 0, wifiRetryTerakhir = 0, wifiResetStackTerakhir = 0;
bool mqttPutus = false;
unsigned long mqttPutusMulai = 0;
bool ntpSudahSinkron = false;
unsigned long ntpTerakhirMs = 0;
int heapRendahBeruntun = 0;
unsigned long heapCekTerakhir = 0;

String namaAlasanReset(esp_reset_reason_t r) {
  switch (r) {
    case ESP_RST_POWERON:   return "listrik-nyala";
    case ESP_RST_SW:        return "software-restart";
    case ESP_RST_PANIC:     return "crash-program";
    case ESP_RST_INT_WDT:   return "watchdog-interrupt";
    case ESP_RST_TASK_WDT:  return "watchdog-program-menggantung";
    case ESP_RST_WDT:       return "watchdog-lain";
    case ESP_RST_BROWNOUT:  return "brownout-tegangan-drop";
    case ESP_RST_EXT:       return "tombol-reset";
    case ESP_RST_DEEPSLEEP: return "deepsleep";
    default:                return "tidak-diketahui";
  }
}

// Simpan alasan sebelum ESP restart sendiri, supaya terbaca di boot berikutnya.
void simpanAlasanRestart(const char* alasan) {
  preferensi.begin("sys", false);
  preferensi.putString("rstwhy", alasan);
  preferensi.end();
}

void restartAman(const char* alasan) {
  Serial.printf("RESTART OTOMATIS: %s\n", alasan);
  simpanAlasanRestart(alasan);
  delay(200);
  ESP.restart();
}

// [ANTISIPASI 2/8] Pemulihan WiFi/MQTT bertingkat (menggantikan WiFi.reconnect() tunggal di loop lama)
void pantauKoneksi() {
  unsigned long now = millis();

  if (WiFi.status() == WL_CONNECTED) {
    if (wifiPutus) {
      wifiPutus = false;
      Serial.println("WiFi tersambung kembali.");
    }
    if (mqtt.connected()) {
      mqttPutus = false;
    } else if (!mqttPutus) {
      mqttPutus = true;
      mqttPutusMulai = now;
    } else if (now - mqttPutusMulai >= RESTART_MQTT_OFFLINE_MS) {
      restartAman("mqtt-offline");
    }
    return;
  }

  // ---- WiFi putus ----
  mqttPutus = false;
  if (!wifiPutus) {
    wifiPutus = true;
    wifiPutusMulai = now;
    wifiRetryTerakhir = now;
    wifiResetStackTerakhir = now;
    jumlahPutusWifi++;
    Serial.println("WiFi terputus.");
  }
  unsigned long lama = now - wifiPutusMulai;

  if (lama >= RESTART_WIFI_OFFLINE_MS) {
    restartAman("wifi-offline");
  }
  if (lama >= WIFI_RESET_STACK_MS) {
    if (now - wifiResetStackTerakhir >= 60000UL) {   // ulang dari awal, maksimal 1x per menit
      wifiResetStackTerakhir = now;
      Serial.println("WiFi lama putus -> ulang koneksi dari awal.");
      WiFi.disconnect();
      delay(100);
      WiFi.begin();                                  // pakai WiFi yang tersimpan
    }
  } else if (now - wifiRetryTerakhir >= WIFI_RECONNECT_RINGAN_MS) {
    wifiRetryTerakhir = now;
    Serial.println("WiFi terputus, mencoba reconnect...");
    WiFi.reconnect();
  }
}

// [ANTISIPASI 3/8] Pantau memori; kalau terus menyusut (kebocoran/fragmentasi) -> restart terkontrol
void cekHeap() {
  unsigned long now = millis();
  if (now - heapCekTerakhir < 60000UL) return;
  heapCekTerakhir = now;
  if (!HEAP_RESTART_AKTIF) return;                   // saklar: mode laporan saja
  if (now < 600000UL) return;                        // abaikan 10 menit pertama
  if (ESP.getFreeHeap() < HEAP_MINIMUM_BYTE) {
    if (++heapRendahBeruntun >= 3) restartAman("heap-rendah");
  } else {
    heapRendahBeruntun = 0;
  }
}

// [ANTISIPASI 4/8] Sinkron jam RTC dari internet. Penting kalau ESP boot TANPA WiFi (jadwal bergantung jam).
void sinkronNtpJikaPerlu() {
  if (WiFi.status() != WL_CONNECTED || !rtcSiap) return;
  unsigned long now = millis();
  if (ntpSudahSinkron && now - ntpTerakhirMs < NTP_ULANG_MS) return;
  static unsigned long cobaTerakhir = 0;
  if (cobaTerakhir != 0 && now - cobaTerakhir < 5UL * 60UL * 1000UL) return;   // gagal -> coba lagi 5 menit kemudian
  cobaTerakhir = now;

  configTime(7 * 3600, 0, "pool.ntp.org", "time.nist.gov");
  struct tm t;
  if (getLocalTime(&t, 5000)) {
    rtc.adjust(DateTime(t.tm_year + 1900, t.tm_mon + 1, t.tm_mday, t.tm_hour, t.tm_min, t.tm_sec));
    ntpSudahSinkron = true;
    ntpTerakhirMs = now;
    Serial.println("RTC disinkronkan dari NTP.");
  }
}

// =====================================================================
// [ANTISIPASI 9/9]  FIREBASE DI LATAR BELAKANG (BARU)
// Dulu: pushToFirebase()/kirimHistoryKeFirebase() dipanggil langsung dari loop() -> kalau internet
// lambat/putus, SELURUH program (proteksi baterai, overload, jadwal relay, LCD) ikut berhenti menunggu.
// Sekarang: loop() hanya menaruh pesan ke antrean (instan), task terpisah yang mengirim ke Firebase.
// Catatan: antrean di RAM; kalau penuh atau ESP restart, pesan yang belum terkirim hilang.
// =====================================================================
struct FbMsg {
  uint8_t  jenis;     // 0 = rekap angin 5 menit, 1 = history relay
  char     id[12];    // contoh "ANEMO-001"
  float    avg, mx;   // jenis 0
  uint8_t  state;     // jenis 1: 1 = ON, 0 = OFF
  uint8_t  mode;      // jenis 1
  uint32_t epoch;     // jenis 1
};
QueueHandle_t fbQueue = NULL;

void antrePush(const char* sensorId, float avg, float mx) {
  if (fbQueue == NULL) return;
  FbMsg m;
  memset(&m, 0, sizeof(m));
  m.jenis = 0;
  strncpy(m.id, sensorId, sizeof(m.id) - 1);
  m.avg = avg;
  m.mx = mx;
  if (xQueueSend(fbQueue, &m, 0) != pdTRUE) Serial.println("Antrean Firebase penuh, rekap dibuang.");
}

void antreHistory(bool state, uint8_t mode, unsigned long epoch) {
  if (fbQueue == NULL) return;
  FbMsg m;
  memset(&m, 0, sizeof(m));
  m.jenis = 1;
  m.state = state ? 1 : 0;
  m.mode = mode;
  m.epoch = (uint32_t)epoch;
  if (xQueueSend(fbQueue, &m, 0) != pdTRUE) Serial.println("Antrean Firebase penuh, history dibuang.");
}

void firebaseTask(void *param) {
  FbMsg m;
  for (;;) {
    if (xQueueReceive(fbQueue, &m, portMAX_DELAY) == pdTRUE) {
      if (m.jenis == 0) pushToFirebase(m.id, m.avg, m.mx);
      else kirimHistoryKeFirebase(m.state != 0, m.mode, (time_t)m.epoch);
    }
  }
}

// =====================================================================
// ================================ SETUP ==============================
// =====================================================================
void setup() {
  Serial.begin(115200);

  // WAJIB dipanggil di awal setup (sebelum WiFi/MQTT dipakai)
  siapkanIdPerangkat();

  // [ANTISIPASI 5/8] Catat penyebab boot ini + hitung jumlah boot (dikirim di data -> sistem)
  {
    preferensi.begin("sys", false);
    jumlahBoot = preferensi.getUInt("boot", 0) + 1;
    preferensi.putUInt("boot", jumlahBoot);
    String alasanSw = preferensi.getString("rstwhy", "");
    preferensi.putString("rstwhy", "");              // dihapus agar tidak terbaca ulang di boot berikutnya
    preferensi.end();
    esp_reset_reason_t rr = esp_reset_reason();
    alasanReset = namaAlasanReset(rr);
    if (rr == ESP_RST_SW && alasanSw.length() > 0) alasanReset = "restart-otomatis:" + alasanSw;
    bootOtomatis = (rr == ESP_RST_SW && alasanSw.length() > 0);
    Serial.printf("Boot ke-%u, penyebab: %s\n", (unsigned)jumlahBoot, alasanReset.c_str());
  }

  // ---- Relay ----
  pinMode(RELAY_PIN, OUTPUT);
  tulisRelay(false);

  // ---- Anemometer (RS485 Modbus, 3 sensor di 1 jalur) ----
  Serial2.begin(RS485_BAUD, SERIAL_8N1, RS485_RX_PIN, RS485_TX_PIN);

  // ---- Sensor Rotor (KY-003) ----
  pinMode(ROTOR_PIN, INPUT_PULLUP);
  attachInterrupt(digitalPinToInterrupt(ROTOR_PIN), isrRotor, FALLING);

  // ---- I2C & INA226 ----
  Wire.begin(I2C_SDA, I2C_SCL);
  ina226SetupSensor();

 // ---- Setup LCD TFT ----
  tft.init();
  tft.setRotation(1);
  tft.fillScreen(WARNA_BG);
  gambarLayoutStatis();

  // ---- WiFi ----
  // [ANTISIPASI 1/8] WiFiManager TIDAK BOLEH menahan program selamanya.
  // Dulu: autoConnect() tanpa batas waktu -> kalau WiFi tidak ada saat boot (mis. router belum hidup),
  // ESP terjebak di hotspot setelan, loop() tidak pernah jalan (proteksi baterai & jadwal relay berhenti).
  // Sekarang: coba WiFi tersimpan maks 20 dtk, hotspot setelan hanya 3 menit, lalu lanjut OFFLINE.
  // (Untuk mengganti WiFi: restart ESP, hotspot SmartTurbin-<ID> terbuka selama 3 menit.)
  bool wifiAwalOk = false;
  if (bootOtomatis) {
    // Restart ini dipicu pemulihan otomatis -> JANGAN buka portal setelan (akan menahan program 3 menit).
    WiFi.mode(WIFI_STA);
    WiFi.begin();
    unsigned long t0 = millis();
    while (WiFi.status() != WL_CONNECTED && millis() - t0 < 15000UL) delay(200);
    wifiAwalOk = (WiFi.status() == WL_CONNECTED);
  } else {
    WiFiManager wifiManager;
    wifiManager.setConnectTimeout(20);
    wifiManager.setConfigPortalTimeout(180);
    wifiAwalOk = wifiManager.autoConnect(("SmartTurbin-" + idPerangkat).c_str());
  }
  if (!wifiAwalOk) {
    Serial.println("WiFi belum tersambung -> lanjut OFFLINE (proteksi & jadwal tetap jalan), WiFi dicoba terus.");
    WiFi.mode(WIFI_STA);
    WiFi.begin();                                    // coba terus dengan WiFi tersimpan, tidak memblokir
  } else {
    Serial.println("WiFi Terhubung!");
  }
  WiFi.setAutoReconnect(true);
  WiFi.persistent(true);
  if (WIFI_TANPA_SLEEP) WiFi.setSleep(false);        // modem-sleep sering memicu putus pada sebagian router

  // ---- RTC DS3231 ----
  if (!rtc.begin()) {
    Serial.println("ERROR: RTC DS3231 tidak terdeteksi! Cek wiring I2C (SDA/SCL) & alamat 0x68.");
    rtcSiap = false;
  } else {
    rtcSiap = true;
    if (rtc.lostPower()) {
      Serial.println("RTC kehilangan daya, set awal dari waktu kompilasi...");
      rtc.adjust(DateTime(F(__DATE__), F(__TIME__)));
    }
  }

  // ---- NTP: dipanggil sekali di sini untuk mengaktifkan klien SNTP
  if (WiFi.status() == WL_CONNECTED) {
    configTime(7 * 3600, 0, "pool.ntp.org", "time.nist.gov"); // WIB (UTC+7)
    struct tm waktuNtp;
    if (getLocalTime(&waktuNtp, 5000)) { // tunggu maks 5 detik
      if (rtcSiap) {
        rtc.adjust(DateTime(waktuNtp.tm_year + 1900, waktuNtp.tm_mon + 1, waktuNtp.tm_mday,
                             waktuNtp.tm_hour, waktuNtp.tm_min, waktuNtp.tm_sec));
        Serial.println("RTC berhasil disinkronkan dari NTP.");
        ntpSudahSinkron = true; ntpTerakhirMs = millis();   // [ANTISIPASI 4/8]
      }
    } else {
      Serial.println("NTP tidak tersedia, pakai waktu RTC yang tersimpan.");
    }
  }

  // ---- Firebase (skip verifikasi SSL, hemat resource) ----
  secureClient.setInsecure();

  // [ANTISIPASI 9/9] Antrean + task Firebase (pengiriman tidak lagi memblokir loop)
  fbQueue = xQueueCreate(12, sizeof(FbMsg));
  xTaskCreatePinnedToCore(firebaseTask, "FirebaseTask", 8192, NULL, 1, NULL, 0);

  // ---- MQTT ----
  mqtt.setBufferSize(2560);  
  mqtt.setServer(MQTT_SERVER, MQTT_PORT);
  mqtt.setCallback(mqttCallback);

  // ---- Muat konfigurasi relay tersimpan ----
  muatJadwal();

  // [ANTISIPASI 7/8] Watchdog: kalau loop() menggantung > WDT_TIMEOUT_DETIK, ESP restart sendiri.
  if (WATCHDOG_AKTIF) {
#if defined(ESP_ARDUINO_VERSION_MAJOR) && ESP_ARDUINO_VERSION_MAJOR >= 3
    esp_task_wdt_config_t wdtCfg;
    wdtCfg.timeout_ms = WDT_TIMEOUT_DETIK * 1000;
    wdtCfg.idle_core_mask = 0;
    wdtCfg.trigger_panic = true;
    if (esp_task_wdt_reconfigure(&wdtCfg) != ESP_OK) esp_task_wdt_init(&wdtCfg);
#else
    esp_task_wdt_init(WDT_TIMEOUT_DETIK, true);
#endif
    esp_task_wdt_add(NULL);                          // awasi task loop()
  }

  Serial.printf("Heap bebas saat boot: %u byte (batas restart: %d)\n", (unsigned)ESP.getFreeHeap(), HEAP_MINIMUM_BYTE);
}

// =====================================================================
// ================================ LOOP ================================
// =====================================================================
void loop() {
  if (WATCHDOG_AKTIF) esp_task_wdt_reset();   // [ANTISIPASI 7/8] tanda "program masih hidup"
  pantauKoneksi();               // [ANTISIPASI 2/8] pemulihan WiFi/MQTT bertingkat (pengganti blok reconnect lama)
  cekHeap();                     // [ANTISIPASI 3/8]
  sinkronNtpJikaPerlu();         // [ANTISIPASI 4/8]

  if (!mqtt.connected()) {
    reconnectMQTT();
  }
  if (mqtt.connected()) {
    mqtt.loop();
  }

  unsigned long currentMillis = millis();

  // ---------------------------------------------------------
  // LOGIKA 1: BACA ANEMOMETER + SENSOR DAYA & PUBLISH MQTT (2 detik)
  // ---------------------------------------------------------
  if (currentMillis - lastReadMillis >= interval2s) {
    float dt = (currentMillis - lastReadMillis) / 1000.0;
    lastReadMillis = currentMillis;

    noInterrupts();
    unsigned long pRotor = pulseRotor; pulseRotor = 0;
    interrupts();

    float s1 = ambilAngin(0, ANEMO_ADDR1);
    float s2 = ambilAngin(1, ANEMO_ADDR2);
    float s3 = ambilAngin(2, ANEMO_ADDR3);
    rotorRPM = hitungRPM(pRotor, filteredRotorRPM, dt);
    dummyAngin(s1, s2, s3, rotorRPM);   // [DUMMY] menimpa nilai sensor yang saklarnya aktif

    sum1 += s1; sum2 += s2; sum3 += s3;
    readCountAngin++;

    if (s1 > max1) max1 = s1;
    if (s2 > max2) max2 = s2;
    if (s3 > max3) max3 = s3;

    anginS1 = s1; anginS2 = s2; anginS3 = s3;

    Serial.printf("Angin -> S1: %.2f | S2: %.2f | S3: %.2f (m/s)\n", s1, s2, s3);
    Serial.printf("Rotor -> RPM: %.2f\n", rotorRPM);

    bacaSensorDaya();

    if (batteryProtect && !batProtectSentRelay) {
      batProtectSentRelay = true;
      setRelay(false, 3); 
    }
    if (overloadProtect && !overloadProtectSentRelay) {
      overloadProtectSentRelay = true;
      setRelay(false, 4); 
    }

    if (!batteryProtect && !overloadProtect && relayMode == 0) {
      if (!statusRelay && !recoverySentRelay) {
        recoverySentRelay = true;
        cekJadwalRelay(); 
      }
    } else {
      recoverySentRelay = false; 
    }

    publishDataGabungan();

    Serial.printf("Turbin -> V:%.2f I:%.3f P:%.2f | Baterai -> V:%.2f I:%.3f P:%.2f (%.1f%%, %s, %s) | Beban -> V:%.2f I:%.3f P:%.2f\n",
                  teganganMasuk, arusMasuk, dayaMasuk,
                  teganganBaterai, arusBaterai, dayaBaterai, persenBaterai, statusBaterai.c_str(), kondisiBaterai.c_str(),
                  teganganKeluar, arusKeluar, dayaKeluar);

    Serial.println("=== ISI JADWAL SETELAH MUAT DARI NVS ===");
    for (int i = 0; i < JUMLAH_SLOT_JADWAL; i++) {
      Serial.printf("Slot %d: aktif=%d | mulai=%04d-%02d-%02d %02d:%02d | selesai=%04d-%02d-%02d %02d:%02d\n",
        i, jadwal[i].aktif,
        jadwal[i].tahunMulai, jadwal[i].bulanMulai, jadwal[i].hariMulai, jadwal[i].jamMulai, jadwal[i].menitMulai,
        jadwal[i].tahunSelesai, jadwal[i].bulanSelesai, jadwal[i].hariSelesai, jadwal[i].jamSelesai, jadwal[i].menitSelesai);
    }
  }

  // ---------------------------------------------------------
  // LOGIKA 2: CLEANUP JADWAL KADALUARSA + CEK JADWAL RELAY (setiap 15 detik)
  // ---------------------------------------------------------
  if (currentMillis - lastJadwalCekMillis >= intervalJadwal) {
    lastJadwalCekMillis = currentMillis;
    hapusJadwalKadaluarsa(); // jalan terlepas dari mode relay
    cekJadwalRelay();        // hanya jalan kalau mode AUTO
  }

  // ---------------------------------------------------------
  // LOGIKA 3: REKAP & KIRIM KE FIREBASE (setiap 5 menit)
  // ---------------------------------------------------------
  if (currentMillis - lastFirebaseMillis >= interval5m) {
    lastFirebaseMillis = currentMillis;

    if (readCountAngin > 0) {
      float avg1 = sum1 / readCountAngin;
      float avg2 = sum2 / readCountAngin;
      float avg3 = sum3 / readCountAngin;

      Serial.println("\n=== MENGIRIM REKAP 5 MENIT KE FIREBASE ===");
      antrePush("ANEMO-001", avg1, max1);   // [ANTISIPASI 9/9] lewat antrean
      antrePush("ANEMO-002", avg2, max2);
      antrePush("ANEMO-003", avg3, max3);

      sum1 = 0; sum2 = 0; sum3 = 0;
      max1 = 0; max2 = 0; max3 = 0;
      readCountAngin = 0;
    }
  }

  // ---------------------------------------------------------
  // LOGIKA 4: UPDATE DATA LCD (tiap 2 detik) + GANTI HALAMAN ATAS (tiap 5 detik)
  // ---------------------------------------------------------
  if (currentMillis - lastTftUpdate >= intervalTft) {
    lastTftUpdate = currentMillis;
    updateHalamanAtas(halamanAtas);
    updateBaterauRelay();
  }
  if (currentMillis - lastGantiHalamanMillis >= intervalGantiHalaman) {
    lastGantiHalamanMillis = currentMillis;
    halamanAtas = (halamanAtas + 1) % JUMLAH_HALAMAN_ATAS;
    gambarHalamanAtas(halamanAtas);   
    updateHalamanAtas(halamanAtas);   
  }

 
}

// =====================================================================
// ===================== GENERATOR DATA DUMMY BERGERAK =================
// =====================================================================
static float dmAngin = 5.0f;        // kecepatan angin dasar (m/s)
static float dmRpm = 0.0f;
static float dmSoc = 0.55f;         // isi baterai dummy 0..1
static float dmIcharge = 0.0f;      // arus pengisian dari turbin (A)
static float dmPturbin = 0.0f, dmVturbin = 0.0f;
static float dmPbeban = 0.0f;
static unsigned long dmTerakhir = 0;

static float dmNoise(float amp) { return ((float)random(-1000, 1001) / 1000.0f) * amp; }

// Model angin: gelombang lambat (±3.5 m/s, periode 4 menit) + hembusan sedang + derau.
// Angin kadang turun di bawah cut-in (3 m/s) sehingga rotor berhenti dan baterai terkuras.
static void dmUpdateModel(float dt) {
  float t = millis() / 1000.0f;
  float target = 4.2f + 3.5f * sinf(t * 2.0f * PI / 240.0f) + 1.2f * sinf(t * 2.0f * PI / 23.0f) + dmNoise(0.6f);
  if (target < 0.3f) target = 0.3f;
  dmAngin += 0.35f * (target - dmAngin);

  // Rotor: berputar kalau angin >= 3 m/s, mengikuti angin dengan sedikit kelembaman
  float rpmTarget = (dmAngin >= 3.0f) ? dmAngin * 38.0f : 0.0f;
  dmRpm += 0.25f * (rpmTarget - dmRpm);
  if (dmRpm < 5.0f) dmRpm = 0.0f;

  // Turbin: daya ~ angin^3, dibatasi 100 W; tegangan naik mengikuti RPM
  dmPturbin = (dmAngin >= 3.0f) ? 0.12f * dmAngin * dmAngin * dmAngin : 0.0f;
  if (dmPturbin > 100.0f) dmPturbin = 100.0f;
  dmVturbin = (dmRpm > 0.0f) ? (6.0f + dmRpm * 0.04f + dmNoise(0.1f)) : 0.0f;
  if (dmVturbin > 28.0f) dmVturbin = 28.0f;

  // Beban: 12 W terus + tambahan 14 W selama 20 dtk tiap 70 dtk (tetap di bawah ambang overload 3 A)
  dmPbeban = 12.0f + (((unsigned long)t % 70UL) < 20UL ? 14.0f : 0.0f) + dmNoise(0.5f);
  if (dmPbeban < 0) dmPbeban = 0;
}

void dummyAngin(float &s1, float &s2, float &s3, float &rpm) {
  if (!MODE_DUMMY) return;
  unsigned long now = millis();
  float dt = (dmTerakhir == 0) ? 2.0f : (now - dmTerakhir) / 1000.0f;
  if (dt > 0.5f) { dmTerakhir = now; dmUpdateModel(dt); }   // model maju sekali per siklus pembacaan

  if (DUMMY_ANGIN) {
    s1 = dmAngin * 1.00f + dmNoise(0.15f);
    s2 = dmAngin * 0.96f + dmNoise(0.15f);
    s3 = dmAngin * 1.04f + dmNoise(0.15f);
    if (s1 < 0) s1 = 0; if (s2 < 0) s2 = 0; if (s3 < 0) s3 = 0;
  }
  if (DUMMY_ROTOR) {
    rpm = dmRpm + (dmRpm > 0 ? dmNoise(2.0f) : 0.0f);
    if (rpm < 0) rpm = 0;
  }
}

void dummyDaya() {
  if (!MODE_DUMMY) return;
  const float dt = 2.0f;   // dipanggil tiap 2 detik

  // Beban dari baterai (V rata-rata 12.3 V)
  float vRest = 11.9f + dmSoc * (12.4f - 11.9f);               // sama dengan skala di hitungPersenBaterai()
  float iBeban = dmPbeban / 12.3f;

  // Pengisian: daya turbin x efisiensi 0.92; makin penuh makin dikurangi (taper) seperti charge controller
  float taper = (dmSoc >= 0.97f) ? 0.1f : 1.0f;
  dmIcharge = (dmPturbin * 0.92f / 12.6f) * taper;
  float iBat = dmIcharge - iBeban;                              // + = charging, - = discharging

  // Integrasi isi baterai (dipercepat supaya terlihat bergerak)
  dmSoc += iBat * dt * DUMMY_PERCEPAT / (KAPASITAS_BATERAI_AH * 3600.0f);
  if (dmSoc > 1.0f) dmSoc = 1.0f;
  if (dmSoc < 0.0f) dmSoc = 0.0f;

  // Tegangan terminal: tegangan istirahat + efek pengisian + drop resistansi
  float vBat = vRest + (iBat > BATT_ARUS_AMBANG ? BATT_OFFSET_CHARGING : 0.0f) + iBat * BATT_R_INTERNAL + dmNoise(0.01f);

  if (DUMMY_INA_MASUK) {
    teganganMasuk = dmVturbin;
    dayaMasuk = dmPturbin;
    arusMasuk = (dmVturbin > 0.5f) ? dmPturbin / dmVturbin : 0.0f;
  }
  if (DUMMY_INA_BATERAI) {
    teganganBaterai = vBat;
    arusBaterai = iBat;
    dayaBaterai = vBat * iBat;
  }
  if (DUMMY_INA_KELUAR) {
    teganganKeluar = vBat;
    arusKeluar = iBeban;
    dayaKeluar = dmPbeban;
  }
}

// =====================================================================
// ============================ FUNGSI INA219 =========================
// =====================================================================

void ina226SetupSensor() {
  if (!ina219Masuk.begin()) {
    Serial.println("ERROR: INA219 TURBIN/MASUK (0x40) tidak terdeteksi! Cek wiring/alamat I2C.");
  }else{
    ina219Masuk.setMaxCurrentShunt(INA_MAX_AMPERE, INA_SHUNT_OHM);
    ina219Masuk.setBusADC(14);
    ina219Masuk.setShuntADC(14);
    Serial.println("INA TURBIN/MASUK BERHASIL CONNECT\n");
  }

  if (!ina219Baterai.begin()) {
    Serial.println("ERROR: INA219 BATERAI (0x44) tidak terdeteksi! Cek wiring/alamat I2C.");
  }else{
    ina219Baterai.setMaxCurrentShunt(INA_MAX_AMPERE, INA_SHUNT_OHM);
    ina219Baterai.setBusADC(14);
    ina219Baterai.setShuntADC(14);
    Serial.println("INA BATERAI BERHASIL CONNECT\n");
  }

  if (!ina219Keluar.begin()) {
    Serial.println("ERROR: INA219 KELUAR/BEBAN (0x41) tidak terdeteksi! Cek wiring/alamat I2C.");
  }else{
    ina219Keluar.setMaxCurrentShunt(INA_MAX_AMPERE, INA_SHUNT_OHM);
    ina219Keluar.setBusADC(14);
    ina219Keluar.setShuntADC(14);
    Serial.println("INA KELUAR/BEBAN BERHASIL CONNECT\n");
  }
}

void bacaSensorDaya() {
  // ---- Sisi TURBIN/MASUK (turbin -> MPPT) ----
  teganganMasuk = ina219Masuk.getBusVoltage();  
  arusMasuk     = ina219Masuk.getCurrent();      
  dayaMasuk     = ina219Masuk.getPower();       

  // ---- Sisi BATERAI (langsung di jalur baterai) ----
  teganganBaterai = ina219Baterai.getBusVoltage(); 
  arusBaterai     = ina219Baterai.getCurrent();    
  dayaBaterai     = ina219Baterai.getPower();      

  // ---- Sisi KELUAR/BEBAN (baterai -> beban) ----
  teganganKeluar = ina219Keluar.getBusVoltage();   
  arusKeluar     = ina219Keluar.getCurrent();      
  dayaKeluar     = ina219Keluar.getPower();

  dummyDaya();   // [DUMMY] menimpa nilai INA yang saklarnya aktif

  hitungStatusBaterai();

  // Proteksi overload (berdasarkan arus ke BEBAN)
  if (arusKeluar > OVERLOAD_PROTECT_AMPERE) {
    overloadProtect = true;
  } else if (arusKeluar < OVERLOAD_RECOVER_AMPERE) {
    overloadProtect = false;
    overloadProtectSentRelay = false;
  }
}


// =====================================================================
// ============================ FUNGSI BATERAI ========================
// =====================================================================
void hitungStatusBaterai() {
  cekProteksiBaterai();   
  hitungPersenBaterai();  
}

// =====================================================================
// ==================== PROTEKSI EMERGENCY (independen) ================
// =====================================================================

void cekProteksiBaterai() {
  if (teganganBaterai <= BATTERY_HARD_CUTOFF_V) {
    if (!sedangDibawahCutoff) {
      sedangDibawahCutoff = true;
      waktuMulaiTeganganRendah = millis();
    } else if (!batteryProtect && millis() - waktuMulaiTeganganRendah >= BATTERY_CUTOFF_DEBOUNCE_MS) {
      batteryProtect = true;
    }
  } else if (teganganBaterai >= BATTERY_HARD_RECOVER_V) {
    sedangDibawahCutoff = false;
    batteryProtect = false;
    batProtectSentRelay = false;
  } else {
    sedangDibawahCutoff = false;
  }
}

// =====================================================================
// ====== % BATERAI: 1 SKALA + KOREKSI CHARGING + FILTER (VOLTAGE) =====
// =====================================================================

void hitungPersenBaterai() {
  // arusBaterai: + = charging, - = discharging
  if (arusBaterai > BATT_ARUS_AMBANG)       kondisiBaterai = "CHARGING";
  else if (arusBaterai < -BATT_ARUS_AMBANG) kondisiBaterai = "DISCHARGING";
  else                                      kondisiBaterai = "IDLE";

  // perkiraan tegangan istirahat
  float vIstirahat = teganganBaterai - arusBaterai * BATT_R_INTERNAL;
  if (kondisiBaterai == "CHARGING") vIstirahat -= BATT_OFFSET_CHARGING;

  // filter (dipanggil tiap 2 detik -> konstanta waktu ±70 detik)
  if (!vFilterSiap) { vBateraiFilter = vIstirahat; vFilterSiap = true; }
  vBateraiFilter += 0.03f * (vIstirahat - vBateraiFilter);

  float persen = (vBateraiFilter - BATT_V_KOSONG) / (BATT_V_PENUH - BATT_V_KOSONG) * 100.0f;
  persenBaterai = constrain(persen, 0.0f, 100.0f);

  // status dengan hysteresis supaya tidak bolak-balik
  static String st = "BAIK";
  if (persenBaterai >= 90)                              st = "PENUH";
  else if (persenBaterai >= 50 && persenBaterai < 85)   st = "BAIK";
  else if (persenBaterai < 20)                          st = (persenBaterai < 10) ? "KRITIS" : "RENDAH";
  else if (persenBaterai >= 25 && persenBaterai < 50)   st = "RENDAH";
  statusBaterai = st;

  // sedang diisi: tidak ada alarm RENDAH/KRITIS
  if (kondisiBaterai == "CHARGING" && (statusBaterai == "RENDAH" || statusBaterai == "KRITIS"))
    statusBaterai = "BAIK";
}

// =====================================================================
// ============================ FUNGSI RELAY ==========================
// =====================================================================
void tulisRelay(bool nyala) {
  bool level = RELAY_AKTIF_LOW ? !nyala : nyala;
  digitalWrite(RELAY_PIN, level ? HIGH : LOW);
  statusRelay = nyala;
}

void catatHistory(bool state, uint8_t mode) {
  unsigned long epochUtc = epochUtcSekarang();
  antreHistory(state, mode, epochUtc);   // [ANTISIPASI 9/9] lewat antrean (tidak memblokir proteksi/relay)
}

void setRelay(bool nyala, uint8_t mode) {
  if (statusRelay != nyala) {
    tulisRelay(nyala);
    catatHistory(nyala, mode);
    Serial.printf("Relay -> %s (mode=%s)\n", nyala ? "ON" : "OFF", mode == 1 ? "MANUAL" : "AUTO");
    publishDataGabungan(); 
  }
}

bool cekDalamJadwal(int tahunSekarang, int bulanSekarang, int hariSekarang, int jamSekarang, int menitSekarangArg) {
  unsigned long menitSekarang = ((unsigned long)(tahunSekarang * 365 + bulanSekarang * 30 + hariSekarang)) * 1440 + jamSekarang * 60 + menitSekarangArg;
  for (int i = 0; i < JUMLAH_SLOT_JADWAL; i++) {
    if (!jadwal[i].aktif) continue;
    unsigned long mulai = ((unsigned long)(jadwal[i].tahunMulai * 365 + jadwal[i].bulanMulai * 30 + jadwal[i].hariMulai)) * 1440
                          + jadwal[i].jamMulai * 60 + jadwal[i].menitMulai;
    unsigned long selesai = ((unsigned long)(jadwal[i].tahunSelesai * 365 + jadwal[i].bulanSelesai * 30 + jadwal[i].hariSelesai)) * 1440
                           + jadwal[i].jamSelesai * 60 + jadwal[i].menitSelesai;
    if (mulai == selesai) continue; // slot kosong

    if (mulai < selesai) {
      if (menitSekarang >= mulai && menitSekarang < selesai) return true;
    } else {
      if (menitSekarang >= mulai || menitSekarang < selesai) return true;
    }
  }
  return false;
}

void hapusJadwalKadaluarsa() {
  int tahun, bulan, hari, jam, menit;
  if (!waktuSekarangLengkap(tahun, bulan, hari, jam, menit)) return;

  unsigned long menitSekarang = ((unsigned long)(tahun * 365 + bulan * 30 + hari)) * 1440 + jam * 60 + menit;
  bool adaPerubahan = false;

  for (int i = 0; i < JUMLAH_SLOT_JADWAL; i++) {
    if (!jadwal[i].aktif) continue;
    if (jadwal[i].tahunSelesai == 0) continue; 

    unsigned long selesai = ((unsigned long)(jadwal[i].tahunSelesai * 365 + jadwal[i].bulanSelesai * 30 + jadwal[i].hariSelesai)) * 1440
                           + jadwal[i].jamSelesai * 60 + jadwal[i].menitSelesai;

    if (menitSekarang > selesai) {
      Serial.printf("Jadwal slot %d sudah kadaluarsa, dihapus dari NVS.\n", i);
      jadwal[i].tahunMulai = 0; jadwal[i].bulanMulai = 0; jadwal[i].hariMulai = 0;
      jadwal[i].jamMulai = 0; jadwal[i].menitMulai = 0;
      jadwal[i].tahunSelesai = 0; jadwal[i].bulanSelesai = 0; jadwal[i].hariSelesai = 0;
      jadwal[i].jamSelesai = 0; jadwal[i].menitSelesai = 0;
      jadwal[i].aktif = false;
      adaPerubahan = true;
    }
  }

  if (adaPerubahan) {
    simpanJadwal(); 
    publishDataGabungan(); 
    Serial.println("Jadwal relay diperbarui (auto-cleanup jadwal kadaluarsa).");
  }
}

void cekJadwalRelay() {
  if (relayMode != 0) return; 
  if (batteryProtect || overloadProtect) return; 

  int tahun, bulan, hari, jam, menit;
  if (!waktuSekarangLengkap(tahun, bulan, hari, jam, menit)) {
    Serial.println("Waktu tidak tersedia (NTP gagal & RTC tidak terdeteksi), jadwal dilewati.");
    return;
  }

  bool harusNyala = cekDalamJadwal(tahun, bulan, hari, jam, menit);
  setRelay(harusNyala, 0);
}

// =====================================================================
// ==================== SIMPAN / MUAT JADWAL (NVS) ====================
// =====================================================================
void simpanJadwal() {
  preferensi.begin("relay-cfg", false);
  preferensi.putBytes("jadwal", jadwal, sizeof(jadwal));
  preferensi.putInt("mode", relayMode);
  preferensi.end();
}

void muatJadwal() {
  preferensi.begin("relay-cfg", true);
  if (preferensi.isKey("jadwal")) {
    preferensi.getBytes("jadwal", jadwal, sizeof(jadwal));
  }
  if (preferensi.isKey("mode")) {
    relayMode = preferensi.getInt("mode", 0);
  }
  preferensi.end();
}

// =====================================================================
// ============================ FUNGSI MQTT ============================
// =====================================================================

void mqttCallback(char *topic, byte *payload, unsigned int length) {
  String pesan;
  for (unsigned int i = 0; i < length; i++) pesan += (char)payload[i];
  pesan.trim();

  String t = String(topic);

  if (t == topikRelaySet) {
    pesan.toUpperCase();
    if (pesan == "ON") {
      relayMode = 1;
      setRelay(true, 1);
    } else if (pesan == "OFF") {
      relayMode = 2;
      setRelay(false, 1);
    } else if (pesan == "AUTO") {
      relayMode = 0;
      cekJadwalRelay();
    }
    simpanJadwal();
  }
  else if (t == topikJadwalSet) {
    static StaticJsonDocument<2048> doc;   // [MEMORI 4/4] 'static' agar tidak memakan stack (callback dipanggil dari mqtt.loop() di task loop)
    doc.clear();
    DeserializationError err = deserializeJson(doc, pesan);
    if (!err && doc.is<JsonArray>()) {
      JsonArray arr = doc.as<JsonArray>();

      for (int i = 0; i < JUMLAH_SLOT_JADWAL; i++) {
        jadwal[i].tahunMulai = 0; jadwal[i].bulanMulai = 0; jadwal[i].hariMulai = 0;
        jadwal[i].jamMulai = 0; jadwal[i].menitMulai = 0;
        jadwal[i].tahunSelesai = 0; jadwal[i].bulanSelesai = 0; jadwal[i].hariSelesai = 0;
        jadwal[i].jamSelesai = 0; jadwal[i].menitSelesai = 0;
        jadwal[i].aktif = false;
      }

      int idx = 0;
      for (JsonObject obj : arr) {
        if (idx >= JUMLAH_SLOT_JADWAL) break;
        String mulai = obj["mulai"].as<String>();
        String selesai = obj["selesai"].as<String>();

        if (mulai.length() >= 16 && mulai.indexOf('-') >= 0) {
          jadwal[idx].tahunMulai  = mulai.substring(0, 4).toInt();
          jadwal[idx].bulanMulai  = mulai.substring(5, 7).toInt();
          jadwal[idx].hariMulai   = mulai.substring(8, 10).toInt();
          jadwal[idx].jamMulai    = mulai.substring(11, 13).toInt();
          jadwal[idx].menitMulai  = mulai.substring(14, 16).toInt();
        } else {
          jadwal[idx].tahunMulai = 0; jadwal[idx].bulanMulai = 0; jadwal[idx].hariMulai = 0;
          jadwal[idx].jamMulai   = mulai.substring(0, 2).toInt();
          jadwal[idx].menitMulai = mulai.substring(3, 5).toInt();
        }
        if (selesai.length() >= 16 && selesai.indexOf('-') >= 0) {
          jadwal[idx].tahunSelesai  = selesai.substring(0, 4).toInt();
          jadwal[idx].bulanSelesai  = selesai.substring(5, 7).toInt();
          jadwal[idx].hariSelesai   = selesai.substring(8, 10).toInt();
          jadwal[idx].jamSelesai    = selesai.substring(11, 13).toInt();
          jadwal[idx].menitSelesai  = selesai.substring(14, 16).toInt();
        } else {
          jadwal[idx].tahunSelesai = 0; jadwal[idx].bulanSelesai = 0; jadwal[idx].hariSelesai = 0;
          jadwal[idx].jamSelesai   = selesai.substring(0, 2).toInt();
          jadwal[idx].menitSelesai = selesai.substring(3, 5).toInt();
        }
        jadwal[idx].aktif = obj["aktif"] | true;
        idx++;
      }
      simpanJadwal();
      cekJadwalRelay();
      Serial.println("Jadwal relay diperbarui.");
    } else {
      Serial.println("Format JSON jadwal tidak valid.");
    }
  }
}

void reconnectMQTT() {
  static unsigned long lastMqttRetry = 0;
  if (millis() - lastMqttRetry < 5000) return;
  lastMqttRetry = millis();

  if (WiFi.status() != WL_CONNECTED) return;

  Serial.print("Mencoba koneksi MQTT...");
  String clientId = "TURBIN-ESP32-" + WiFi.macAddress();
  clientId.replace(":", "");

  const char* willTopic = topikStatus.c_str();   // [MEMORI 2/4] topik di-cache
  const char* willPayload = "offline";
  bool willRetain = true;
  int willQos = 1;

  if (mqtt.connect(clientId.c_str(), NULL, NULL, willTopic, willQos, willRetain, willPayload)) {
    Serial.println("Terhubung!");
    mqtt.publish(willTopic, "online", true);
    mqtt.subscribe(topikRelaySet.c_str());
    mqtt.subscribe(topikJadwalSet.c_str());
    publishDataGabungan();
  } else {
    Serial.print("Gagal, rc=");
    Serial.println(mqtt.state());
  }
}

// =====================================================================
// ========================= FUNGSI KALKULASI ANGIN ====================
// =====================================================================
float hitungRPM(unsigned long pulsa, float &filteredVal, float dt) {
  float rpmRaw = 0;
  if (pulsa > 0 && dt > 0) {
    float putaran = pulsa / ROTOR_JUMLAH_MAGNET; // jumlah putaran penuh dalam dt
    rpmRaw = (putaran / dt) * 60.0;
  }

  if (pulsa == 0) {
    filteredVal = 0;
  } else {
    filteredVal = alpha * rpmRaw + (1.0 - alpha) * filteredVal;
  }
  return filteredVal;
}

// =====================================================================
// ============================ FIREBASE (REST) ========================
// =====================================================================
void pushToFirebase(const char* sensorId, float avgSpeed, float mGust) {
  if (WiFi.status() != WL_CONNECTED) return;
  HTTPClient http;
  String url = String(FIREBASE_HOST) + "devices/" + idPerangkat + "/telemetry/" + String(sensorId) + ".json";

  http.begin(secureClient, url);
  http.addHeader("Content-Type", "application/json");

  String payload = "{\"avg\":" + String(avgSpeed, 2) +
                    ",\"max\":" + String(mGust, 2) +
                    ",\"ts\":{\".sv\":\"timestamp\"}}";

  int httpResponseCode = http.POST(payload);
  if (httpResponseCode > 0) {
    Serial.printf("Firebase Sukses [%s]: %d\n", sensorId, httpResponseCode);
  } else {
    Serial.printf("Firebase Gagal [%s]: %s\n", sensorId, http.errorToString(httpResponseCode).c_str());
  }
  http.end();
}

void kirimHistoryKeFirebase(bool state, uint8_t mode, time_t waktu) {
  if (WiFi.status() != WL_CONNECTED) {
    Serial.printf("WARNING: WiFi down, history %s tidak terkirim!\n", state ? "ON" : "OFF");
    return;
  }
  HTTPClient http;
  String url = String(FIREBASE_HOST) + "devices/" + idPerangkat + "/history/relay.json";

  http.begin(secureClient, url);
  http.addHeader("Content-Type", "application/json");

  String modeStr;
  if (mode == 1) modeStr = "MANUAL";
  else if (mode == 3) modeStr = "BATTERY_PROTECT";
  else if (mode == 4) modeStr = "OVERLOAD";
  else modeStr = "AUTO"; // 0 = AUTO, 2 = MANUAL_OFF (tetap dulu)

  String payload = "{\"aksi\":\"" + String(state ? "ON" : "OFF") + "\"" +
                    ",\"mode\":\"" + modeStr + "\"" +
                    ",\"epoch\":" + String((unsigned long)waktu) +
                    ",\"ts\":{\".sv\":\"timestamp\"}}";

  // Retry 3x kalau gagal
  int httpResponseCode = -1;
  for (int retry = 0; retry < 3 && httpResponseCode <= 0; retry++) {
    if (retry > 0) delay(200);
    httpResponseCode = http.POST(payload);
  }
  if (httpResponseCode > 0) {
    Serial.printf("History %s -> Firebase OK\n", state ? "ON" : "OFF");
  } else {
    Serial.printf("Firebase Gagal (history): %s\n", http.errorToString(httpResponseCode).c_str());
  }
  http.end();
}

// =====================================================================
// ================= MQTT: DATA GABUNGAN (turbin/<ID>/data) =============
// =====================================================================

void publishDataGabungan() {
  if (!mqtt.connected()) return;   // [MEMORI 3/4] jangan susun JSON kalau MQTT tidak tersambung (hemat CPU, tanpa spam WARNING)
  // [MEMORI 1/4] Dokumen JSON + buffer dulu ada di STACK (2560 + 2560 byte; dipanggil juga dari dalam mqttCallback
  // yang punya dokumen 2048 byte -> total mendekati batas stack 8 KB -> rawan crash). Sekarang 'static'.
  // Aman karena fungsi ini hanya dipanggil dari task loop().
  static StaticJsonDocument<2560> doc;
  doc.clear();

  JsonObject angin = doc.createNestedObject("angin");
  angin["s1"] = anginS1;
  angin["s2"] = anginS2;
  angin["s3"] = anginS3;

  JsonObject rotor = doc.createNestedObject("rotor");
  rotor["rpm"] = rotorRPM;

  JsonObject daya = doc.createNestedObject("daya");
  JsonObject masuk = daya.createNestedObject("masuk");
  masuk["v"] = teganganMasuk;
  masuk["i"] = arusMasuk;
  masuk["p"] = dayaMasuk;
  JsonObject keluar = daya.createNestedObject("keluar");
  keluar["v"] = teganganKeluar;
  keluar["i"] = arusKeluar;
  keluar["p"] = dayaKeluar;

  JsonObject baterai = doc.createNestedObject("baterai");
  baterai["v"] = teganganBaterai;
  baterai["i"] = arusBaterai;        
  baterai["p"] = dayaBaterai;
  baterai["persen"] = persenBaterai;
  baterai["status"] = statusBaterai;     
  baterai["kondisi"] = kondisiBaterai;   
  baterai["kapasitasAh"] = KAPASITAS_BATERAI_AH;
  baterai["protect"] = batteryProtect;
  baterai["overload"] = overloadProtect;

  JsonObject relay = doc.createNestedObject("relay");
  relay["status"] = statusRelay ? "ON" : "OFF";
  relay["mode"] = relayMode == 0 ? "AUTO" : (relayMode == 1 ? "MANUAL_ON" : "MANUAL_OFF");

  JsonArray jadwalArr = doc.createNestedArray("jadwal");
  for (int i = 0; i < JUMLAH_SLOT_JADWAL; i++) {
    JsonObject slot = jadwalArr.createNestedObject();
    if (jadwal[i].tahunMulai > 0) {
      char mulaiBuf[20], selesaiBuf[20];
      snprintf(mulaiBuf, sizeof(mulaiBuf), "%04d-%02d-%02d %02d:%02d",
               jadwal[i].tahunMulai, jadwal[i].bulanMulai, jadwal[i].hariMulai,
               jadwal[i].jamMulai, jadwal[i].menitMulai);
      snprintf(selesaiBuf, sizeof(selesaiBuf), "%04d-%02d-%02d %02d:%02d",
               jadwal[i].tahunSelesai, jadwal[i].bulanSelesai, jadwal[i].hariSelesai,
               jadwal[i].jamSelesai, jadwal[i].menitSelesai);
      slot["mulai"] = mulaiBuf;
      slot["selesai"] = selesaiBuf;
    } else {
      // Backward compat: tanpa tanggal
      char mulaiBuf[6], selesaiBuf[6];
      snprintf(mulaiBuf, sizeof(mulaiBuf), "%02d:%02d", jadwal[i].jamMulai, jadwal[i].menitMulai);
      snprintf(selesaiBuf, sizeof(selesaiBuf), "%02d:%02d", jadwal[i].jamSelesai, jadwal[i].menitSelesai);
      slot["mulai"] = mulaiBuf;
      slot["selesai"] = selesaiBuf;
    }
    slot["aktif"] = jadwal[i].aktif;
  }

  // [ANTISIPASI 6/8] Diagnostik sistem -> tampil di aplikasi, untuk mencari penyebab gangguan tanpa ke lokasi
  JsonObject sistem = doc.createNestedObject("sistem");
  sistem["id"] = idPerangkat;
  sistem["reset"] = alasanReset;                     // penyebab boot terakhir (brownout / watchdog / listrik-nyala / restart-otomatis:...)
  sistem["boot"] = jumlahBoot;                       // total boot (naik terus = ESP sering restart)
  sistem["uptime"] = (uint32_t)(millis() / 1000);    // detik sejak boot terakhir
  sistem["heap"] = ESP.getFreeHeap();                // memori bebas saat ini
  sistem["heapMin"] = ESP.getMinFreeHeap();          // memori bebas terendah sejak boot
  sistem["rssi"] = WiFi.RSSI();                      // kekuatan sinyal WiFi (dBm); < -80 rawan putus
  sistem["putusWifi"] = jumlahPutusWifi;             // berapa kali WiFi putus sejak boot
  sistem["dummy"] = (bool)MODE_DUMMY;                // true = sebagian data masih dummy (bukan sensor asli)

  static char buf[2560];
  size_t len = serializeJson(doc, buf, sizeof(buf));

  if (len >= sizeof(buf)) {
    Serial.println("ERROR: JSON payload melebihi buf size, data korup!");
    return;
  }
  if (!mqtt.publish(topikData.c_str(), (const uint8_t*)buf, len, true)) { // retained
    Serial.println("WARNING: publish data gagal (cek MQTT buffer size / koneksi).");
  }
}

// =====================================================================
// ========================= FUNGSI LAYAR TFT UI =======================
// =====================================================================

void gambarLayoutStatis() {
  tft.fillScreen(WARNA_BG);

  // --- Gambar Card untuk Baterai & Relay ---
  tft.fillRoundRect(5, 150, 310, 85, 8, WARNA_KARTU);

  // Label Judul Zona Bawah
  tft.setTextFont(2);
  tft.setTextColor(WARNA_AKSEN, WARNA_KARTU);
  tft.drawString("STATUS BATERAI", 15, 155, 2);
  tft.drawString("KONTROL RELAY", 205, 155, 2);

  // Gambar Outline Ikon Baterai
  tft.drawRoundRect(15, 180, 60, 30, 4, WARNA_TEKS);
  tft.fillRoundRect(75, 188, 5, 14, 2, WARNA_TEKS); 

  // Panggil gambar card atas pertama kali
  gambarHalamanAtas(halamanAtas);
}


void gambarHalamanAtas(int halaman) {
  // Bersihkan HANYA zona atas
  tft.fillRect(0, 0, 320, 145, WARNA_BG); 
  
  // Gambar Card untuk zona atas
  tft.fillRoundRect(5, 5, 310, 140, 8, WARNA_KARTU);

  tft.setTextFont(4);
  tft.setTextColor(WARNA_AKSEN, WARNA_KARTU);

  if (halaman == 0) {
    // --- Header Halaman 0: DAYA ---
    tft.drawCentreString("MONITORING DAYA", 160, 12, 4);
    tft.drawFastHLine(20, 38, 280, WARNA_AKSEN); // Garis bawah judul

    // Label Kolom Daya
    tft.setTextFont(2);
    tft.setTextColor(WARNA_ABU, WARNA_KARTU);
    tft.drawCentreString("DAYA MASUK (IN)", 85, 45, 2);
    tft.drawCentreString("DAYA KELUAR (OUT)", 235, 45, 2);

    // Garis pemisah tengah vertikal
    tft.drawFastVLine(160, 45, 90, WARNA_AKSEN);

  } else {
    // --- Header Halaman 1: ANGIN ---
    tft.drawCentreString("ANGIN & ROTOR", 160, 12, 4);
    tft.drawFastHLine(20, 38, 280, WARNA_AKSEN);

    // Label Kolom Angin
    tft.setTextFont(2);
    tft.setTextColor(WARNA_ABU, WARNA_KARTU);
    tft.drawString("Sensor 1:", 20, 50, 2);
    tft.drawString("Sensor 2:", 170, 50, 2);
    tft.drawString("Sensor 3:", 20, 95, 2);
    tft.drawString("Rotor RPM:", 170, 95, 2);
  }
}

void updateHalamanAtas(int halaman) {
  char buf[32];

  if (halaman == 0) {
    // ---- DATA DAYA  ----
    tft.setTextColor(WARNA_TEKS, WARNA_KARTU);
    tft.setTextFont(4);

    // Sisi Masuk
    snprintf(buf, sizeof(buf), "%5.1f V", teganganMasuk);
    tft.drawCentreString(buf, 85, 65, 4);
    snprintf(buf, sizeof(buf), "%5.2f A", arusMasuk);
    tft.drawCentreString(buf, 85, 90, 4);
    snprintf(buf, sizeof(buf), "%5.1f W", dayaMasuk);
    tft.drawCentreString(buf, 85, 115, 4);

    // Sisi Keluar
    snprintf(buf, sizeof(buf), "%5.1f V", teganganKeluar);
    tft.drawCentreString(buf, 235, 65, 4);
    snprintf(buf, sizeof(buf), "%5.2f A", arusKeluar);
    tft.drawCentreString(buf, 235, 90, 4);
    snprintf(buf, sizeof(buf), "%5.1f W", dayaKeluar);
    tft.drawCentreString(buf, 235, 115, 4);

  } else {
    // ---- DATA ANGIN & ROTOR (4 Kuadran) ----
    tft.setTextColor(WARNA_TEKS, WARNA_KARTU);
    tft.setTextFont(4);

    snprintf(buf, sizeof(buf), "%4.2f m/s", anginS1);
    tft.drawString(buf, 20, 65, 4);

    snprintf(buf, sizeof(buf), "%4.2f m/s", anginS2);
    tft.drawString(buf, 170, 65, 4);

    snprintf(buf, sizeof(buf), "%4.2f m/s", anginS3);
    tft.drawString(buf, 20, 110, 4);

    tft.setTextColor(WARNA_KUNING, WARNA_KARTU);
    snprintf(buf, sizeof(buf), "%4.0f RPM", rotorRPM);
    tft.drawString(buf, 170, 110, 4);
  }
}


void updateBaterauRelay() {
  char buf[32];

  uint16_t warnaBat = WARNA_HIJAU;
  if (persenBaterai <= 20) warnaBat = WARNA_MERAH;
  else if (persenBaterai <= 50) warnaBat = WARNA_KUNING;

  // --- 1. Indikator Visual Baterai  ---
  int fillWidth = (persenBaterai / 100.0) * 56; 
  if (fillWidth < 0) fillWidth = 0;
  if (fillWidth > 56) fillWidth = 56;
  
  tft.fillRoundRect(17, 182, fillWidth, 26, 2, warnaBat);
  
  if (fillWidth < 56) {
    tft.fillRect(17 + fillWidth, 182, 56 - fillWidth, 26, WARNA_KARTU);
  }

  // --- 2. Teks Persentase & Tegangan Baterai ---
  tft.setTextFont(4);
  tft.setTextColor(warnaBat, WARNA_KARTU);
  snprintf(buf, sizeof(buf), "%3d%%", (int)persenBaterai);
  tft.drawString(buf, 85, 185, 4);

  tft.setTextFont(2);
  tft.setTextColor(WARNA_TEKS, WARNA_KARTU);
  snprintf(buf, sizeof(buf), "%4.1fV %+4.1fA", teganganBaterai, arusBaterai);
  tft.drawString(buf, 200, 185, 2);

  // Status + kondisi teks baterai 
  tft.setTextColor(warnaBat, WARNA_KARTU);
  snprintf(buf, sizeof(buf), "%s (%s)", statusBaterai.c_str(), kondisiBaterai.c_str());
  char bufPad[24];
  snprintf(bufPad, sizeof(bufPad), "%-20s", buf);
  tft.drawString(bufPad, 85, 210, 2);

  // --- 3. Badge Modern Relay ---
  uint16_t warnaRelay = statusRelay ? WARNA_HIJAU : WARNA_MERAH;
  const char* teksRelay = statusRelay ? "ON" : "OFF";
  
  // Kotak Badge
  tft.fillRoundRect(205, 175, 95, 45, 8, warnaRelay);
  tft.setTextColor(TFT_BLACK, warnaRelay); 
  tft.drawCentreString(teksRelay, 252, 187, 4);
}