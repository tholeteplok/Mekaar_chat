import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:solar_icons/solar_icons.dart';

import '../../../core/constants/colors.dart';
import '../../../core/constants/dimensions.dart';
import '../../../core/constants/icons.dart';
import '../../../core/constants/strings.dart';
import '../../../core/constants/typography.dart';
import '../../../core/services/haptic_service.dart';
import '../../../core/widgets/custom_card.dart';
import '../../../core/widgets/mekaar_badge.dart';
import '../../../core/widgets/mekaar_bottom_sheet.dart';
import '../../../core/widgets/mekaar_dialog.dart';
import '../../../core/widgets/mekaar_scaffold.dart';
import '../../../core/widgets/mekaar_snackbar.dart';
import '../../../data/services/local_storage_usage_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../widgets/settings_tiles.dart';

/// Layar Penyimpanan & Data untuk memantau rincian cache media lokal,
/// ukuran database & Brankas sesuai isolasi sesi, pembersihan otomatis,
/// serta transparansi retensi server 7 hari.
class StorageSettingsScreen extends ConsumerStatefulWidget {
  final LocalStorageUsageService? storageService;

  const StorageSettingsScreen({
    super.key,
    this.storageService,
  });

  @override
  ConsumerState<StorageSettingsScreen> createState() =>
      _StorageSettingsScreenState();
}

