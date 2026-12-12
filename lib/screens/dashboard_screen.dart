import 'dart:async';

import 'package:flutter/material.dart';

import '../models/turbin_data.dart';
import '../services/mqtt_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_header.dart';
import '../widgets/battery_gauge.dart';
import '../widgets/monitoring_chart.dart';
import '../widgets/power_card.dart';
import '../widgets/relay_card.dart';
import '../widgets/rotor_card.dart';
import '../widgets/wind_card.dart';
import 'history_jadwal_screen.dart';

class DashboardScreen extends StatefulWidget {
  final bool isDark;
  final VoidCallback onToggleTheme;

  const DashboardScreen({
    super.key,
    required this.isDark,
    required this.onToggleTheme,
  });

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  final MqttService _mqtt = MqttService();

  TurbinData _data = TurbinData.kosong();
  bool _espOnline = false;
  bool _mqttConnected = false;
  int _tabIndex = 0;

  // ESP publish turbin/data tiap 2s. Kalau gak ada data 6 detik → anggap
  // offline. Jauh lebih cepat dari LWT (keepalive broker ~15s+).
  Timer? _espOfflineTimer;
  static const Duration _espTimeout = Duration(seconds: 6);

  MetrikGrafik _metrik = MetrikGrafik.teganganMasuk;
  static const int _maxBufferPoint = 30; // 30 poin x 2s = 1 menit terakhir tiap metrik

  /// Buffer terpisah per metrik → pindah antar grafik nggak reset riwayat
  /// masing-masing. Prefill 0 biar sumbu X tetap tampil rentang 0–1 menit,
  /// bukan tumbuh pelan dari 1 titik. ESP mati → garis rata 0.
  final Map<MetrikGrafik, List<double>> _bufferGrafik = {};
  List<double> _bufferUntuk(MetrikGrafik m) => _bufferGrafik.putIfAbsent(
      m, () => List<double>.filled(_maxBufferPoint, 0, growable: true));

  // Proteksi baterai rendah
  bool get _batteryProtect => _data.batteryProtect;
  // Proteksi overload
  bool get _overloadProtect => _data.overloadProtect;
  bool _alertShown = false;

  // Sentinel: cegah setRelay('OFF') berulang saat proteksi aktif
  bool _protectRelaySent = false;

  /// Perintah relay yg dikirim tapi belum dikonfirmasi ESP.
  /// null = tidak ada pending. Cegah data MQTT stale timpa balik.
  /// Simpan expected relayOn + relayMode biar konfirmasi akurat.
  ({bool on, String mode})? _pendingRelay;

  /// Flag: jadwal baru dikirim via MQTT, tunggu konfirmasi ESP.
  bool _pendingJadwal = false;

  @override
  void initState() {
    super.initState();
    _mqtt.mqttStatusStream.listen((status) {
      if (mounted) setState(() => _mqttConnected = status);
    });
    _mqtt.espStatusStream.listen((status) {
      if (mounted) setState(() => _espOnline = status);
    });
    _mqtt.dataStream.listen(_onData);
    _mqtt.connect();
  }

