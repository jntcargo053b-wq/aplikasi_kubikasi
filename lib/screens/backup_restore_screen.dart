import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import '../app_theme.dart';
import '../services/backup_service.dart';

class BackupRestoreScreen extends StatefulWidget {
  const BackupRestoreScreen({super.key});

  @override
  State<BackupRestoreScreen> createState() => _BackupRestoreScreenState();
}

class _BackupRestoreScreenState extends State<BackupRestoreScreen> {
  final _backupService = BackupService();
  bool _busy = false;

  /// Writes the backup into app-private temp storage, then opens the system
  /// share sheet. Writing straight to a user-picked folder with dart:io fails
  /// on Android 10+ (scoped storage); the share sheet lets the user save the
  /// file to Files/Drive/WhatsApp through the OS instead.
  Future<void> _createAndShareBackup() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final tmp = await getTemporaryDirectory();
      final dir = Directory('${tmp.path}/backups');
      if (await dir.exists()) {
        await for (final entry in dir.list()) {
          if (entry is File) {
            try {
              await entry.delete();
            } catch (_) {}
          }
        }
      } else {
        await dir.create(recursive: true);
      }

      final file = await _backupService.createBackup(
        destinationDirectory: dir.path,
      );
      if (!mounted) return;
      await Share.shareXFiles(
        [XFile(file.path)],
        text: 'Backup data Nextcube',
        subject: 'Backup Nextcube',
      );
    } catch (e) {
      if (!mounted) return;
      _message(_friendlyError(e, action: 'backup'), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore() async {
    if (_busy) return;

    // Android may not know a MIME type for .ncbak. A custom filter then
    // fails before the picker opens. Check the selection and contents here.
    setState(() => _busy = true);
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: false,
        withData: false,
      );
      if (!mounted || picked == null) return;
      if (picked.files.isEmpty) {
        _message('Tidak ada file backup yang dipilih.', error: true);
        return;
      }

      final selected = picked.files.single;
      if (!selected.name.toLowerCase().endsWith('.ncbak')) {
        _message('Pilih file backup Nextcube berakhiran .ncbak.', error: true);
        return;
      }
      final path = selected.path;
      if (path == null || path.trim().isEmpty) {
        _message(
          'File tidak dapat diakses. Simpan backup ke penyimpanan perangkat, lalu pilih kembali.',
          error: true,
        );
        return;
      }

      final file = File(path);
      if (await file.length() == 0) {
        if (!mounted) return;
        _message('File backup kosong. Unduh ulang dari sumber aslinya.', error: true);
        return;
      }
      final backup = await _backupService.readBackup(file);
      if (!mounted) return;
      final mode = await _chooseRestoreMode(backup);
      if (mode == null || !mounted) return;
      if (!mode) {
        final confirmed = await _confirmReplaceAll(backup);
        if (confirmed != true || !mounted) return;
      }
      final result = await _backupService.restore(backup, merge: mode);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('Restore berhasil'),
          content: Text(
            '${result.restoredShipments} pengiriman\n'
            '${result.restoredItems} barang\n'
            '${result.restoredPhotos} foto dipulihkan'
            '${result.skippedDuplicates > 0 ? '\n${result.skippedDuplicates} pengiriman dilewati karena ID/resi sudah digunakan' : ''}',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Selesai'),
            ),
          ],
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      _message(_friendlyError(e, action: 'restore'), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _friendlyError(Object error, {required String action}) {
    final message = error.toString().replaceFirst('FormatException: ', '').trim();
    final label = action == 'backup' ? 'Backup' : 'Restore';
    return message.isEmpty ? '$label gagal. Periksa kembali file dan data Anda.' : '$label gagal: $message';
  }

  Future<bool?> _chooseRestoreMode(BackupData backup) {
    final created = backup.createdAt?.toLocal();
    final dateText = created == null
        ? 'tanggal tidak diketahui'
        : '${created.day.toString().padLeft(2, '0')}/'
            '${created.month.toString().padLeft(2, '0')}/${created.year} '
            '${created.hour.toString().padLeft(2, '0')}:'
            '${created.minute.toString().padLeft(2, '0')}';
    return showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Pilih cara restore'),
        content: Text(
          'Backup: $dateText\n\n'
          '${backup.shipments.length} pengiriman dan '
          '${backup.shipments.fold<int>(0, (s, e) => s + e.barang.length)} barang.\n\n'
          'Gabungkan: data saat ini tetap dipertahankan. Pengiriman dengan ID atau nomor resi yang sudah digunakan akan dilewati.\n\nGanti Semua: data pengiriman saat ini akan diganti dengan isi backup. Gunakan hanya jika memang ingin mengganti data yang ada.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, null),
            child: const Text('Batal'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Gabungkan'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Ganti Semua'),
          ),
        ],
      ),
    );
  }

  Future<bool?> _confirmReplaceAll(BackupData backup) {
    final itemCount =
        backup.shipments.fold<int>(0, (sum, shipment) => sum + shipment.barang.length);
    return showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Konfirmasi ganti semua data'),
        content: Text(
          'Data pengiriman yang saat ini tersimpan akan diganti dengan '
          '${backup.shipments.length} pengiriman dan $itemCount barang dari backup.\n\n'
          'Tindakan ini tidak dapat dibatalkan tanpa backup lain. '
          'Pastikan Anda sudah memiliki backup terbaru jika data saat ini masih diperlukan.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Ya, Ganti Semua'),
          ),
        ],
      ),
    );
  }

  void _message(String text, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: error ? Colors.red : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Data & Backup',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.shield_outlined, size: 28),
                      SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Lindungi data operasional',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Backup menyimpan pengiriman, barang, foto, serta header laporan dalam satu file offline (.ncbak). Setelah backup dibuat, pilih tujuan dari menu berbagi: Files/penyimpanan perangkat, Google Drive, WhatsApp, atau aplikasi lain.',
                    style: TextStyle(color: AppColors.muted, height: 1.4),
                  ),
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _busy ? null : _createAndShareBackup,
                      icon: _busy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.backup_outlined),
                      label: const Text('Buat & Simpan Backup'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _restore,
                      icon: const Icon(Icons.restore_outlined),
                      label: const Text('Restore dari Backup'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: Column(
              children: const [
                ListTile(
                  leading: Icon(Icons.cloud_upload_outlined),
                  title: Text('Cara menyimpan ke cloud'),
                  subtitle: Text('Buat backup → pilih Google Drive/OneDrive di menu berbagi, atau simpan ke Files. Simpan salinan di luar perangkat.'),
                ),
                Divider(height: 1),
                ListTile(
                  leading: Icon(Icons.photo_library_outlined),
                  title: Text('Foto ikut dibackup'),
                  subtitle: Text('Path foto Android dipindahkan ke path baru saat restore.'),
                ),
                Divider(height: 1),
                ListTile(
                  leading: Icon(Icons.merge_type_outlined),
                  title: Text('Restore dapat digabung'),
                  subtitle: Text('Data yang sudah ada tetap dipertahankan; ID atau nomor resi yang sama dilewati.'),
                ),
                Divider(height: 1),
                ListTile(
                  leading: Icon(Icons.verified_outlined),
                  title: Text('Backup tervalidasi'),
                  subtitle: Text('File harus berformat Nextcube dan versi backup yang didukung.'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
