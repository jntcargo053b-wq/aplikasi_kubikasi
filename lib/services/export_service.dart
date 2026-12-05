import 'dart:isolate';
import 'dart:io';
import 'dart:typed_data';
import 'package:image/image.dart' as img;
import 'package:excel/excel.dart' as xls;
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../models/pengiriman.dart';
import '../models/report_settings.dart';

Uint8List _prepareReportImageBytes(Uint8List sourceBytes, int maxDimension, int quality) {
  final decoded = img.decodeImage(sourceBytes);
  if (decoded == null) return Uint8List(0);
  final width = decoded.width;
  final height = decoded.height;
  final max = width > height ? width : height;
  final processed = max <= maxDimension
      ? decoded
      : img.copyResize(
          decoded,
          width: (width * maxDimension / max).round(),
          height: (height * maxDimension / max).round(),
        );
  return Uint8List.fromList(img.encodeJpg(processed, quality: quality));
}

/// Runs in a worker isolate. Only the file path and small numeric parameters
/// cross the isolate boundary, so the original photo bytes stay out of the
/// main isolate heap.
Uint8List _prepareReportImageFromPath(
  String path,
  int maxDimension,
  int quality,
) {
  try {
    final bytes = File(path).readAsBytesSync();
    if (bytes.isEmpty) return Uint8List(0);
    return _prepareReportImageBytes(bytes, maxDimension, quality);
  } catch (_) {
    return Uint8List(0);
  }
}

Map<String, int> allocatePhotoQuotasRoundRobin(List<MapEntry<String, int>> counts, int maxTotal) {
  final result = <String, int>{for (final entry in counts) entry.key: 0};
  if (maxTotal <= 0) return result;
  final remaining = <String, int>{
    for (final entry in counts) entry.key: entry.value < 0 ? 0 : entry.value,
  };
  var left = maxTotal;
  while (left > 0) {
    var progress = false;
    for (final entry in counts) {
      if (left <= 0) break;
      final id = entry.key;
      if ((remaining[id] ?? 0) <= 0) continue;
      result[id] = (result[id] ?? 0) + 1;
      remaining[id] = remaining[id]! - 1;
      left--;
      progress = true;
    }
    if (!progress) break;
  }
  return result;
}

/// Layanan untuk membuat dan membagikan laporan pengiriman
/// dalam format PDF maupun Excel (.xlsx), baik per-resi maupun gabungan.
class ExportService {
  final _tanggalFmt = DateFormat('dd/MM/yyyy');
  final _waktuFmt = DateFormat('dd/MM/yyyy HH:mm');

  static const int _maxEmbeddedPhotos = 60;

  /// PDF keeps embedded images alive until doc.save(), so use a smaller
  /// profile as the number of planned photos increases.
  _PhotoProfile _photoProfile(int plannedPhotos) {
    if (plannedPhotos <= 12) return const _PhotoProfile(1000, 78);
    if (plannedPhotos <= 30) return const _PhotoProfile(800, 72);
    return const _PhotoProfile(640, 68);
  }

  String _fmtNum(double value) {
    if (value == value.roundToDouble()) return value.toInt().toString();
    return value.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }

