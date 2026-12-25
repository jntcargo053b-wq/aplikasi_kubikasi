import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:volume_calculator/models/barang_item.dart';
import 'package:volume_calculator/app_theme.dart';
import 'package:volume_calculator/screens/pengiriman_form_sheet.dart';
import 'package:volume_calculator/services/shipment_draft.dart';
import 'package:volume_calculator/widgets/barang_form_sheet.dart';

void main() {
  Finder field(String label) => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.labelText == label,
  );
  Future<void> open(
    WidgetTester tester,
    void Function(BuildContext) show,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => show(context),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Quick entry keeps actions above keyboard and copies only dimensions',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 720);
      addTearDown(tester.view.reset);
      final items = <BarangItem>[];
      await open(tester, (context) async {
        final result = await showBarangFormSheet(
          context,
          initialName: 'Barang 1',
          showWeightField: false,
          onSaveAndAddAnother: items.add,
        );
        if (result != null) items.add(result);
      });
      tester.view.viewInsets = const FakeViewPadding(bottom: 295);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(field('Panjang')).focusNode!.hasFocus,
        isTrue,
      );
      expect(
        tester.getBottomLeft(find.text('Simpan & Lanjut')).dy,
        lessThan(425),
      );
      for (final entry in {
        'Panjang': '12,5',
        'Lebar': '20',
        'Tinggi': '30',
      }.entries) {
        await tester.enterText(field(entry.key), entry.value);
        await tester.testTextInput.receiveAction(TextInputAction.next);
        await tester.pumpAndSettle();
      }
      await tester.enterText(field('Jumlah'), '4');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(items, isEmpty);
      await tester.tap(find.text('Simpan & Lanjut'));
      await tester.pumpAndSettle();
      expect(items.single.jumlah, 4);
      await tester.ensureVisible(find.text('Salin ukuran terakhir'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Salin ukuran terakhir'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Selesai'));
      await tester.pumpAndSettle();
      expect(items.length, 2);
      expect(items.last.jumlah, 1);
      expect(items.last.panjang, 12.5);
      expect(items.last.nama, 'Barang 2');
      expect(items.last.id, isNot(items.first.id));
    },
  );
  testWidgets('New shipment restores draft and supports undo', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final draft = await ShipmentDraft.open([]);
    await open(
      tester,
      (context) => showPengirimanFormSheet(context, draft: draft),
    );
    await tester.enterText(field('Nama Pengirim'), 'Gudang A');
    await tester.ensureVisible(find.text('Tambah Barang'));
    await tester.tap(find.text('Tambah Barang'));
    await tester.pumpAndSettle();
    for (final label in ['Panjang', 'Lebar', 'Tinggi']) {
      await tester.enterText(field(label), '15');
    }
    await tester.tap(find.text('Selesai'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('Hapus Barang'));
    await tester.tap(find.byTooltip('Hapus Barang'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Urungkan'));
    await tester.tap(find.text('Urungkan'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect((await ShipmentDraft.open([])).initial!.barang.single.tinggi, 15);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Simpan draf'));
    await tester.pumpAndSettle();
    final restored = await ShipmentDraft.open([]);
    await open(
      tester,
      (context) => showPengirimanFormSheet(context, draft: restored),
    );
    expect(find.text('Melanjutkan draf pengiriman'), findsOneWidget);
    expect(find.text('Barang 1'), findsOneWidget);
    expect(restored.initial!.pengirim, 'Gudang A');
    expect(restored.initial!.barang.single.tinggi, 15);
    expect((await ShipmentDraft.open([restored.initial!])).initial, isNull);
  });

  testWidgets(
    'Photo filter keeps original indices and actions visible on a small screen',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final goods = List.generate(
        15,
        (i) => BarangItem(
          id: 'id$i',
          nama: 'Paket $i',
          panjang: 60,
          lebar: 40,
          tinggi: 35,
          jumlah: 2,
          photoPath: i == 12 ? null : 'example-$i.jpg',
        ),
      );
      await open(
        tester,
        (context) => showPengirimanFormSheet(context, initialBarang: goods),
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pumpAndSettle();
      expect(
        tester.getBottomLeft(find.text('Tambah Barang')).dy,
        lessThan(360),
      );
      expect(find.text('15 barang • 30 pcs'), findsOneWidget);
      await tester.tap(find.text('1 tanpa foto'));
      await tester.pumpAndSettle();
      expect(find.text('Paket 0'), findsNothing);
      expect(find.byTooltip('Ambil foto Paket 12'), findsOneWidget);
      await tester.ensureVisible(find.byTooltip('Hapus Barang'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Hapus Barang'));
      await tester.pumpAndSettle();
      expect(find.text('Paket 12 dihapus'), findsOneWidget);
      expect(find.text('14 barang • 28 pcs'), findsOneWidget);
      await tester.tap(find.text('Urungkan'));
      await tester.pumpAndSettle();
      expect(find.text('1 tanpa foto'), findsOneWidget);
      await tester.tap(find.text('Tambah Barang'));
      await tester.pumpAndSettle();
      expect(find.text('Salin ukuran terakhir'), findsOneWidget);
    },
  );
}
