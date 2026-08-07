import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

class RotorCard extends StatelessWidget {
  final double rpm;

  const RotorCard({super.key, required this.rpm});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final txtPrimary = dark ? AppColors.textPrimary : AppColors.textPrimaryLight;
    final txtSec = dark ? AppColors.textSecondary : AppColors.textSecondaryLight;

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
                  child:
                      const Icon(Icons.toys, color: AppColors.accentGreen, size: 20),
                ),
                const SizedBox(width: 10),
                Text('KECEPATAN ROTOR',
                    style: TextStyle(
                        color: txtPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w600)),
              ],
            ),
            const SizedBox(height: 18),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  rpm.toStringAsFixed(1),
                  style: TextStyle(
                      color: txtPrimary,
                      fontSize: 34,
                      fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: 6),
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text('RPM', style: TextStyle(color: txtSec, fontSize: 14)),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: rpm > 0
                        ? AppColors.accentGreen.withValues(alpha: 0.15)
                        : AppColors.textSecondary.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    rpm > 0 ? 'ROTOR BERPUTAR' : 'ROTOR MESIN',
                    style: TextStyle(
                        color: rpm > 0 ? AppColors.accentGreen : txtSec,
                        fontSize: 11,
                        fontWeight: FontWeight.w700),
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