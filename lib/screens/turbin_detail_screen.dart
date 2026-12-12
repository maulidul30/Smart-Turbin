import 'dart:async';

import 'package:flutter/material.dart';

import '../models/device.dart';
import '../models/turbin_data.dart';
import '../services/multi_firebase_service.dart';
import '../services/multi_mqtt_service.dart';
import '../theme/app_theme.dart';
import '../widgets/battery_gauge.dart';
import '../widgets/monitoring_chart.dart';
import '../widgets/power_card.dart';
import '../widgets/relay_card.dart';
import '../widgets/rotor_card.dart';
import '../widgets/wind_card.dart';
import 'history_jadwal_screen.dart';

/// Halaman detail satu turbin angin
class TurbinDetailScreen extends StatefulWidget {
  final Device device;
  final MultiMqttService mqtt;
  final bool isDark;
  final VoidCallback onToggleTheme;

  const TurbinDetailScreen({
    super.key,
    required this.device,
    required this.mqtt,
    required this.isDark,
    required this.onToggleTheme,
  });

  @override
  State<TurbinDetailScreen> createState() => _TurbinDetailScreenState();
}

class _TurbinDetailScreenState extends State<TurbinDetailScreen> {
  final MultiFirebaseService _firebase = MultiFirebaseService();

  DeviceState _state = DeviceState.kosong();
  StreamSubscription<Map<String, DeviceState>>? _statesSub;

  int _tabIndex = 0;

  MetrikGrafik _metrik = MetrikGrafik.teganganMasuk;
  static const int _maxBufferPoint = 30;
  final Map<MetrikGrafik, List<double>> _bufferGrafik = {};
  List<double> _bufferUntuk(MetrikGrafik m) => _bufferGrafik.putIfAbsent(
      m, () => List<double>.filled(_maxBufferPoint, 0, growable: true));

  bool get _batteryProtect =>
      _state.data.batteryProtect || _state.data.statusBaterai == 'KRITIS';
  bool get _overloadProtect => _state.data.overloadProtect;
  bool _alertShown = false;

  ({bool on, String mode})? _pendingRelay;

  @override
  void initState() {
    super.initState();
    _statesSub = widget.mqtt.statesStream.listen((states) {
      if (!mounted) return;
      final newState = states[widget.device.id];
      if (newState == null) return;
      _onNewState(newState);
    });

    final current = widget.mqtt.states[widget.device.id];
    if (current != null) _onNewState(current);
  }

