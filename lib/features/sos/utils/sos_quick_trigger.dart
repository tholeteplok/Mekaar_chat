import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/routes/app_routes.dart';
import '../../../core/widgets/mekaar_dialog.dart';
import '../../../data/models/guardian_model.dart';
import '../../auth/providers/auth_provider.dart';
import '../../guardian/providers/guardian_provider.dart';
import '../providers/sos_provider.dart';

/// Gerbang tunggal tampilan FAB SOS (Paket 2 Ergonomi P1):
/// Hanya tampil di mode Master, saat fitur Darurat SOS aktif, dan pengguna
/// memiliki minimal satu Guardian berstatus aktif yang belum kedaluwarsa.
bool shouldShowSosFab({
  required bool isSosEnabled,
  required Iterable<Guardian> guardians,
  required bool isDecoy,
  required bool isDuress,
  DateTime? now,
}) {
  if (!isSosEnabled || isDecoy || isDuress) return false;
  return activeGuardiansOf(guardians, now: now).isNotEmpty;
}

bool _isCheckingQuickSosTrigger = false;

/// Jalur pemicuan bersama tombol cepat SOS untuk layar Guardian dan layar PIN.
///
/// Menjamin perilaku seragam, penjagaan balapan penghapusan guardian terakhir,
/// serta pencegahan aktivasi ganda saat sesi darurat sudah berjalan.
Future<void> triggerSosFromQuickButton({
  required BuildContext context,
  required WidgetRef ref,
  required bool Function() isMounted,
}) async {
  if (_isCheckingQuickSosTrigger) return;
  _isCheckingQuickSosTrigger = true;
  try {
    final initialAuth = ref.read(authProvider);
    if (!ref.read(sosFeatureEnabledProvider) ||
        initialAuth.isGuestActive ||
        initialAuth.isDuressActive) {
      return;
    }

    final loadStatus = ref.read(guardianLoadStatusProvider);
    if (loadStatus != GuardianLoadStatus.data) {
      await ref.read(guardianProvider.notifier).refreshGuardians();
    }
    if (!isMounted() || !context.mounted) return;

    final currentAuth = ref.read(authProvider);
    if (!ref.read(sosFeatureEnabledProvider) ||
        currentAuth.isGuestActive ||
        currentAuth.isDuressActive) {
      return;
    }

    final currentGuardians = ref.read(guardianProvider);
    if (activeGuardiansOf(currentGuardians).isEmpty) {
      final shouldProceed = await MekaarDialog.showNoActiveGuardianWarning(
        context: context,
      );
      if (!isMounted() || !shouldProceed) return;
    }

    if (!context.mounted) return;
    Navigator.pushNamed(context, AppRoutes.sosActive);
  } finally {
    _isCheckingQuickSosTrigger = false;
  }
}