  String _sanitize(String value) {
    final cleaned = value.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '-');
    return cleaned.isEmpty ? 'pengiriman' : cleaned;
  }

  Future<Directory> _tempDir() async {
    final dir = await getTemporaryDirectory();
    final reportDir = Directory('${dir.path}/reports');
    if (!await reportDir.exists()) {
      await reportDir.create(recursive: true);
    }
    return reportDir;
  }

  Future<File> generatePdf(Pengiriman p, {ReportSettings settings = const ReportSettings()}) async =>
      (await _buildPdf(p, settings)).file;

  /// Header export: logo, nama perusahaan, alamat perusahaan, judul laporan.
  /// Judul laporan mengikuti pengaturan header dan memiliki fallback aman.
  Future<pw.MemoryImage?> _loadReportLogo(ReportSettings settings) async {
    final path = settings.logoPath?.trim();
    if (path == null || path.isEmpty) return null;
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      final docs = await getApplicationDocumentsDirectory();
      final resolvedFile = await file.resolveSymbolicLinks();
      final resolvedRoot =
          await Directory('${docs.path}/report_header').resolveSymbolicLinks();
      final normalizedFile = _normalizePath(resolvedFile);
      final normalizedRoot = _normalizePath(resolvedRoot);
      final owned = normalizedFile == normalizedRoot ||
          normalizedFile.startsWith('$normalizedRoot/');
      if (!owned) return null;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;
      return pw.MemoryImage(bytes);
    } catch (_) {
      return null;
    }
  }

  String _normalizePath(String path) {
    var value = path.trim().replaceAll('\\\\', '/');
    while (value.contains('//')) {
      value = value.replaceAll('//', '/');
    }
    if (value.length > 1 && value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  List<pw.Widget> _headerLines(ReportSettings settings, String defaultTitle, pw.MemoryImage? logo) {
    final company = settings.companyName.trim();
    final address = settings.headerNote.trim();
    final configuredTitle = settings.reportTitle.trim();
    final reportTitle = configuredTitle.isNotEmpty ? configuredTitle : defaultTitle;
    final companyStyle = pw.TextStyle(
      fontSize: company.isNotEmpty ? 16 : 18,
      fontWeight: pw.FontWeight.bold,
    );
    final addressStyle = const pw.TextStyle(
      fontSize: 9,
      color: PdfColor.fromInt(0xFF64748B),
    );
    final reportTitleStyle = pw.TextStyle(
      fontSize: 9,
      fontWeight: pw.FontWeight.bold,
      color: PdfColor.fromInt(0xFF475569),
    );

    final content = <pw.Widget>[];
    if (company.isNotEmpty) content.add(pw.Text(company, style: companyStyle));
    if (address.isNotEmpty) {
      content.add(pw.SizedBox(height: 2));
      content.add(pw.Text(address, style: addressStyle));
    }
    content.add(pw.SizedBox(height: 2));
    content.add(pw.Text(reportTitle, style: reportTitleStyle));

    if (logo == null) return content;
    return [
      pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          pw.Container(
            width: 52,
            height: 52,
            margin: const pw.EdgeInsets.only(right: 10),
            child: pw.Image(logo, fit: pw.BoxFit.contain),
          ),
          pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: content,
            ),
          ),
        ],
      ),
    ];
  }

  pw.Widget _reportFooter(pw.Context context) => pw.Align(
        alignment: pw.Alignment.centerRight,
        child: pw.Text('Halaman ${context.pageNumber}', style: const pw.TextStyle(fontSize: 8, color: PdfColor.fromInt(0xFF64748B))),
      );

  pw.Widget _photoCard(_PhotoData photo, int number) => pw.Container(
        width: 250,
        padding: const pw.EdgeInsets.all(6),
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: const PdfColor.fromInt(0xFFCBD5E1)),
          borderRadius: pw.BorderRadius.circular(5),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Container(height: 145, width: double.infinity, child: pw.Image(photo.image, fit: pw.BoxFit.contain)),
            pw.SizedBox(height: 5),
            pw.Text('Dokumentasi $number', style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 2),
            pw.Text(photo.itemName, style: const pw.TextStyle(fontSize: 8)),
          ],
        ),
      );

  pw.Widget _photoSection({
    required List<_PhotoData> photos,
    required String title,
    required String resi,
    required String pengirim,
    required String noTelepon,
    required String kotaKabupaten,
    required String kecamatan,
    required DateTime tanggal,
  }) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(title, style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 3),
          pw.Text('Resi: $resi', style: const pw.TextStyle(fontSize: 9)),
          pw.Text('Pengirim: $pengirim', style: const pw.TextStyle(fontSize: 9)),
          pw.Text('No. Telepon: $noTelepon', style: const pw.TextStyle(fontSize: 9)),
          pw.Text('Kota/Kab. Tujuan: $kotaKabupaten', style: const pw.TextStyle(fontSize: 9)),
          pw.Text('Kecamatan Tujuan: $kecamatan', style: const pw.TextStyle(fontSize: 9)),
          pw.Text('Tanggal: ${_tanggalFmt.format(tanggal)}', style: const pw.TextStyle(fontSize: 9)),
          pw.SizedBox(height: 8),
          pw.Divider(thickness: 0.7),
          pw.SizedBox(height: 8),
          pw.Wrap(
            spacing: 8,
            runSpacing: 10,
            children: [for (var i = 0; i < photos.length; i++) _photoCard(photos[i], i + 1)],
          ),
        ],
      );

  Future<({File file, bool hasPhotos})> _buildPdf(Pengiriman p, ReportSettings settings) async {
    final doc = pw.Document();
    final logo = await _loadReportLogo(settings);
    final availablePhotos =
        p.barang.where((b) => b.photoPath?.trim().isNotEmpty == true).length;
    final plannedPhotos =
        availablePhotos < _maxEmbeddedPhotos ? availablePhotos : _maxEmbeddedPhotos;
    final loaded = await _loadPhotos(
      p,
      limit: _maxEmbeddedPhotos,
      profile: _photoProfile(plannedPhotos),
    );
    final photos = loaded.photos;
    final headers = ['No', 'Nama Barang', 'Jml', 'P×L×T (cm)', 'Berat (kg)', 'Volume', 'Kubikasi (m³)'];
    final rows = [
      for (var i = 0; i < p.barang.length; i++)
        [
          '${i + 1}', p.barang[i].nama, p.barang[i].jumlah.toString(),
          '${_fmtNum(p.barang[i].panjang)}×${_fmtNum(p.barang[i].lebar)}×${_fmtNum(p.barang[i].tinggi)}',
          p.beratGlobal == null ? p.barang[i].totalBerat.toStringAsFixed(2) : '-', p.barang[i].volume.toStringAsFixed(2), p.barang[i].kubikasi.toStringAsFixed(3),
        ],
    ];

    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(28),
      footer: _reportFooter,
      header: (context) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        ..._headerLines(settings, 'Laporan Kubikasi Pengiriman', logo),
        pw.SizedBox(height: 4), pw.Divider(thickness: 1),
      ]),
      build: (context) => [
        pw.SizedBox(height: 4),
        _infoRow('Nomor Resi', p.nomorResi), _infoRow('Pengirim', p.pengirim), _infoRow('Nama Penerima', p.namaPenerima),
        _infoRow('No. Telepon', p.noTelepon),
        _infoRow('Tanggal', _tanggalFmt.format(p.tanggal)), _infoRow('Kota/Kab. Tujuan', p.kotaKabupaten), _infoRow('Kecamatan Tujuan', p.kecamatan), _infoRow('Jumlah Jenis Barang', '${p.barang.length}'),
        pw.SizedBox(height: 14),
        pw.TableHelper.fromTextArray(
          headers: headers, data: rows,
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 10),
          cellStyle: const pw.TextStyle(fontSize: 9.5),
          headerDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFE2E8F0)),
          cellAlignment: pw.Alignment.centerLeft,
          columnWidths: const {0: pw.FixedColumnWidth(24), 1: pw.FlexColumnWidth(2.2), 2: pw.FlexColumnWidth(0.8), 3: pw.FlexColumnWidth(1.6), 4: pw.FlexColumnWidth(1.1), 5: pw.FlexColumnWidth(1.1), 6: pw.FlexColumnWidth(1.2)},
          border: pw.TableBorder.all(color: const PdfColor.fromInt(0xFFCBD5E1), width: 0.5),
        ),
        pw.SizedBox(height: 16),
        pw.Container(
          padding: const pw.EdgeInsets.all(10),
          decoration: pw.BoxDecoration(border: pw.Border.all(color: const PdfColor.fromInt(0xFF2563EB), width: 1), borderRadius: pw.BorderRadius.circular(4)),
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.Text('RINGKASAN TOTAL', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)), pw.SizedBox(height: 6),
            _totalRow('Total Jumlah Barang', '${p.totalJumlah}'), _totalRow('Total Berat', '${p.totalBerat.toStringAsFixed(2)} kg'),
            _totalRow('Total Volume', p.totalVolume.toStringAsFixed(2)), _totalRow('Total Kubikasi', '${p.totalKubikasi.toStringAsFixed(3)} m³'),
          ]),
        ),
        pw.SizedBox(height: 18),
        pw.Text('Dicetak: ${_waktuFmt.format(DateTime.now())}', style: const pw.TextStyle(fontSize: 8, color: PdfColor.fromInt(0xFF64748B))),
      ],
    ));

    if (photos.isNotEmpty) {
      doc.addPage(pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        footer: _reportFooter,
        header: (context) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          ..._headerLines(settings, 'Laporan Kubikasi Pengiriman', logo),
          pw.SizedBox(height: 4), pw.Divider(thickness: 1),
        ]),
        build: (context) => [
          _photoSection(photos: photos, title: 'DOKUMENTASI FOTO', resi: p.nomorResi, pengirim: p.pengirim, noTelepon: p.noTelepon, kotaKabupaten: p.kotaKabupaten, kecamatan: p.kecamatan, tanggal: p.tanggal),
          if (loaded.truncated) pw.Padding(
            padding: const pw.EdgeInsets.only(top: 8),
            child: pw.Text('Catatan: hanya $_maxEmbeddedPhotos foto pertama yang disertakan agar ukuran file tetap aman.', style: pw.TextStyle(fontSize: 8, fontStyle: pw.FontStyle.italic, color: const PdfColor.fromInt(0xFF64748B))),
          ),
        ],
      ));
    }

    final dir = await _tempDir();
    final file = File('${dir.path}/Laporan_${_sanitize(p.nomorResi)}.pdf');
    await file.writeAsBytes(await doc.save());
    return (file: file, hasPhotos: photos.isNotEmpty);
  }

  Future<File> generateCombinedPdf(List<Pengiriman> items, {ReportSettings settings = const ReportSettings()}) async =>
      (await _buildCombinedPdf(items, settings)).file;

  Future<({File file, bool hasPhotos})> _buildCombinedPdf(List<Pengiriman> items, ReportSettings settings) async {
    if (items.isEmpty) throw ArgumentError('Tidak ada pengiriman untuk dibagikan.');
    final doc = pw.Document();
    final logo = await _loadReportLogo(settings);
    final sorted = List<Pengiriman>.from(items);
    final totalJumlah = sorted.fold<int>(0, (s, p) => s + p.totalJumlah);
    final totalBerat = sorted.fold<double>(0, (s, p) => s + p.totalBerat);
    final totalVolume = sorted.fold<double>(0, (s, p) => s + p.totalVolume);
    final totalKubikasi = sorted.fold<double>(0, (s, p) => s + p.totalKubikasi);
    final photoQuotas = await _allocatePhotoQuotas(sorted, _maxEmbeddedPhotos);
    final plannedPhotos = photoQuotas.values.fold<int>(0, (sum, count) => sum + count);
    final photoProfile = _photoProfile(plannedPhotos);
    var anyTruncated = false;
    var totalEmbedded = 0;

    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4, margin: const pw.EdgeInsets.all(28), footer: _reportFooter,
      header: (context) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        ..._headerLines(settings, 'Rekap Laporan Kubikasi Pengiriman', logo), pw.SizedBox(height: 4),
        pw.Text('Jumlah pengiriman: ${sorted.length}', style: const pw.TextStyle(fontSize: 9, color: PdfColor.fromInt(0xFF64748B))), pw.Divider(thickness: 1),
      ]),
      build: (context) => [
        pw.SizedBox(height: 4),
        pw.TableHelper.fromTextArray(
          headers: const ['No', 'Tanggal', 'Resi', 'Pengirim', 'Penerima', 'No. Telepon', 'Kota/Kab. Tujuan', 'Kecamatan Tujuan', 'Barang', 'Berat (kg)', 'Kubikasi (m³)'],
          data: [for (var i = 0; i < sorted.length; i++) ['${i + 1}', _tanggalFmt.format(sorted[i].tanggal), sorted[i].nomorResi, sorted[i].pengirim, sorted[i].namaPenerima, sorted[i].noTelepon, sorted[i].kotaKabupaten, sorted[i].kecamatan, '${sorted[i].totalJumlah}', sorted[i].totalBerat.toStringAsFixed(2), sorted[i].totalKubikasi.toStringAsFixed(3)]],
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 8), cellStyle: const pw.TextStyle(fontSize: 7.5),
          headerDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFE2E8F0)), border: pw.TableBorder.all(color: const PdfColor.fromInt(0xFFCBD5E1), width: 0.5),
        ),
        pw.SizedBox(height: 12),
        pw.Container(
          padding: const pw.EdgeInsets.all(10),
          decoration: pw.BoxDecoration(border: pw.Border.all(color: const PdfColor.fromInt(0xFF2563EB), width: 1), borderRadius: pw.BorderRadius.circular(4)),
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.Text('TOTAL GABUNGAN', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 11)), pw.SizedBox(height: 6),
            _totalRow('Total Pengiriman', '${sorted.length}'), _totalRow('Total Jumlah Barang', '$totalJumlah'),
            _totalRow('Total Berat', '${totalBerat.toStringAsFixed(2)} kg'), _totalRow('Total Volume', totalVolume.toStringAsFixed(2)),
            _totalRow('Total Kubikasi', '${totalKubikasi.toStringAsFixed(3)} m³'),
          ]),
        ),
      ],
    ));

    for (final shipment in sorted) {
      final quota = photoQuotas[shipment.id] ?? 0;
      if (quota <= 0) continue;
      final available = shipment.barang
          .where((b) => b.photoPath?.trim().isNotEmpty == true)
          .length;
      final loaded = await _loadPhotos(
        shipment,
        limit: quota,
        profile: photoProfile,
      );
      final photos = loaded.photos;
      totalEmbedded += photos.length;
      if (loaded.truncated || quota < available) anyTruncated = true;
      if (photos.isEmpty) continue;
      doc.addPage(pw.MultiPage(
        pageFormat: PdfPageFormat.a4, margin: const pw.EdgeInsets.all(28), footer: _reportFooter,
        header: (context) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          ..._headerLines(settings, 'Rekap Laporan Kubikasi Pengiriman', logo), pw.SizedBox(height: 4), pw.Divider(thickness: 1),
        ]),
        build: (context) => [
          _photoSection(photos: photos, title: 'DOKUMENTASI FOTO', resi: shipment.nomorResi, pengirim: shipment.pengirim, noTelepon: shipment.noTelepon, kotaKabupaten: shipment.kotaKabupaten, kecamatan: shipment.kecamatan, tanggal: shipment.tanggal),
        ],
      ));
    }

    if (anyTruncated) {
      doc.addPage(pw.Page(
        pageFormat: PdfPageFormat.a4, margin: const pw.EdgeInsets.all(28),
        build: (context) => pw.Text('Catatan: dokumentasi foto dibatasi maksimal $_maxEmbeddedPhotos foto pada laporan gabungan.', style: const pw.TextStyle(fontSize: 9)),
      ));
    }

    final dir = await _tempDir();
    final file = File('${dir.path}/Rekap_Laporan_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.pdf');
    await file.writeAsBytes(await doc.save());
    return (file: file, hasPhotos: totalEmbedded > 0);
  }

  /// Writes label/value pairs with numeric values so totals stay usable in
  /// Excel (sum, pivot, charts) instead of being embedded in text.
  void _writeTotals(xls.Sheet sheet, int startRow, List<(String, num)> totals) {
    var row = startRow;
    for (final (label, value) in totals) {
      sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row)).value =
          xls.TextCellValue(label);
      sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: row)).value =
          value is int ? xls.IntCellValue(value) : xls.DoubleCellValue(value.toDouble());
      row++;
    }
  }

  /// createExcel() always adds an empty 'Sheet1'; remove it so the report
  /// sheet is the only/first sheet.
  void _dropDefaultSheet(xls.Excel excel, String keep) {
    if (keep != 'Sheet1' && excel.tables.containsKey('Sheet1')) {
      excel.delete('Sheet1');
    }
    excel.setDefaultSheet(keep);
  }

  Future<File> generateExcel(Pengiriman p, {ReportSettings settings = const ReportSettings()}) async {
    final excel = xls.Excel.createExcel();
    final sheet = excel['Laporan'];
    var row = 0;
    final company = settings.companyName.trim();
    final address = settings.headerNote.trim();
    final configuredTitle = settings.reportTitle.trim();
    final reportTitle = configuredTitle.isNotEmpty ? configuredTitle : 'Laporan Kubikasi Pengiriman';
    if (company.isNotEmpty) sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row++)).value = xls.TextCellValue(company);
    if (address.isNotEmpty) sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row++)).value = xls.TextCellValue(address);
    sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row++)).value = xls.TextCellValue(reportTitle);
    sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row++)).value = xls.TextCellValue('Nomor Resi: ${p.nomorResi}');
    sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row++)).value = xls.TextCellValue('Pengirim: ${p.pengirim}');
    sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row++)).value = xls.TextCellValue('Nama Penerima: ${p.namaPenerima}');
    sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row++)).value = xls.TextCellValue('No. Telepon: ${p.noTelepon}');
    sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row++)).value = xls.TextCellValue('Tanggal: ${_tanggalFmt.format(p.tanggal)}');
    sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row++)).value = xls.TextCellValue('Kota/Kab. Tujuan: ${p.kotaKabupaten}');
    sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row++)).value = xls.TextCellValue('Kecamatan Tujuan: ${p.kecamatan}');
    row++;
    final headers = ['No', 'Nama Barang', 'Jumlah', 'Panjang (cm)', 'Lebar (cm)', 'Tinggi (cm)', 'Berat/unit (kg)', 'Total Berat (kg)', 'Volume', 'Kubikasi (m³)'];
    for (var i = 0; i < headers.length; i++) {
      sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: i, rowIndex: row)).value = xls.TextCellValue(headers[i]);
    }
    row++;
    for (var i = 0; i < p.barang.length; i++) {
      final b = p.barang[i];
      final values = [i + 1, b.nama, b.jumlah, b.panjang, b.lebar, b.tinggi, p.beratGlobal == null ? b.berat : null, p.beratGlobal == null ? b.totalBerat : null, b.volume, b.kubikasi];
      for (var j = 0; j < values.length; j++) {
        final value = values[j];
        if (value == null) continue; // leave the cell empty (no '-' text in numeric columns)
        final cell = sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: j, rowIndex: row));
        if (value is int) {
          cell.value = xls.IntCellValue(value);
        } else if (value is double) {
          cell.value = xls.DoubleCellValue(value);
        } else {
          cell.value = xls.TextCellValue(value.toString());
        }
        // Keep weight cells numeric while consistently displaying two decimals.
        if (j == 6 || j == 7) {
          cell.cellStyle = xls.CellStyle(
            numberFormat: xls.NumFormat.custom(formatCode: '0.00'),
          );
        }
      }
      row++;
    }
    row++;
    _writeTotals(sheet, row, [
      ('TOTAL JUMLAH BARANG', p.totalJumlah),
      ('TOTAL BERAT (kg)', p.totalBerat),
      ('TOTAL VOLUME', p.totalVolume),
      ('TOTAL KUBIKASI (m³)', p.totalKubikasi),
    ]);
    _dropDefaultSheet(excel, 'Laporan');
    final bytes = excel.encode();
    if (bytes == null) throw StateError('Gagal membuat file Excel.');
    final dir = await _tempDir();
    final file = File('${dir.path}/Laporan_${_sanitize(p.nomorResi)}.xlsx');
    await file.writeAsBytes(bytes);
    return file;
  }

  Future<File> generateCombinedExcel(List<Pengiriman> items, {ReportSettings settings = const ReportSettings()}) async {
    if (items.isEmpty) throw ArgumentError('Tidak ada pengiriman untuk dibagikan.');
    final excel = xls.Excel.createExcel();
    final sheet = excel['Rekap'];
    var row = 0;
    final company = settings.companyName.trim();
    final address = settings.headerNote.trim();
    final configuredTitle = settings.reportTitle.trim();
    final reportTitle = configuredTitle.isNotEmpty ? configuredTitle : 'Rekap Laporan Kubikasi Pengiriman';
    if (company.isNotEmpty) sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row++)).value = xls.TextCellValue(company);
    if (address.isNotEmpty) sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row++)).value = xls.TextCellValue(address);
    sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row++)).value = xls.TextCellValue(reportTitle);
    row++;
    final headers = ['No', 'Tanggal', 'Resi', 'Pengirim', 'Penerima', 'No. Telepon', 'Kota/Kab. Tujuan', 'Kecamatan Tujuan', 'Jumlah Barang', 'Berat (kg)', 'Volume', 'Kubikasi (m³)'];
    for (var i = 0; i < headers.length; i++) {
      sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: i, rowIndex: row)).value = xls.TextCellValue(headers[i]);
    }
    row++;
    var totalJumlah = 0;
    var totalBerat = 0.0;
    var totalVolume = 0.0;
    var totalKubikasi = 0.0;
    for (var i = 0; i < items.length; i++) {
      final p = items[i];
      final values = [i + 1, _tanggalFmt.format(p.tanggal), p.nomorResi, p.pengirim, p.namaPenerima, p.noTelepon, p.kotaKabupaten, p.kecamatan, p.totalJumlah, p.totalBerat, p.totalVolume, p.totalKubikasi];
      for (var j = 0; j < values.length; j++) {
        final value = values[j];

        final cell = sheet.cell(xls.CellIndex.indexByColumnRow(columnIndex: j, rowIndex: row));
        if (value is int) {
          cell.value = xls.IntCellValue(value);
        } else if (value is double) {
          cell.value = xls.DoubleCellValue(value);
        } else {
          cell.value = xls.TextCellValue(value.toString());
        }
        // Weight column remains numeric and always shows two decimal places.
        if (j == 8) {
          cell.cellStyle = xls.CellStyle(
            numberFormat: xls.NumFormat.custom(formatCode: '0.00'),
          );
        }
      }
      row++;
      totalJumlah += p.totalJumlah;
      totalBerat += p.totalBerat;
      totalVolume += p.totalVolume;
      totalKubikasi += p.totalKubikasi;
    }
    row++;
    _writeTotals(sheet, row, [
      ('TOTAL PENGIRIMAN', items.length),
      ('TOTAL JUMLAH BARANG', totalJumlah),
      ('TOTAL BERAT (kg)', totalBerat),
      ('TOTAL VOLUME', totalVolume),
      ('TOTAL KUBIKASI (m³)', totalKubikasi),
    ]);
    _dropDefaultSheet(excel, 'Rekap');
    final bytes = excel.encode();
    if (bytes == null) throw StateError('Gagal membuat file Excel gabungan.');
    final dir = await _tempDir();
    final file = File('${dir.path}/Rekap_Laporan_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.xlsx');
    await file.writeAsBytes(bytes);
    return file;
  }

  Future<void> sharePdf(Pengiriman p, {ReportSettings settings = const ReportSettings()}) async {
    final file = await generatePdf(p, settings: settings);
    await Share.shareXFiles([XFile(file.path)], text: 'Laporan kubikasi ${p.nomorResi}');
  }

  Future<void> shareExcel(Pengiriman p, {ReportSettings settings = const ReportSettings()}) async {
    final file = await generateExcel(p, settings: settings);
    await Share.shareXFiles([XFile(file.path)], text: 'Laporan kubikasi ${p.nomorResi}');
  }

  Future<void> shareCombinedPdf(List<Pengiriman> items, {ReportSettings settings = const ReportSettings()}) async {
    final file = await generateCombinedPdf(items, settings: settings);
    await Share.shareXFiles([XFile(file.path)], text: 'Rekap laporan kubikasi (${items.length} pengiriman)');
  }

  Future<void> shareCombinedExcel(List<Pengiriman> items, {ReportSettings settings = const ReportSettings()}) async {
    final file = await generateCombinedExcel(items, settings: settings);
    await Share.shareXFiles([XFile(file.path)], text: 'Rekap laporan kubikasi (${items.length} pengiriman)');
  }

  Future<_LoadedPhotos> _loadPhotos(
    Pengiriman p, {
    required int limit,
    required _PhotoProfile profile,
  }) async {
    if (limit <= 0) return const _LoadedPhotos(photos: [], truncated: false);
    final result = <_PhotoData>[];
    for (final item in p.barang) {
      final path = item.photoPath;
      if (path == null || path.isEmpty) continue;
      if (result.length >= limit) {
        return _LoadedPhotos(photos: result, truncated: true);
      }
      final file = File(path);
      if (!await file.exists()) continue;
      try {
        final encoded = await Isolate.run(
          () => _prepareReportImageFromPath(
            path,
            profile.dimension,
            profile.quality,
          ),
        );
        if (encoded.isEmpty) continue;
        result.add(_PhotoData(
          image: pw.MemoryImage(encoded),
          itemName: item.nama,
        ));
      } catch (_) {}
    }
    var totalAvailable = 0;
    for (final item in p.barang) {
      if (item.photoPath != null && item.photoPath!.isNotEmpty) totalAvailable++;
    }
    return _LoadedPhotos(photos: result, truncated: totalAvailable > result.length);
  }

  Future<Map<String, int>> _allocatePhotoQuotas(List<Pengiriman> items, int maxTotal) async {
    return allocatePhotoQuotasRoundRobin(
      items
          .map((item) => MapEntry(
                item.id,
                item.barang
                    .where((b) => b.photoPath?.trim().isNotEmpty == true)
                    .length,
              ))
          .toList(),
      maxTotal,
    );
  }

  pw.Widget _infoRow(String label, String value) => pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 3),
        child: pw.Row(children: [
          pw.SizedBox(width: 115, child: pw.Text(label, style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9))),
          pw.Expanded(child: pw.Text(value, style: const pw.TextStyle(fontSize: 9))),
        ]),
      );

  pw.Widget _totalRow(String label, String value) => pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 3),
        child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
          pw.Text(label, style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
          pw.Text(value, style: const pw.TextStyle(fontSize: 9)),
        ]),
      );
}

class _PhotoProfile {
  final int dimension;
  final int quality;
  const _PhotoProfile(this.dimension, this.quality);
}

class _PhotoData {
  final pw.MemoryImage image;
  final String itemName;
  const _PhotoData({required this.image, required this.itemName});
}

class _LoadedPhotos {
  final List<_PhotoData> photos;
  final bool truncated;
  const _LoadedPhotos({required this.photos, required this.truncated});
}