  void _onNewState(DeviceState newState) {
    setState(() {
      var data = newState.data;
      if (_pendingRelay != null) {
        final cocok = (_pendingRelay!.mode == 'AUTO')
            ? (data.relayMode == 'AUTO')
            : (data.relayMode == _pendingRelay!.mode &&
                data.relayOn == _pendingRelay!.on);
        if (cocok) {
          _pendingRelay = null;
        } else {
          data = data.copyWith(
            relayOn: _pendingRelay!.on,
            relayMode: _pendingRelay!.mode,
          );
        }
      }

      _state = newState.copyWith(data: data);

      if ((_batteryProtect || _overloadProtect) && !_alertShown) {
        _alertShown = true;
        _showBatteryAlert();
      } else if (!_batteryProtect && !_overloadProtect) {
        _alertShown = false;
      }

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

  void _showBatteryAlert() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _overloadProtect
                ? 'OVERLOAD! Relay dimatikan otomatis.'
                : _state.data.statusBaterai == 'KRITIS'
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

  void _kirimPerintahRelay(String perintah) async {
    if (_batteryProtect || _overloadProtect || !_state.espOnline) {
      _showBatteryAlert();
      return;
    }

    if (perintah != 'AUTO') {
      final dark = widget.isDark;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: dark ? AppColors.cardDark : Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            'Konfirmasi Perintah Relay',
            style: TextStyle(
                color: dark ? AppColors.textPrimary : AppColors.textPrimaryLight,
                fontWeight: FontWeight.bold),
          ),
          content: RichText(
            text: TextSpan(
              style: TextStyle(
                  color: dark ? AppColors.textSecondary : AppColors.textSecondaryLight,
                  fontSize: 14),
              children: [
                const TextSpan(text: 'Ubah relay menjadi '),
                TextSpan(
                    text: perintah,
                    style: const TextStyle(
                        color: AppColors.accentGreen,
                        fontWeight: FontWeight.bold)),
                const TextSpan(text: ' pada turbin\n"'),
                TextSpan(
                    text: widget.device.nama,
                    style: const TextStyle(
                        color: AppColors.accentGreen,
                        fontWeight: FontWeight.bold)),
                const TextSpan(text: '"?'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Batal', style: TextStyle(color: AppColors.danger)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.accentGreen,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Ya, Kirim', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }

    setState(() {
      if (perintah == 'ON') {
        _state = _state.copyWith(
            data: _state.data.copyWith(relayOn: true, relayMode: 'MANUAL_ON'));
        _pendingRelay = (on: true, mode: 'MANUAL_ON');
      } else if (perintah == 'OFF') {
        _state = _state.copyWith(
            data: _state.data.copyWith(relayOn: false, relayMode: 'MANUAL_OFF'));
        _pendingRelay = (on: false, mode: 'MANUAL_OFF');
      } else if (perintah == 'AUTO') {
        _state = _state.copyWith(
            data: _state.data.copyWith(relayMode: 'AUTO', relayOn: false));
        _pendingRelay = (on: false, mode: 'AUTO');
      }
    });
    widget.mqtt.setRelay(widget.device.id, perintah);
  }

  @override
  void dispose() {
    _statesSub?.cancel();
    _firebase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final online = _state.espOnline;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: widget.isDark ? AppColors.bgDark : AppColors.bgLight,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.device.nama,
              style: TextStyle(
                color: widget.isDark
                    ? AppColors.textPrimary
                    : AppColors.textPrimaryLight,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: online ? AppColors.accentGreen : AppColors.danger,
                  ),
                ),
                const SizedBox(width: 5),
                Text(
                  online ? 'Online' : 'Offline',
                  style: TextStyle(
                    color: online ? AppColors.accentGreen : AppColors.danger,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: Icon(
              widget.isDark ? Icons.light_mode : Icons.dark_mode,
              color: widget.isDark
                  ? AppColors.textSecondary
                  : AppColors.textSecondaryLight,
            ),
            onPressed: widget.onToggleTheme,
          ),
        ],
        elevation: 0,
      ),
      body: SafeArea(
        child: IndexedStack(
          index: _tabIndex,
          children: [
            _buildDashboardTab(),
            HistoryJadwalScreen(
              deviceId: widget.device.id,
              online: _state.espOnline,
              mqttConnected: widget.mqtt.isConnected,
              isDark: widget.isDark,
              onToggleTheme: widget.onToggleTheme,
              jadwalSaatIni: _state.data.jadwal,
              onSimpanJadwal: (slots) =>
                  widget.mqtt.setJadwal(widget.device.id, slots),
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
          BottomNavigationBarItem(
              icon: Icon(Icons.dashboard), label: 'Dashboard'),
          BottomNavigationBarItem(
              icon: Icon(Icons.history), label: 'History & Jadwal'),
        ],
      ),
    );
  }

  Widget _buildDashboardTab() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 720;
        final hPad = isWide ? 24.0 : 16.0;

        return ListView(
          padding: EdgeInsets.symmetric(horizontal: hPad, vertical: 16)
              .copyWith(bottom: 24),
          children: [
            if (_batteryProtect || _overloadProtect) ...[
              _buildWarningBanner(),
              const SizedBox(height: 14),
            ],
            if (!_state.espOnline)
              Container(
                margin: const EdgeInsets.only(bottom: 14),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: AppColors.textSecondary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: AppColors.textSecondary.withValues(alpha: 0.3)),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.wifi_off, color: AppColors.textSecondary, size: 20),
                    SizedBox(width: 10),
                    Text('Turbin tidak terhubung — kontrol dinonaktifkan.',
                        style: TextStyle(
                            color: AppColors.textSecondary, fontSize: 12)),
                  ],
                ),
              ),

            PowerCard(
              title: 'ENERGI MASUK (SUMBER)',
              icon: Icons.wind_power,
              tegangan: _state.data.dayaMasuk.tegangan,
              arus: _state.data.dayaMasuk.arus,
              daya: _state.data.dayaMasuk.daya,
            ),
            const SizedBox(height: 14),
            PowerCard(
              title: 'ENERGI KELUAR (BEBAN)',
              icon: Icons.electrical_services,
              tegangan: _state.data.dayaKeluar.tegangan,
              arus: _state.data.dayaKeluar.arus,
              daya: _state.data.dayaKeluar.daya,
            ),
            const SizedBox(height: 14),
            _buildKartuBaterai(),
            const SizedBox(height: 14),
            RelayCard(
              relayOn: _state.data.relayOn,
              mode: _state.data.relayMode,
              disabled: !_state.espOnline,
              batteryProtect: _batteryProtect,
              overloadProtect: _overloadProtect,
              onPilihMode: _kirimPerintahRelay,
            ),
            const SizedBox(height: 14),
            WindCard(
              s1: _state.data.anginS1,
              s2: _state.data.anginS2,
              s3: _state.data.anginS3,
            ),
            const SizedBox(height: 14),
            RotorCard(rpm: _state.data.rotorRpm),
            const SizedBox(height: 14),
            MonitoringChart(
              metrikTerpilih: _metrik,
              onMetrikChanged: (m) => setState(() => _metrik = m),
              dataPoints: _bufferUntuk(_metrik),
            ),
          ],
        );
      },
    );
  }

  Widget _buildWarningBanner() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.danger.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber_rounded, color: AppColors.danger, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _overloadProtect
                  ? 'OVERLOAD — Relay dimatikan otomatis!'
                  : _state.data.statusBaterai == 'KRITIS'
                      ? 'BATERAI KRITIS — Relay dimatikan otomatis!'
                      : 'Baterai Rendah — Relay non-aktif sementara.',
              style: const TextStyle(
                color: AppColors.danger,
                fontWeight: FontWeight.bold,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildKartuBaterai() {
    final dark = widget.isDark;
    final txtPrimary = dark ? AppColors.textPrimary : AppColors.textPrimaryLight;
    final txtSec = dark ? AppColors.textSecondary : AppColors.textSecondaryLight;
    final bgMetric = dark ? AppColors.cardDarkAlt : const Color(0xFFEDF2F7);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                BatteryGauge(persen: _state.data.persenBaterai.round(), size: 105),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('BATERAI',
                              style: TextStyle(
                                  color: txtPrimary, fontSize: 15, fontWeight: FontWeight.w600)),
                          Flexible(
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: AppColors.accentGreen.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                _state.data.statusBaterai,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: AppColors.accentGreen, fontSize: 11, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text('${_state.data.teganganBaterai.toStringAsFixed(2)} V',
                            style: TextStyle(
                                color: txtPrimary, fontSize: 22, fontWeight: FontWeight.w700)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            const Divider(height: 1),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                    decoration: BoxDecoration(
                      color: bgMetric,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('ARUS BATERAI',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: txtSec, fontSize: 10, fontWeight: FontWeight.bold)),
                        const SizedBox(height: 3),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '${_state.data.arusBaterai.toStringAsFixed(2)} A',
                            style: TextStyle(
                                color: txtPrimary, fontSize: 14, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                    decoration: BoxDecoration(
                      color: bgMetric,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('DAYA BATERAI',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: txtSec, fontSize: 10, fontWeight: FontWeight.bold)),
                        const SizedBox(height: 3),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '${_state.data.dayaBaterai.toStringAsFixed(1)} W',
                            style: TextStyle(
                                color: txtPrimary, fontSize: 14, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
