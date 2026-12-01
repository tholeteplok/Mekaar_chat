import 'package:flutter/material.dart';
import 'package:solar_icons/solar_icons.dart';

import '../../../core/constants/colors.dart';
import '../../../core/constants/dimensions.dart';
import '../../../core/constants/strings.dart';
import '../../../core/constants/typography.dart';
import '../../../core/services/haptic_service.dart';
import '../../../core/widgets/custom_card.dart';
import '../../../core/widgets/mekaar_badge.dart';
import '../../../core/widgets/mekaar_dialog.dart';
import '../../../core/widgets/mekaar_scaffold.dart';
import '../../../core/widgets/mekaar_snackbar.dart';
import '../../../data/services/local_storage_usage_service.dart';
import '../widgets/settings_tiles.dart';

/// Layar Penyimpanan & Data untuk memantau/membersihkan cache media lokal
/// serta menjelaskan transparansi retensi server 7 hari.
class StorageSettingsScreen extends StatefulWidget {
  final LocalStorageUsageService? storageService;

  const StorageSettingsScreen({
    super.key,
    this.storageService,
  });

  @override
  State<StorageSettingsScreen> createState() => _StorageSettingsScreenState();
}

class _StorageSettingsScreenState extends State<StorageSettingsScreen> {
  late final LocalStorageUsageService _service;
  LocalStorageUsageSnapshot? _snapshot;
  bool _isLoading = true;
  bool _isClearing = false;

  @override
  void initState() {
    super.initState();
    _service = widget.storageService ?? LocalStorageUsageService();
    _loadUsage();
  }

  Future<void> _loadUsage() async {
    if (mounted) {
      setState(() => _isLoading = true);
    }
    final snapshot = await _service.measureMediaCache();
    if (!mounted) return;
    setState(() {
      _snapshot = snapshot;
      _isLoading = false;
    });
  }

  Future<void> _confirmClearCache() async {
    final confirmed = await MekaarDialog.showConfirmation<bool>(
      context: context,
      title: MekaarCopy.storageClearCacheConfirmTitle,
      message: MekaarCopy.storageClearCacheConfirmMessage,
      isDestructive: true,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Batal'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: MekaarColors.sosRed,
            foregroundColor: Colors.white,
          ),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Bersihkan'),
        ),
      ],
    );

    if (confirmed != true || !mounted) return;
    HapticService.trigger(MekaarHapticIntent.selection);
    setState(() => _isClearing = true);
    final deletedCount = await _service.clearMediaCache();
    final updated = await _service.measureMediaCache();
    if (!mounted) return;
    setState(() {
      _snapshot = updated;
      _isClearing = false;
    });
    MekaarSnackbar.success(
      context,
      deletedCount > 0
          ? '$deletedCount berkas cache media dibersihkan.'
          : 'Cache media sudah bersih.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    final sizeLabel = _isLoading
        ? 'Menghitung...'
        : (snapshot?.formattedSize ?? '0 B');
    final fileCount = snapshot?.mediaCacheFileCount ?? 0;

    return MekaarScaffold(
      appBar: const SettingsTopBar(title: MekaarCopy.storageScreenTitle),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
          MekaarSpacing.lg,
          MekaarSpacing.lg,
          MekaarSpacing.lg,
          MekaarSpacing.xxxl,
        ),
        children: [
          CustomCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      SolarIconsOutline.ssdRound,
                      color: MekaarColors.accentTextOf(context),
                      size: 22,
                    ),
                    const SizedBox(width: MekaarSpacing.sm),
                    Expanded(
                      child: Text(
                        MekaarCopy.storageLocalCacheTitle,
                        style: MekaarTypography.headingSM.copyWith(
                          color: MekaarColors.textPrimaryOf(context),
                        ),
                      ),
                    ),
                    MekaarBadge(
                      label: sizeLabel,
                      color: MekaarColors.accentTextOf(context),
                    ),
                  ],
                ),
                const SizedBox(height: MekaarSpacing.xs),
                Text(
                  '$fileCount berkas sementara terdekripsi di perangkat ini.',
                  style: MekaarTypography.labelMD.copyWith(
                    color: MekaarColors.textSecondaryOf(context),
                  ),
                ),
                const SizedBox(height: MekaarSpacing.sm),
                Text(
                  MekaarCopy.storageLocalCacheSubtitle,
                  style: MekaarTypography.bodySM.copyWith(
                    color: MekaarColors.textMutedOf(context),
                  ),
                ),
                const SizedBox(height: MekaarSpacing.lg),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const ValueKey('clear_media_cache_btn'),
                    style: FilledButton.styleFrom(
                      backgroundColor: MekaarColors.sosCoral,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: (_isLoading || _isClearing)
                        ? null
                        : _confirmClearCache,
                    icon: const Icon(SolarIconsOutline.trashBinTrash, size: 18),
                    label: Text(
                      _isClearing
                          ? 'Membersihkan...'
                          : MekaarCopy.storageClearCacheAction,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: MekaarSpacing.md),
          CustomCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      SolarIconsOutline.cloudStorage,
                      color: MekaarColors.guardianTeal,
                      size: 22,
                    ),
                    const SizedBox(width: MekaarSpacing.sm),
                    Expanded(
                      child: Text(
                        MekaarCopy.storageServerRetentionTitle,
                        style: MekaarTypography.headingSM.copyWith(
                          color: MekaarColors.textPrimaryOf(context),
                        ),
                      ),
                    ),
                    const MekaarBadge(
                      label: 'TTL 7 Hari',
                      color: MekaarColors.guardianTeal,
                    ),
                  ],
                ),
                const SizedBox(height: MekaarSpacing.sm),
                Text(
                  MekaarCopy.storageServerRetentionSubtitle,
                  style: MekaarTypography.bodySM.copyWith(
                    color: MekaarColors.textMutedOf(context),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
