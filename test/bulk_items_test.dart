import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:volume_calculator/app_theme.dart';
import 'package:volume_calculator/models/bulk_items.dart';
import 'package:volume_calculator/screens/pengiriman_form_sheet.dart';

void main() {
  test('Accept measurements, names, quantities and spreadsheet columns', () {
    final rows = parseBulkItems(
      'Kardus: 60 x 40 × 35 cm 2 pcs\r\n\n12,5*20*30\n5.5\t4\t3\t6',
      existingCount: 3,
    );
    expect(rows.map((b) => b.nama), ['Kardus', 'Barang 5', 'Barang 6']);
    expect(rows.map((b) => b.jumlah), [2, 1, 6]);
    expect(rows.map((b) => b.id).toSet().length, 3);
    expect(rows.first.kubikasi, closeTo(0.168, 1e-9));
    expect(rows[1].panjang, 12.5);
    expect(rows.last.panjang, 5.5);
    expect(rows.every((b) => b.photoPath == null), isTrue);
  });

  test('Reject malformed rows instead of silently importing partial data', () {
    for (final value in [
      '10x20',
      '0x2x3',
      '2x3x4x0',
      '10 20 30 2.5',
      '5x4x3pcs',
      '2x3x4x5 cm',
      'NaN 5 4',
      '2 3 4 5 6',
      '60x40x35 kg',
    ]) {
      expect(
        () => parseBulkItems('1x2x3\r\n\r\n$value', existingCount: 0),
        throwsA(
          isA<FormatException>()
              .having((e) => e.message, 'line', startsWith('Baris 3'))
              .having((e) => e.offset, 'offset', 9),
        ),
      );
    }
    expect(
      () => parseBulkItems('   ', existingCount: 0),
      throwsFormatException,
    );
  });

  testWidgets('Preview, correct and confirm on a narrow phone', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showPengirimanFormSheet(context),
              child: const Text('Mulai'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Mulai'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Input massal'));
    await tester.tap(find.text('Input massal'));
    await tester.pumpAndSettle();
    final field = find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == 'Daftar ukuran',
    );
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.enterText(field, '60x40x35x2\n50x0x25');
    await tester.tap(find.text('Periksa daftar'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Baris 2:'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(field)
          .controller!
          .selection
          .textInside(tester.widget<TextField>(field).controller!.text),
      '50x0x25',
    );
    const correct = '60x40x35x2\n50x30x25';
    await tester.enterText(field, correct);
    await tester.tap(find.text('Periksa daftar'));
    await tester.pumpAndSettle();
    expect(find.text('Periksa barang'), findsOneWidget);
    await tester.tap(find.text('Ubah'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, correct);
    await tester.tap(find.text('Periksa daftar'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tambah 2 barang'));
    await tester.pumpAndSettle();
    expect(find.text('2 barang • 3 pcs'), findsOneWidget);
    expect(find.text('2 tanpa foto'), findsOneWidget);
  });
}
