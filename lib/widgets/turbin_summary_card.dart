import 'package:flutter/material.dart';

import '../models/device.dart';
import '../theme/app_theme.dart';

/// Kartu ringkasan satu turbin angin di halaman daftar turbin.
class TurbinSummaryCard extends StatelessWidget {
  final Device device;
  final DeviceState state;
  final VoidCallback onTap;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const TurbinSummaryCard({
    super.key,
    required this.device,
    required this.state,
    required this.onTap,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final dark = context.isDark;
    final txtPrimary = context.textPrimaryColor;
    final txtSec = context.textSecondaryColor;
    final cardBg = context.cardColor;
    final online = state.espOnline;

    return Card(
      color: cardBg,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Baris judul ──────────────────────────────────────────────
              Row(
                children: [
                  _onlineIndicator(online),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          device.nama,
                          style: TextStyle(
                            color: txtPrimary,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (device.lokasi.isNotEmpty)
                          Text(
                            device.lokasi,
                            style: TextStyle(color: txtSec, fontSize: 12),
                          ),
                      ],
                    ),
                  ),
                  PopupMenuButton<_Aksi>(
                    icon: Icon(Icons.more_vert, color: txtSec, size: 20),
                    color: dark ? AppColors.cardDarkAlt : Colors.white,
                    onSelected: (aksi) {
                      if (aksi == _Aksi.edit) onEdit();
                      if (aksi == _Aksi.hapus) onDelete();
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: _Aksi.edit,
                        child: Row(
                          children: [
                            const Icon(Icons.edit_outlined,
                                size: 18, color: AppColors.accentGreen),
                            const SizedBox(width: 8),
                            Text('Edit', style: TextStyle(color: txtPrimary)),
                          ],
                        ),
                      ),
                      const PopupMenuItem(
                        value: _Aksi.hapus,
                        child: Row(
                          children: [
                            Icon(Icons.delete_outline,
                                size: 18, color: AppColors.danger),
                            SizedBox(width: 8),
                            Text('Hapus',
                                style: TextStyle(color: AppColors.danger)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 12),
              // ── Info Singkat ──────────────────────────────────────────────
              if (!online)
                Text(
                  'Tidak terhubung',
                  style: TextStyle(color: txtSec, fontSize: 12),
                )
              else ...[
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _infoChip(
                      Icons.battery_std,
                      '${state.data.persenBaterai.round()}% (${state.data.teganganBaterai.toStringAsFixed(1)}V)',
                      _batteryColor(state.data.persenBaterai),
                    ),
                    _infoChip(
                      Icons.electric_meter,
                      '${state.data.dayaBaterai.toStringAsFixed(1)}W Batt',
                      AppColors.accentGreen,
                    ),
                    _infoChip(
                      Icons.speed,
                      '${state.data.rotorRpm.toStringAsFixed(0)} RPM',
                      AppColors.warning,
                    ),
                    _infoChip(
                      Icons.air,
                      '${state.data.anginS1.toStringAsFixed(1)} m/s',
                      Colors.cyanAccent,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    _relayChip('Relay', state.data.relayOn),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: AppColors.accentGreen.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        'Mode: ${state.data.relayMode}',
                        style: const TextStyle(
                            color: AppColors.accentGreen,
                            fontSize: 10,
                            fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                if (state.waktuDataTerakhir != null) ...[
                  const SizedBox(height: 8),
                  _dataLamaLabel(state, txtSec),
                ],
              ],
              const SizedBox(height: 8),
              Text(
                'ID: ${device.id}',
                style: TextStyle(
                    color: txtSec.withValues(alpha: 0.6), fontSize: 10),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _onlineIndicator(bool online) {
    return Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: online ? AppColors.accentGreen : AppColors.danger,
        boxShadow: [
          BoxShadow(
            color: (online ? AppColors.accentGreen : AppColors.danger)
                .withValues(alpha: 0.4),
            blurRadius: 6,
          )
        ],
      ),
    );
  }

  Widget _infoChip(IconData icon, String label, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 4),
        Text(label,
            style: TextStyle(
                color: color, fontSize: 12, fontWeight: FontWeight.w600)),
      ],
    );
  }

  Widget _relayChip(String label, bool nyala) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: nyala
            ? AppColors.accentGreen.withValues(alpha: 0.15)
            : Colors.grey.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: nyala
              ? AppColors.accentGreen.withValues(alpha: 0.4)
              : Colors.grey.withValues(alpha: 0.2),
        ),
      ),
      child: Text(
        '$label: ${nyala ? "ON" : "OFF"}',
        style: TextStyle(
          color: nyala ? AppColors.accentGreen : Colors.grey,
          fontSize: 10,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  Widget _dataLamaLabel(DeviceState s, Color txtSec) {
    final lama = s.dataLama();
    final waktu = s.waktuDataTerakhir!;
    final label = lama
        ? '⚠ Data lama (${_elapsedStr(waktu)})'
        : 'Update ${_elapsedStr(waktu)}';
    return Text(label,
        style: TextStyle(
            color: lama ? AppColors.warning : txtSec, fontSize: 11));
  }

  String _elapsedStr(DateTime t) {
    final diff = DateTime.now().difference(t);
    if (diff.inSeconds < 60) return '${diff.inSeconds}d lalu';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m lalu';
    return '${diff.inHours}j lalu';
  }

  Color _batteryColor(double persen) {
    if (persen <= 20) return AppColors.danger;
    if (persen <= 40) return AppColors.warning;
    return AppColors.accentGreen;
  }
}

enum _Aksi { edit, hapus }