  void _onData(TurbinData data) {
    if (!mounted) return;
    // Ada data MQTT → ESP hidup. Reset timeout offline.
    _espOfflineTimer?.cancel();
    _espOfflineTimer = Timer(_espTimeout, () {
      if (mounted) setState(() => _espOnline = false);
    });
    setState(() {
      _espOnline = true;
      // Proteksi: baterai rendah → kirim OFF ke ESP + alert
      if (data.batteryProtect && !_protectRelaySent) {
        _protectRelaySent = true;
        if (data.relayOn) _mqtt.setRelay('OFF');
      }
      // Proteksi: overload → kirim OFF ke ESP + alert
      if (data.overloadProtect && !_protectRelaySent) {
        _protectRelaySent = true;
        if (data.relayOn) _mqtt.setRelay('OFF');
      }
      // Reset sentinel saat proteksi pulih
      if (!data.batteryProtect && !data.overloadProtect) {
        _protectRelaySent = false;
      }

      if (_pendingRelay != null || _pendingJadwal) {
        bool relayConfirmed = false;
        if (_pendingRelay != null) {
          final match = _pendingRelay!.mode == 'AUTO'
              ? data.relayMode == 'AUTO'
              : data.relayOn == _pendingRelay!.on &&
                  data.relayMode == _pendingRelay!.mode;
          if (match) {
            _pendingRelay = null;
            relayConfirmed = true;
          }
        }
        if (_pendingJadwal) {
          // FIXED: Terima jadwal apapun dari ESP, termasuk array kosong
          _pendingJadwal = false;
          _data = data;
          return;
        }

        if (relayConfirmed) {
          // Relay confirmed by ESP — langsung pake data ESP biar ga bounce
          _data = data;
        } else {
          _data = _data.copyWith(
            dayaMasuk: data.dayaMasuk,
            dayaKeluar: data.dayaKeluar,
            teganganBaterai: data.teganganBaterai,
            persenBaterai: data.persenBaterai,
            statusBaterai: data.statusBaterai,
            batteryProtect: data.batteryProtect,
            overloadProtect: data.overloadProtect,
            anginS1: data.anginS1,
            anginS2: data.anginS2,
            anginS3: data.anginS3,
            rotorRpm: data.rotorRpm,
            // FIXED: Selalu sinkron jadwal dari ESP
            jadwal: data.jadwal,
          );
        }
      } else {
        _data = data;
      }
      if ((_batteryProtect || _overloadProtect) && !_alertShown) {
        _alertShown = true;
        _showBatteryAlert();
      } else if (!_batteryProtect && !_overloadProtect) {
        _alertShown = false;
      }
      // Update buffer SEMUA metrik setiap data masuk (tiap 2s) → grafik
      // lain terus berjalan realtime di belakang layar meski gak dibuka.
      // pas pindah ke metrik lain, riwayatnya uda keluar 1 menit penuh.
      for (final m in MetrikGrafik.values) {
        _bufferUntuk(m)
          ..removeAt(0)
          ..add(_nilaiUntukMetrik(data, m));
      }
    });
  }

  double _nilaiUntukMetrik(TurbinData d, MetrikGrafik m) {
    switch (m) {
      case MetrikGrafik.teganganMasuk:
        return d.dayaMasuk.tegangan;
      case MetrikGrafik.arusMasuk:
        return d.dayaMasuk.arus;
      case MetrikGrafik.dayaMasukM:
        return d.dayaMasuk.daya;
      case MetrikGrafik.teganganKeluar:
        return d.dayaKeluar.tegangan;
      case MetrikGrafik.arusKeluar:
        return d.dayaKeluar.arus;
      case MetrikGrafik.dayaKeluar:
        return d.dayaKeluar.daya;
      case MetrikGrafik.teganganBaterai:
        return d.teganganBaterai;
      case MetrikGrafik.arusBaterai:
        return d.arusBaterai;
      case MetrikGrafik.dayaBaterai:
        return d.dayaBaterai;
      case MetrikGrafik.anginS1:
        return d.anginS1;
      case MetrikGrafik.anginS2:
        return d.anginS2;
      case MetrikGrafik.anginS3:
        return d.anginS3;
      case MetrikGrafik.rotorRpm:
        return d.rotorRpm;
    }
  }

  void _gantiMetrik(MetrikGrafik m) {
    setState(() {
      _metrik = m;
    });
  }

