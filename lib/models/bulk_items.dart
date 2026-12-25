import 'dart:convert';

import 'package:uuid/uuid.dart';
import 'barang_item.dart';

// Accept either measurements separated by x or columns copied from a table.
final _separator = RegExp(r'\s*[x×*]\s*|\s+', caseSensitive: false);
final _measurement = RegExp(r'^\d+(?:[.,]\d+)?$');
final _quantity = RegExp(r'^\d+$');
final _pcs = RegExp(r'\s*pcs?$', caseSensitive: false);
final _cm = RegExp(r'(\d)\s*cm\b', caseSensitive: false);

/// Validates the whole list before returning anything to the shipment form.
List<BarangItem> parseBulkItems(String text, {required int existingCount}) {
  final items = <BarangItem>[];
  var lineNumber = 0;
  var offset = 0;
  var totalVolume = 0.0;
  var totalCount = 0;
  for (final raw in const LineSplitter().convert(text)) {
    lineNumber++;
    final line = raw.trim();
    if (line.isEmpty) continue;
    final start = text.indexOf(raw, offset);
    offset = start + raw.length;
    Never invalid(String message) =>
        throw FormatException('Baris $lineNumber: $message', text, start);

    final colon = line.indexOf(':');
    final name = colon < 0 ? '' : line.substring(0, colon).trim();
    final entry = line.substring(colon + 1).trim();
    final hasPcs = _pcs.hasMatch(entry);
    final parts = entry
        .replaceFirst(_pcs, '')
        .replaceAllMapped(_cm, (match) => match[1]!)
        .trim()
        .split(_separator);
    if (parts.length != 4 && (parts.length != 3 || hasPcs)) {
      invalid('Gunakan format 60 x 40 x 35 atau 60 x 40 x 35 x 2.');
    }
    if (parts.length == 4 &&
        entry.replaceFirst(_pcs, '').trim().toLowerCase().endsWith('cm')) {
      invalid('Angka keempat adalah jumlah barang. Hapus satuan cm di akhir.');
    }
    double dimension(String value) {
      final n = double.tryParse(value.replaceAll(',', '.'));
      if (!_measurement.hasMatch(value) || n == null || !n.isFinite || n <= 0) {
        invalid('Ukuran harus berupa angka positif dalam cm.');
      }
      return n;
    }

    final count = parts.length == 3 ? '1' : parts.last;
    final qty = int.tryParse(count);
    if (!_quantity.hasMatch(count) ||
        qty == null ||
        qty <= 0 ||
        totalCount + qty < totalCount) {
      invalid('Jumlah harus bilangan bulat lebih dari nol.');
    }
    final item = BarangItem(
      id: const Uuid().v4(),
      nama: name.isEmpty ? 'Barang ${existingCount + items.length + 1}' : name,
      panjang: dimension(parts[0]),
      lebar: dimension(parts[1]),
      tinggi: dimension(parts[2]),
      jumlah: qty,
    );
    totalCount += qty;
    totalVolume += item.volume;
    if (!totalVolume.isFinite || item.kubikasi <= 0) {
      invalid('Periksa ukuran dan jumlah.');
    }
    items.add(item);
  }
  if (items.isEmpty) {
    throw const FormatException('Isi minimal satu baris ukuran.');
  }
  return items;
}