class _StorageSettingsScreenState
    extends ConsumerState<StorageSettingsScreen> {
  late final LocalStorageUsageService _service;
  LocalStorageUsageSnapshot? _snapshot;
  AutoCacheCleanInterval _autoCleanInterval = AutoCacheCleanInterval.oneWeek;
  DateTime? _lastCleanedAt;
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
    final authState = ref.read(authProvider);
    final accountId = authState.user?.id ?? authState.profile?.id;
    final interval = await _service.loadAutoCleanInterval(accountId: accountId);
    await _service.runAutoCleanIfNeeded(
      interval: interval,
      accountId: accountId,
    );
    final lastCleaned = await _service.loadLastCleanedAt(accountId: accountId);
    final snapshot = await _service.measureStorageOverview(
      isDecoyDatabase: authState.isDecoyActive,
      vaultSpace: authState.vaultSpace,
      isDuressSession: authState.isDuressActive,
    );
    if (!mounted) return;
    setState(() {
      _autoCleanInterval = interval;
      _lastCleanedAt = lastCleaned;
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

    final authState = ref.read(authProvider);
    final accountId = authState.user?.id ?? authState.profile?.id;
    final deletedCount = await _service.clearMediaCache(accountId: accountId);
    final lastCleaned = await _service.loadLastCleanedAt(accountId: accountId);
    final updated = await _service.measureStorageOverview(
      isDecoyDatabase: authState.isDecoyActive,
      vaultSpace: authState.vaultSpace,
      isDuressSession: authState.isDuressActive,
    );
    if (!mounted) return;
    setState(() {
      _snapshot = updated;
      _lastCleanedAt = lastCleaned;
      _isClearing = false;
    });
    MekaarSnackbar.success(
      context,
      deletedCount > 0
          ? '$deletedCount berkas cache media dibersihkan.'
          : 'Cache media sudah bersih.',
    );
  }

  Future<void> _showAutoCleanSheet() async {
    final picked = await MekaarBottomSheet.show<AutoCacheCleanInterval>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: MekaarSpacing.md),
              Text(
                MekaarCopy.storageAutoCleanTitle,
                style: MekaarTypography.headingSM,
              ),
              const SizedBox(height: MekaarSpacing.xs),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: MekaarSpacing.lg,
                ),
                child: Text(
                  MekaarCopy.storageAutoCleanSubtitle,
                  style: MekaarTypography.bodySM.copyWith(
                    color: MekaarColors.textSecondaryOf(ctx),
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
              const SizedBox(height: MekaarSpacing.sm),
              ...AutoCacheCleanInterval.values.map((option) {
                final selected = option == _autoCleanInterval;
                return ListTile(
                  leading: Icon(
                    SolarIconsOutline.clockCircle,
                    color: selected ? MekaarColors.primaryOf(ctx) : null,
                  ),
                  title: Text(option.label),
                  trailing: selected
                      ? Icon(
                          MekaarIcons.check,
                          color: MekaarColors.primaryOf(ctx),
                        )
                      : null,
                  onTap: () {
                    HapticService.trigger(MekaarHapticIntent.selection);
                    Navigator.pop(ctx, option);
                  },
                );
              }),
              const SizedBox(height: MekaarSpacing.md),
            ],
          ),
        );
      },
    );

    if (picked == null || !mounted) return;
    final authState = ref.read(authProvider);
    final accountId = authState.user?.id ?? authState.profile?.id;
    await _service.saveAutoCleanInterval(picked, accountId: accountId);
    await _loadUsage();
  }

  IconData _iconForCategory(MediaCacheCategory category) {
    switch (category) {
      case MediaCacheCategory.photos:
        return SolarIconsOutline.gallery;
      case MediaCacheCategory.videos:
        return SolarIconsOutline.videoFramePlayVertical;
      case MediaCacheCategory.audio:
        return SolarIconsOutline.microphone;
      case MediaCacheCategory.documents:
        return SolarIconsOutline.documentText;
    }
  }

  Widget _buildUsageRow({
    Key? rowKey,
    required IconData icon,
    required Color iconColor,
    required String label,
    required String value,
    bool emphasize = false,
  }) {
    return Padding(
      key: rowKey,
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(icon, size: 18, color: iconColor),
          const SizedBox(width: MekaarSpacing.sm),
          Expanded(
            child: Text(
              label,
              style: (emphasize
                      ? MekaarTypography.labelLG
                      : MekaarTypography.bodyMD)
                  .copyWith(
                    fontWeight: emphasize ? FontWeight.w700 : FontWeight.w500,
                    color: MekaarColors.textPrimaryOf(context),
                  ),
            ),
          ),
          Text(
            value,
            style: (emphasize
                    ? MekaarTypography.labelLG
                    : MekaarTypography.labelMD)
                .copyWith(
                  fontWeight: emphasize ? FontWeight.w700 : FontWeight.w600,
                  color: emphasize
                      ? MekaarColors.accentTextOf(context)
                      : MekaarColors.textSecondaryOf(context),
                ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    final sizeLabel = _isLoading
        ? 'Menghitung...'
        : (snapshot?.formattedSize ?? '0 B');
    final fileCount = snapshot?.mediaCacheFileCount ?? 0;
    final nonEmptyCategories =
        snapshot?.nonEmptyCategories ?? const [];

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
          // ──── Kartu 1: Cache Media Lokal + Rincian Kategori + Auto-Clean ────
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
                if (nonEmptyCategories.isNotEmpty) ...[
                  const SizedBox(height: MekaarSpacing.md),
                  Divider(
                    height: 1,
                    color: MekaarColors.borderOf(context),
                  ),
                  const SizedBox(height: MekaarSpacing.sm),
                  ...nonEmptyCategories.map((entry) {
                    final cat = entry.key;
                    final usage = entry.value;
                    return Padding(
                      key: ValueKey('cache_cat_${cat.name}'),
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Icon(
                            _iconForCategory(cat),
                            size: 16,
                            color: MekaarColors.textSecondaryOf(context),
                          ),
                          const SizedBox(width: MekaarSpacing.sm),
                          Expanded(
                            child: Text(
                              '${cat.label} (${usage.fileCount} berkas)',
                              style: MekaarTypography.bodySM.copyWith(
                                color: MekaarColors.textPrimaryOf(context),
                              ),
                            ),
                          ),
                          Text(
                            LocalStorageUsageService.formatBytes(usage.bytes),
                            style: MekaarTypography.labelMD.copyWith(
                              color: MekaarColors.textSecondaryOf(context),
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
                ],
                const SizedBox(height: MekaarSpacing.sm),
                Divider(
                  height: 1,
                  color: MekaarColors.borderOf(context),
                ),
                InkWell(
                  key: const ValueKey('storage_auto_clean_tile'),
                  borderRadius: BorderRadius.circular(MekaarRadius.sm),
                  onTap: _showAutoCleanSheet,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      children: [
                        Icon(
                          SolarIconsOutline.clockCircle,
                          size: 18,
                          color: MekaarColors.accentTextOf(context),
                        ),
                        const SizedBox(width: MekaarSpacing.sm),
                        Expanded(
                          child: Text(
                            MekaarCopy.storageAutoCleanTitle,
                            style: MekaarTypography.bodyMD.copyWith(
                              fontWeight: FontWeight.w500,
                              color: MekaarColors.textPrimaryOf(context),
                            ),
                          ),
                        ),
                        Text(
                          _autoCleanInterval.label,
                          style: MekaarTypography.labelMD.copyWith(
                            color: MekaarColors.accentTextOf(context),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          SolarIconsOutline.altArrowRight,
                          size: 16,
                          color: MekaarColors.textMutedOf(context),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_lastCleanedAt != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: MekaarSpacing.xs),
                    child: Text(
                      'Terakhir dibersihkan: ${LocalStorageUsageService.formatRelativeCleanedAt(_lastCleanedAt!)}',
                      key: const ValueKey('storage_last_cleaned_label'),
                      style: MekaarTypography.caption.copyWith(
                        color: MekaarColors.textMutedOf(context),
                      ),
                    ),
                  ),
                const SizedBox(height: MekaarSpacing.md),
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

          // ──── Kartu 2: Penyimpanan Aplikasi (SQLCipher DB, Brankas, Total) ────
          CustomCard(
            key: const ValueKey('storage_app_usage_card'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      SolarIconsOutline.database,
                      color: MekaarColors.accentTextOf(context),
                      size: 22,
                    ),
                    const SizedBox(width: MekaarSpacing.sm),
                    Expanded(
                      child: Text(
                        MekaarCopy.storageAppSectionTitle,
                        style: MekaarTypography.headingSM.copyWith(
                          color: MekaarColors.textPrimaryOf(context),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: MekaarSpacing.sm),
                _buildUsageRow(
                  rowKey: const ValueKey('storage_db_row'),
                  icon: SolarIconsOutline.chatSquareCode,
                  iconColor: MekaarColors.textSecondaryOf(context),
                  label: MekaarCopy.storageChatDatabaseTitle,
                  value: _isLoading
                      ? '...'
                      : (snapshot?.chatDatabaseBytes != null
                            ? LocalStorageUsageService.formatBytes(
                                snapshot!.chatDatabaseBytes!,
                              )
                            : '—'),
                ),
                if (snapshot?.showVaultRow == true)
                  _buildUsageRow(
                    rowKey: const ValueKey('storage_vault_row'),
                    icon: SolarIconsOutline.lock,
                    iconColor: MekaarColors.textSecondaryOf(context),
                    label: MekaarCopy.storageVaultFilesTitle,
                    value: _isLoading
                        ? '...'
                        : (snapshot?.vaultBytes != null
                              ? LocalStorageUsageService.formatBytes(
                                  snapshot!.vaultBytes!,
                                )
                              : '—'),
                  ),
                Divider(
                  height: MekaarSpacing.md,
                  color: MekaarColors.borderOf(context),
                ),
                _buildUsageRow(
                  rowKey: const ValueKey('storage_total_row'),
                  icon: SolarIconsOutline.pieChart2,
                  iconColor: MekaarColors.accentTextOf(context),
                  label: MekaarCopy.storageTotalTitle,
                  value: _isLoading
                      ? '...'
                      : LocalStorageUsageService.formatBytes(
                          snapshot?.totalStorageBytes ?? 0,
                        ),
                  emphasize: true,
                ),
              ],
            ),
          ),
          const SizedBox(height: MekaarSpacing.md),

          // ──── Kartu 3: Retensi Media Server ────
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
