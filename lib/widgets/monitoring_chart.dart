import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// Pilihan metrik untuk grafik -- dipetakan langsung ke field TurbinData yang
/// benar-benar ada di payload MQTT firmware (bukan field simulasi).
enum MetrikGrafik {
  teganganMasuk('Tegangan Masuk (Sumber)'),
  arusMasuk('Arus Masuk (Sumber)'),
  dayaMasukM('Power Masuk (Sumber)'),
  teganganKeluar('Tegangan Keluar (Beban)'),
  arusKeluar('Arus Keluar (Beban)'),
  dayaKeluar('Power Keluar (Beban)'),
  teganganBaterai('Tegangan Baterai'),
  arusBaterai('Arus Baterai'),
  dayaBaterai('Power Baterai'),
  anginS1('Angin Sensor 1'),
  anginS2('Angin Sensor 2'),
  anginS3('Angin Sensor 3'),
  rotorRpm('Rotor RPM');

  final String label;
  const MetrikGrafik(this.label);
}

class MonitoringChart extends StatelessWidget {
  final MetrikGrafik metrikTerpilih;
  final ValueChanged<MetrikGrafik> onMetrikChanged;
  final List<double> dataPoints;
  final double height;

  const MonitoringChart({
    super.key,
    required this.metrikTerpilih,
    required this.onMetrikChanged,
    required this.dataPoints,
    this.height = 220,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final txtPrimary = dark ? AppColors.textPrimary : AppColors.textPrimaryLight;
    final txtSec = dark ? AppColors.textSecondary : AppColors.textSecondaryLight;
    final dropdownBg = dark ? AppColors.cardDarkAlt : const Color(0xFFEDF2F7);
    final gridColor = dark
        ? Colors.white.withValues(alpha: 0.06)
        : Colors.black.withValues(alpha: 0.06);

    final spots = <FlSpot>[
      for (int i = 0; i < dataPoints.length; i++) FlSpot(i.toDouble(), dataPoints[i]),
    ];
    final maxY = dataPoints.isEmpty
        ? 10.0
        : (dataPoints.reduce((a, b) => a > b ? a : b) * 1.2).clamp(1, double.infinity);

    String satuan() {
      switch (metrikTerpilih) {
        case MetrikGrafik.teganganMasuk:
        case MetrikGrafik.teganganKeluar:
        case MetrikGrafik.teganganBaterai:
          return 'V';
        case MetrikGrafik.arusMasuk:
        case MetrikGrafik.arusKeluar:
        case MetrikGrafik.arusBaterai:
          return 'A';
        case MetrikGrafik.dayaMasukM:
        case MetrikGrafik.dayaKeluar:
        case MetrikGrafik.dayaBaterai:
          return 'W';
        case MetrikGrafik.anginS1:
        case MetrikGrafik.anginS2:
        case MetrikGrafik.anginS3:
          return 'm/s';
        case MetrikGrafik.rotorRpm:
          return 'RPM';
      }
    }

    int presisi() {
      switch (metrikTerpilih) {
        case MetrikGrafik.teganganMasuk:
        case MetrikGrafik.teganganKeluar:
        case MetrikGrafik.teganganBaterai:
          return 1; // XX.X V
        case MetrikGrafik.arusMasuk:
        case MetrikGrafik.arusKeluar:
        case MetrikGrafik.arusBaterai:
          return 2; // X.XX A
        case MetrikGrafik.dayaMasukM:
        case MetrikGrafik.dayaKeluar:
        case MetrikGrafik.dayaBaterai:
          return 0; // XXX W
        case MetrikGrafik.anginS1:
        case MetrikGrafik.anginS2:
        case MetrikGrafik.anginS3:
          return 2; // X.XX m/s
        case MetrikGrafik.rotorRpm:
          return 0; // XXX RPM
      }
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppColors.accentGreen.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.show_chart, color: AppColors.accentGreen, size: 20),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('GRAFIK MONITORING',
                      style: TextStyle(
                          color: txtPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w600)),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: dropdownBg,
                borderRadius: BorderRadius.circular(10),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<MetrikGrafik>(
                  value: metrikTerpilih,
                  isExpanded: true,
                  dropdownColor: dropdownBg,
                  style: TextStyle(color: txtPrimary),
                  icon: Icon(Icons.keyboard_arrow_down, color: txtSec),
                  items: MetrikGrafik.values
                      .map((m) => DropdownMenuItem(
                          value: m,
                          child: Text(m.label, style: TextStyle(color: txtPrimary))))
                      .toList(),
                  onChanged: (m) {
                    if (m != null) onMetrikChanged(m);
                  },
                ),
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: height,
              child: dataPoints.every((p) => p == 0)
                  ? Center(
                      child: Text('Menunggu data...',
                          style: TextStyle(color: txtSec)),
                    )
                  : LineChart(
                      LineChartData(
                        minY: 0,
                        maxY: maxY.toDouble(),
                        gridData: FlGridData(
                          show: true,
                          horizontalInterval: maxY / 4,
                          getDrawingHorizontalLine: (v) =>
                              FlLine(color: gridColor, strokeWidth: 1),
                          drawVerticalLine: false,
                        ),
                        titlesData: FlTitlesData(
                          topTitles: const AxisTitles(
                              sideTitles: SideTitles(showTitles: false)),
                          rightTitles: const AxisTitles(
                              sideTitles: SideTitles(showTitles: false)),
                          bottomTitles: AxisTitles(
                            axisNameWidget: Text('Waktu Lalu (1 Titik = 2 Detik)',
                                style: TextStyle(color: txtSec, fontSize: 10)),
                            axisNameSize: 18,
                            sideTitles: SideTitles(
                              showTitles: true,
                              reservedSize: 30,
                              interval: 5,
                              getTitlesWidget: (v, meta) {
                                if (dataPoints.isEmpty) return const SizedBox.shrink();
                                // Titik terakhir = sekarang, ke kiri mundur 2s/titik
                                final sec = (dataPoints.length - 1 - v) * 2;
                                if (sec < 0) return const SizedBox.shrink();
                                final label = sec >= 60
                                    ? '${sec ~/ 60}m${sec % 60}s'
                                    : '${sec}s';
                                return Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text(label,
                                      style:
                                          TextStyle(color: txtSec, fontSize: 9)),
                                );
                              },
                            ),
                          ),
                          leftTitles: AxisTitles(
                            axisNameWidget: Text(satuan(),
                                style: TextStyle(color: txtSec, fontSize: 10)),
                            axisNameSize: 16,
                            sideTitles: SideTitles(
                              showTitles: true,
                              reservedSize: 40,
                              interval: (maxY / 4).clamp(0.01, double.infinity),
                              getTitlesWidget: (v, meta) {
                                final p = presisi();
                                return Text(
                                  p == 0 ? '${v.toInt()}' : v.toStringAsFixed(p),
                                  style: TextStyle(color: txtSec, fontSize: 10),
                                );
                              },
                            ),
                          ),
                        ),
                        borderData: FlBorderData(show: false),
                        lineBarsData: [
                          LineChartBarData(
                            spots: spots,
                            isCurved: true,
                            color: AppColors.accentGreen,
                            barWidth: 2.5,
                            dotData: const FlDotData(show: false),
                            belowBarData: BarAreaData(
                              show: true,
                              color: AppColors.accentGreen.withValues(alpha: 0.12),
                            ),
                          ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
