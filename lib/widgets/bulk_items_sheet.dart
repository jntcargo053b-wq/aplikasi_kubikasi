import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../app_theme.dart';
import '../models/barang_item.dart';
import '../models/bulk_items.dart';

Future<List<BarangItem>?> showBulkItemsSheet(
  BuildContext context,
  int existingCount,
) => showModalBottomSheet<List<BarangItem>>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  isDismissible: false,
  enableDrag: false,
  builder: (_) => _BulkItemsSheet(existingCount),
);

class _BulkItemsSheet extends StatefulWidget {
  final int existingCount;
  const _BulkItemsSheet(this.existingCount);

  @override
  State<_BulkItemsSheet> createState() => _BulkItemsSheetState();
}

class _BulkItemsSheetState extends State<_BulkItemsSheet> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  List<BarangItem>? _preview;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted || _text.text.isNotEmpty || _preview != null) return;
      final value = data?.text?.trim() ?? '';
      setState(() {
        _text.text = value;
        _error = value.isEmpty ? 'Salin daftar ukuran terlebih dahulu.' : null;
      });
    } on PlatformException {
      if (mounted) {
        setState(() => _error = 'Tekan lama di kolom lalu pilih Tempel.');
      }
    }
  }

  void _check() {
    try {
      final items = parseBulkItems(
        _text.text,
        existingCount: widget.existingCount,
      );
      _focus.unfocus();
      setState(() => _preview = items);
    } on FormatException catch (e) {
      setState(() => _error = e.message);
      _focus.requestFocus();
      final start = e.offset;
      if (start != null) {
        final lineEnd = _text.text.indexOf(RegExp(r'[\r\n]'), start);
        final end = lineEnd < 0 ? _text.text.length : lineEnd;
        _text.selection = TextSelection(baseOffset: start, extentOffset: end);
      }
    }
  }

  Future<void> _back() async {
    if (_preview != null) {
      setState(() => _preview = null);
      return;
    }
    if (_text.text.trim().isNotEmpty) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Buang daftar ukuran?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Lanjut isi'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Buang'),
            ),
          ],
        ),
      );
      if (discard != true || !mounted) return;
    }
    Navigator.pop(context);
  }

  String _number(double n) =>
      n.toString().replaceFirst(RegExp(r'\.0$'), '').replaceAll('.', ',');

  Widget _editor() => ListView(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    children: [
      const Text(
        'Satu barang per baris',
        style: TextStyle(fontWeight: FontWeight.bold),
      ),
      const Text(
        'Panjang × lebar × tinggi dalam cm. Angka keempat adalah jumlah. Jika kosong, jumlahnya 1.',
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _text,
        focusNode: _focus,
        minLines: 4,
        maxLines: 8,
        keyboardType: TextInputType.multiline,
        autocorrect: false,
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        decoration: InputDecoration(
          alignLabelWithHint: true,
          labelText: 'Daftar ukuran',
          hintText: 'Kardus: 60x40x35x2\n50 x 30 x 25\n40,5  20  14  3',
          floatingLabelBehavior: FloatingLabelBehavior.always,
          errorText: _error,
          errorMaxLines: 4,
        ),
      ),
      const SizedBox(height: 10),
      const Text(
        'Nama boleh dikosongkan. Untuk memberi nama, tulis nama diikuti tanda titik dua sebelum ukuran.',
        style: TextStyle(color: AppColors.muted),
      ),
    ],
  );

  Widget _list(List<BarangItem> items) {
    final count = items.fold<int>(0, (n, b) => n + b.jumlah);
    final volume = items.fold<double>(0, (n, b) => n + b.kubikasi);
    return Column(
      children: [
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 16),
          padding: const EdgeInsets.all(14),
          width: double.infinity,
          decoration: BoxDecoration(
            color: AppColors.primarySoft,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Text(
            '${items.length} barang • $count pcs • ${volume.toStringAsFixed(3)} m³',
            style: const TextStyle(
              fontWeight: FontWeight.bold,
              color: AppColors.primaryDark,
            ),
          ),
        ),
        Expanded(
          child: ListView.separated(
            itemCount: items.length,
            separatorBuilder: (_, __) =>
                const Divider(height: 1, indent: 16, endIndent: 16),
            itemBuilder: (_, i) {
              final b = items[i];
              return ListTile(
                title: Text(b.nama),
                subtitle: Text(
                  '${_number(b.panjang)} × ${_number(b.lebar)} × ${_number(b.tinggi)} cm',
                ),
                trailing: Text(
                  '${b.jumlah} pcs',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = _preview;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _back();
      },
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: FractionallySizedBox(
          heightFactor: 0.9,
          child: Material(
            color: Colors.white,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
            child: SafeArea(
              top: false,
              child: Column(
                children: [
                  ListTile(
                    title: Text(
                      items == null ? 'Input massal' : 'Periksa barang',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 19,
                      ),
                    ),
                    trailing: IconButton(
                      tooltip: items == null ? 'Tutup' : 'Kembali',
                      onPressed: _back,
                      icon: Icon(
                        items == null ? Icons.close : Icons.arrow_back,
                      ),
                    ),
                  ),
                  Expanded(child: items == null ? _editor() : _list(items)),
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        if (items != null)
                          OutlinedButton(
                            onPressed: _back,
                            child: const Text('Ubah'),
                          )
                        else
                          ValueListenableBuilder<TextEditingValue>(
                            valueListenable: _text,
                            builder: (_, value, _) => value.text.isEmpty
                                ? OutlinedButton(
                                    onPressed: _paste,
                                    child: const Text('Tempel'),
                                  )
                                : const SizedBox.shrink(),
                          ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilledButton(
                            onPressed: items == null
                                ? _check
                                : () => Navigator.pop(context, items),
                            child: Text(
                              items == null
                                  ? 'Periksa daftar'
                                  : 'Tambah ${items.length} barang',
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