  void _showBatteryAlert() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _overloadProtect
                ? 'OVERLOAD! Relay dimatikan otomatis.'
                : _data.statusBaterai == 'KRITIS'
                    ? 'BATERAI KRITIS! Relay dimatikan otomatis.'
                    : 'Baterai rendah. Relay non-aktif sampai baterai pulih.',
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
          ),
          backgroundColor: AppColors.danger,
          duration: const Duration(seconds: 5),
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.all(16),
        ),
      );
    });
  }

  void _kirimPerintahRelay(String perintah) {
    if (_batteryProtect || _overloadProtect) {
      _showBatteryAlert();
      return;
    }
    setState(() {
      if (perintah == 'ON') {
        _data = _data.copyWith(relayOn: true, relayMode: 'MANUAL_ON');
        _pendingRelay = (on: true, mode: 'MANUAL_ON');
      } else if (perintah == 'OFF') {
        _data = _data.copyWith(relayOn: false, relayMode: 'MANUAL_OFF');
        _pendingRelay = (on: false, mode: 'MANUAL_OFF');
      } else if (perintah == 'AUTO') {
        _data = _data.copyWith(relayMode: 'AUTO', relayOn: false);
        // AUTO: ga tau relayOn jadinya apa (tergantung jadwal ESP).
        // Pending cuma cocokkan mode, relayOn bebas.
        _pendingRelay = (on: false, mode: 'AUTO');
      }
    });
    _mqtt.setRelay(perintah);
  }

  @override
  void dispose() {
    _espOfflineTimer?.cancel();
    _mqtt.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: IndexedStack(
          index: _tabIndex,
          children: [
            _buildDashboardTab(),
            HistoryJadwalScreen(
              deviceId: 'turbin-default',
              online: _espOnline,
              mqttConnected: _mqttConnected,
              isDark: widget.isDark,
              onToggleTheme: widget.onToggleTheme,
              jadwalSaatIni: _data.jadwal,
              onSimpanJadwal: (slots) {
                _pendingJadwal = true;
                _mqtt.setJadwal(slots);
              },
            ),
          ],
        ),
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _tabIndex,
        onTap: (i) => setState(() => _tabIndex = i),
        backgroundColor: AppColors.bgDark,
        selectedItemColor: AppColors.accentGreen,
        unselectedItemColor: AppColors.textSecondary,
        type: BottomNavigationBarType.fixed,
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.home), label: 'Dashboard'),
          BottomNavigationBarItem(
              icon: Icon(Icons.history), label: 'History & Jadwal'),
        ],
      ),
    );
  }

  Widget _buildDashboardTab() {
    final kartu = <Widget>[
      WindCard(s1: _data.anginS1, s2: _data.anginS2, s3: _data.anginS3),
      const SizedBox(height: 14),
      RotorCard(rpm: _data.rotorRpm),
      const SizedBox(height: 14),
      PowerCard(
        title: 'ENERGI MASUK (SUMBER)',
        icon: Icons.wind_power,
        tegangan: _data.dayaMasuk.tegangan,
        arus: _data.dayaMasuk.arus,
        daya: _data.dayaMasuk.daya,
      ),
      const SizedBox(height: 14),
      PowerCard(
        title: 'ENERGI KELUAR (BEBAN)',
        icon: Icons.electrical_services,
        tegangan: _data.dayaKeluar.tegangan,
        arus: _data.dayaKeluar.arus,
        daya: _data.dayaKeluar.daya,
      ),
      const SizedBox(height: 14),
      _buildKartuBaterai(),
      const SizedBox(height: 14),
      RelayCard(
        relayOn: _data.relayOn,
        mode: _data.relayMode,
        batteryProtect: _batteryProtect,
        overloadProtect: _overloadProtect,
        disabled: _batteryProtect || _overloadProtect,
        onPilihMode: _kirimPerintahRelay,
      ),
      const SizedBox(height: 14),
      MonitoringChart(
        metrikTerpilih: _metrik,
        onMetrikChanged: _gantiMetrik,
        dataPoints: _bufferUntuk(_metrik),
      ),
      const SizedBox(height: 14),
    ];

    return RefreshIndicator(
      onRefresh: () async {
        _mqtt.reconnect();
        await Future.delayed(const Duration(seconds: 2));
      },
      child: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          AppHeader(
            online: _espOnline,
            mqttConnected: _mqttConnected,
            isDark: widget.isDark,
            onToggleTheme: widget.onToggleTheme,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: LayoutBuilder(builder: (context, constraints) {
              // Desktop lebar: grid 2 kolom biar hemat vertikal. Kartu grafis
              // (MonitoringChart) & relay ambil lebar penuh.
              if (constraints.maxWidth >= 700) {
                // Pasang 2 kartu per baris, item bernomor ganjil (spacer) diskip.
                Widget row(int a, int b) => Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: Padding(padding: const EdgeInsets.only(right: 7), child: kartu[a])),
                    Expanded(child: Padding(padding: const EdgeInsets.only(left: 7), child: kartu[b])),
                  ],
                );
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    row(0, 2),        // WindCard + RotorCard
                    const SizedBox(height: 14),
                    row(4, 6),        // Power masuk + Power keluar
                    const SizedBox(height: 14),
                    kartu[8],         // Baterai (full)
                    const SizedBox(height: 14),
                    kartu[10],        // Relay (full)
                    const SizedBox(height: 14),
                    kartu[12],        // Grafik (full)
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: kartu,
              );
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildKartuBaterai() {
    final dark = widget.isDark;
    final txtPrimary = dark ? AppColors.textPrimary : AppColors.textPrimaryLight;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Row(
          children: [
            BatteryGauge(persen: _data.persenBaterai.round()),
            const SizedBox(width: 20),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('BATERAI',
                      style: TextStyle(
                          color: txtPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w600)),
                  const SizedBox(height: 10),
                  Text('${_data.teganganBaterai.toStringAsFixed(2)} V',
                      style: TextStyle(
                          color: txtPrimary,
                          fontSize: 20,
                          fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.accentGreen.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _data.statusBaterai,
                      style: const TextStyle(
                          color: AppColors.accentGreen,
                          fontSize: 12,
                          fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
