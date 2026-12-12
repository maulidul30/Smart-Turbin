import 'dart:async';

import 'package:flutter/material.dart';

import '../models/device.dart';
import '../services/device_storage.dart';
import '../services/multi_mqtt_service.dart';
import '../theme/app_theme.dart';
import '../widgets/turbin_summary_card.dart';
import 'turbin_detail_screen.dart';

/// Halaman utama: daftar turbin angin yang terdaftar.
class TurbinListScreen extends StatefulWidget {
  final bool isDark;
  final VoidCallback onToggleTheme;

  const TurbinListScreen({
    super.key,
    required this.isDark,
    required this.onToggleTheme,
  });

  @override
  State<TurbinListScreen> createState() => _TurbinListScreenState();
}

class _TurbinListScreenState extends State<TurbinListScreen> {
  final MultiMqttService _mqtt = MultiMqttService();

  List<Device> _devices = [];
  Map<String, DeviceState> _states = {};
  bool _mqttConnected = false;
  bool _loading = true;

  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    _loadDevices();
    _mqtt.mqttStatusStream.listen((connected) {
      if (mounted) setState(() => _mqttConnected = connected);
    });
    _mqtt.statesStream.listen((states) {
      if (mounted) setState(() => _states = states);
    });
    _mqtt.connect();
    _refreshTimer =
        Timer.periodic(const Duration(seconds: 30), (_) => setState(() {}));
  }

  Future<void> _loadDevices() async {
    final devices = await DeviceStorage.load();
    if (!mounted) return;
    setState(() {
      _devices = devices;
      _loading = false;
    });
    _syncMqtt();
  }

  void _syncMqtt() {
    _mqtt.syncDevices(_devices.map((d) => d.id).toList());
  }

  Future<void> _saveDevices() async {
    await DeviceStorage.save(_devices);
    _syncMqtt();
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _mqtt.dispose();
    super.dispose();
  }

  void _tambahTurbin() async {
    final result = await _tampilkanDialogDevice(null);
    if (result == null || !mounted) return;
    setState(() => _devices = [..._devices, result]);
    await _saveDevices();
  }

  void _editTurbin(int index) async {
    final result = await _tampilkanDialogDevice(_devices[index]);
    if (result == null || !mounted) return;
    final updated = List<Device>.from(_devices);
    updated[index] = result;
    setState(() => _devices = updated);
    await _saveDevices();
  }

  void _hapusTurbin(int index) async {
    final device = _devices[index];
    final konfirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor:
            widget.isDark ? AppColors.cardDark : Colors.white,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text('Hapus ${device.nama}?',
            style: TextStyle(
                color: widget.isDark
                    ? AppColors.textPrimary
                    : AppColors.textPrimaryLight,
                fontWeight: FontWeight.bold)),
        content: Text(
          'Turbin "${device.nama}" akan dihapus dari daftar.\nData di ESP tidak akan terpengaruh.',
          style: TextStyle(
              color: widget.isDark
                  ? AppColors.textSecondary
                  : AppColors.textSecondaryLight),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Batal')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.danger,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8))),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
    if (konfirm != true || !mounted) return;
    final updated = List<Device>.from(_devices)..removeAt(index);
    setState(() => _devices = updated);
    await _saveDevices();
  }

  Future<Device?> _tampilkanDialogDevice(Device? existing) {
    final idCtrl = TextEditingController(text: existing?.id ?? '');
    final namaCtrl = TextEditingController(text: existing?.nama ?? '');
    final lokasiCtrl = TextEditingController(text: existing?.lokasi ?? '');
    final dark = widget.isDark;
    final bg = dark ? AppColors.cardDark : Colors.white;
    final txtPrimary =
        dark ? AppColors.textPrimary : AppColors.textPrimaryLight;
    final txtSec =
        dark ? AppColors.textSecondary : AppColors.textSecondaryLight;
    final isEdit = existing != null;

    return showDialog<Device>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDS) {
          Widget field(
              String label, TextEditingController ctrl, String hint,
              {bool enabled = true}) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: TextStyle(
                        color: txtSec,
                        fontSize: 11,
                        fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                TextField(
                  controller: ctrl,
                  enabled: enabled,
                  style: TextStyle(color: txtPrimary),
                  decoration: InputDecoration(
                    hintText: hint,
                    hintStyle:
                        TextStyle(color: txtSec.withValues(alpha: 0.5)),
                    filled: true,
                    fillColor: dark
                        ? AppColors.cardDarkAlt
                        : const Color(0xFFEDF2F7),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none),
                  ),
                ),
                const SizedBox(height: 12),
              ],
            );
          }

          return AlertDialog(
            backgroundColor: bg,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16)),
            title: Text(isEdit ? 'Edit Turbin' : 'Tambah Turbin',
                style: TextStyle(
                    color: txtPrimary, fontWeight: FontWeight.bold)),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  field(
                    'ID PERANGKAT',
                    idCtrl,
                    'Contoh: turbin-A1B2C3 atau 1',
                    enabled: !isEdit,
                  ),
                  if (!isEdit)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        'ID didapat dari serial board ESP turbin.',
                        style: TextStyle(color: txtSec, fontSize: 11),
                      ),
                    ),
                  field('NAMA TURBIN', namaCtrl, 'Contoh: Turbin Blok 1'),
                  field('LOKASI', lokasiCtrl, 'Contoh: Bukit Utara'),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Batal',
                    style: TextStyle(color: AppColors.danger)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.accentGreen,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8)),
                ),
                onPressed: () {
                  final id = idCtrl.text.trim();
                  final nama = namaCtrl.text.trim();
                  if (id.isEmpty || nama.isEmpty) return;
                  Navigator.pop(
                    ctx,
                    Device(
                      id: isEdit ? existing.id : id,
                      nama: nama,
                      lokasi: lokasiCtrl.text.trim(),
                    ),
                  );
                },
                child: Text(isEdit ? 'Simpan' : 'Tambah',
                    style: const TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = widget.isDark;
    final txtPrimary =
        dark ? AppColors.textPrimary : AppColors.textPrimaryLight;
    final txtSec =
        dark ? AppColors.textSecondary : AppColors.textSecondaryLight;

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _buildHeader(dark, txtPrimary, txtSec),
            Expanded(
              child: _loading
                  ? const Center(
                      child: CircularProgressIndicator(
                          color: AppColors.accentGreen))
                  : _devices.isEmpty
                      ? _buildEmpty(txtSec)
                      : _buildList(dark),
            ),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _tambahTurbin,
        backgroundColor: AppColors.accentGreen,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('Tambah Turbin',
            style: TextStyle(fontWeight: FontWeight.bold)),
      ),
    );
  }

  Widget _buildHeader(bool dark, Color txtPrimary, Color txtSec) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      color: dark ? AppColors.bgDark : AppColors.bgLight,
      child: Row(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Smart Turbin',
                  style: TextStyle(
                      color: txtPrimary,
                      fontSize: 20,
                      fontWeight: FontWeight.w800)),
              Text('${_devices.length} turbin terdaftar',
                  style: TextStyle(color: txtSec, fontSize: 12)),
            ],
          ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: (_mqttConnected
                      ? AppColors.accentGreen
                      : AppColors.danger)
                  .withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _mqttConnected ? Icons.wifi : Icons.wifi_off,
                  size: 14,
                  color: _mqttConnected
                      ? AppColors.accentGreen
                      : AppColors.danger,
                ),
                const SizedBox(width: 4),
                Text(
                  _mqttConnected ? 'MQTT' : 'Terputus',
                  style: TextStyle(
                      color: _mqttConnected
                          ? AppColors.accentGreen
                          : AppColors.danger,
                      fontSize: 11,
                      fontWeight: FontWeight.bold),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            icon: Icon(
              widget.isDark ? Icons.light_mode : Icons.dark_mode,
              color: txtSec,
            ),
            onPressed: widget.onToggleTheme,
            tooltip: 'Ganti tema',
          ),
        ],
      ),
    );
  }

  Widget _buildEmpty(Color txtSec) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.wind_power_outlined,
              size: 64, color: txtSec.withValues(alpha: 0.4)),
          const SizedBox(height: 16),
          Text('Belum ada turbin terdaftar.',
              style: TextStyle(color: txtSec, fontSize: 15)),
          const SizedBox(height: 8),
          Text('Tap tombol "+ Tambah Turbin" untuk mendaftarkan turbin.',
              style: TextStyle(
                  color: txtSec.withValues(alpha: 0.6), fontSize: 12),
              textAlign: TextAlign.center),
          const SizedBox(height: 80),
        ],
      ),
    );
  }

  Widget _buildList(bool dark) {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
      itemCount: _devices.length,
      itemBuilder: (_, i) {
        final device = _devices[i];
        final state = _states[device.id] ?? DeviceState.kosong();
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: TurbinSummaryCard(
            device: device,
            state: state,
            onTap: () => _bukaDetail(device),
            onEdit: () => _editTurbin(i),
            onDelete: () => _hapusTurbin(i),
          ),
        );
      },
    );
  }

  void _bukaDetail(Device device) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TurbinDetailScreen(
          device: device,
          mqtt: _mqtt,
          isDark: widget.isDark,
          onToggleTheme: widget.onToggleTheme,
        ),
      ),
    );
  }
}
