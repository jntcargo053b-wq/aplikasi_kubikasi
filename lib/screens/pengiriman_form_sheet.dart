import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import '../app_theme.dart';
import '../models/barang_item.dart';
import '../models/pengiriman.dart';
import '../services/indonesia_region_service.dart';
import '../services/photo_storage_service.dart';
import '../services/shipment_draft.dart';
import '../services/storage_service.dart';
import '../widgets/barang_form_sheet.dart';
import '../widgets/bulk_items_sheet.dart';
import 'barcode_scanner_screen.dart';

Future<Pengiriman?> showPengirimanFormSheet(
  BuildContext context, {
  Pengiriman? existing,
  List<BarangItem>? initialBarang,
  Pengiriman? duplicateFrom,
  ShipmentDraft? draft,
}) =>
    showModalBottomSheet<Pengiriman>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _PengirimanForm(draft: draft, existing: existing, initialBarang: initialBarang, duplicateFrom: duplicateFrom),
    );

class _PengirimanForm extends StatefulWidget {
  final Pengiriman? existing;
  final List<BarangItem>? initialBarang;
  final Pengiriman? duplicateFrom;
  final ShipmentDraft? draft;
  const _PengirimanForm({this.draft, this.existing, this.initialBarang, this.duplicateFrom});

  @override
  State<_PengirimanForm> createState() => _PengirimanFormState();
}

class _PengirimanFormState extends State<_PengirimanForm> with WidgetsBindingObserver {
  Timer? _draftTimer;
  bool _draftFailed = false;
  bool _discarded = false;
  bool _keepingDraft = false;
  (int, BarangItem)? _removed;
  bool _missingOnly = false;

  bool _needsPhoto(BarangItem item) => item.photoPath?.trim().isNotEmpty != true;

  void _toggleMissing() {
    FocusScope.of(context).unfocus();
    setState(() => _missingOnly = !_missingOnly);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _barangKey.currentContext;
      if (mounted && target != null) {
        Scrollable.ensureVisible(target, duration: const Duration(milliseconds: 240));
      }
    });
  }

  Pengiriman? get _source => widget.existing ?? widget.duplicateFrom ?? widget.draft?.initial;

  void _draftChanged() {
    if (widget.draft == null || _saved || _discarded) return;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 350), _writeDraft);
  }

  Future<bool> _writeDraft() async {
    _draftTimer?.cancel();
    final draft = widget.draft;
    if (draft == null || _discarded || _saved) return false;
    var ok = false;
    try {
      ok = await draft.write(_shipment(), _beratGlobalController.text);
    } catch (_) {
      ok = false;
    }
    final failed = !ok;
    if (mounted && !_saved && _draftFailed != failed) {
      setState(() => _draftFailed = failed);
    }
    return ok;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive && _hasChanges) _writeDraft();
  }

  late final TextEditingController _pengirim;
  late final TextEditingController _namaPenerima;
  late final TextEditingController _beratGlobalController;
  late final TextEditingController _noTelepon;
  late final TextEditingController _resi;
  late DateTime _tanggal;
  late List<BarangItem> _barang;
  late final Set<String> _originalPhotoPaths;
  final Set<String> _sessionPhotoPaths = {};
  List<String> _savedSenders = const [];
  Map<String, String> _senderPhones = const {};
  List<Pengiriman> _savedShipments = const [];
  List<BarangItem> _savedBarangTemplates = const [];

  List<IndonesiaRegion> _kotaKabupaten = const [];
  List<IndonesiaRegion> _kecamatan = const [];
  IndonesiaRegion? _selectedKotaKabupaten;
  IndonesiaRegion? _selectedKecamatan;
  bool _loadingWilayah = true;
  bool _loadingKecamatan = false;
  bool _saved = false;
  bool _busy = false;
  late bool _useGlobalWeight;
  String? _wilayahError;
  String? _resiError;
  String? _pengirimError;
  String? _kotaError;
  String? _kecamatanError;
  String? _barangError;
  late final FocusNode _resiFocus;
  final ScrollController _formScrollController = ScrollController();
  final GlobalKey _pengirimKey = GlobalKey();
  final GlobalKey _kotaKey = GlobalKey();
  final GlobalKey _kecamatanKey = GlobalKey();
  final GlobalKey _resiKey = GlobalKey();
  final GlobalKey _barangKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    final e = _source;
    _pengirim = TextEditingController(text: e?.pengirim ?? '');
    _namaPenerima = TextEditingController(text: e?.namaPenerima ?? '');
    _beratGlobalController = TextEditingController(
      text: e?.beratGlobal == null ? '' : _formatNumber(e!.beratGlobal!),
    );
    _useGlobalWeight = e?.beratGlobal != null ||
        (widget.existing == null && widget.initialBarang == null);
    _noTelepon = TextEditingController(text: e?.noTelepon ?? '');
    _resi = TextEditingController(text: widget.duplicateFrom != null ? '' : (e?.nomorResi ?? ''));
    _resiFocus = FocusNode();
    _tanggal = widget.duplicateFrom != null ? DateTime.now() : (e?.tanggal ?? DateTime.now());
    _barang = e?.barang.map((x) => x.copyWith(clearPhoto: widget.duplicateFrom != null)).toList() ??
        widget.initialBarang?.map((x) => x.copyWith()).toList() ??
        [];
    _originalPhotoPaths = _barang
        .map((b) => b.photoPath)
        .whereType<String>()
        .where((p) => p.isNotEmpty)
        .toSet();
    if (widget.draft != null) {
      WidgetsBinding.instance.addObserver(this);
      if (widget.draft!.initial != null) {
        _useGlobalWeight = e!.beratGlobal != null;
        _beratGlobalController.text = widget.draft!.weightText;
        _sessionPhotoPaths.addAll(_originalPhotoPaths);
      }
      for (final field in [_pengirim, _namaPenerima, _noTelepon, _resi, _beratGlobalController]) {
        field.addListener(_draftChanged);
      }
    }
    _loadWilayah();
    _loadSavedSenders();
  }

  String _date(DateTime d) => DateFormat('dd/MM/yyyy').format(d);
  String _formatNumber(double value) => value == value.roundToDouble() ? value.toInt().toString() : value.toString();
  double? get _globalWeight => _beratGlobalController.text.trim().isEmpty
      ? null
      : double.tryParse(_beratGlobalController.text.trim().replaceAll(',', '.'));

  bool _sameBarang(BarangItem a, BarangItem b) =>
      a.id == b.id &&
      a.nama.trim() == b.nama.trim() &&
      a.jumlah == b.jumlah &&
      a.panjang == b.panjang &&
      a.lebar == b.lebar &&
      a.tinggi == b.tinggi &&
      a.berat == b.berat &&
      a.photoPath == b.photoPath;

  bool get _barangChanged {
    final original = widget.existing?.barang;
    if (original == null || original.length != _barang.length) return true;
    for (var i = 0; i < _barang.length; i++) {
      if (!_sameBarang(_barang[i], original[i])) return true;
    }
    return false;
  }

  bool get _hasChanges => widget.existing != null
      ? _resi.text.trim() != widget.existing!.nomorResi.trim() ||
          _pengirim.text.trim() != widget.existing!.pengirim.trim() ||
          _namaPenerima.text.trim() != widget.existing!.namaPenerima.trim() ||
          _useGlobalWeight != (widget.existing!.beratGlobal != null) ||
          _beratGlobalController.text.trim() != (widget.existing!.beratGlobal == null ? '' : _formatNumber(widget.existing!.beratGlobal!)) ||
          _noTelepon.text.trim() != widget.existing!.noTelepon.trim() ||
          _tanggal.year != widget.existing!.tanggal.year ||
          _tanggal.month != widget.existing!.tanggal.month ||
          _tanggal.day != widget.existing!.tanggal.day ||
          _barangChanged ||
          (_selectedKotaKabupaten?.name ?? '') != widget.existing!.kotaKabupaten ||
          (_selectedKecamatan?.name ?? '') != widget.existing!.kecamatan
      : _resi.text.trim().isNotEmpty || _pengirim.text.trim().isNotEmpty ||
          _namaPenerima.text.trim().isNotEmpty || _beratGlobalController.text.trim().isNotEmpty ||
          _noTelepon.text.trim().isNotEmpty || _barang.isNotEmpty ||
          _selectedKotaKabupaten != null || _selectedKecamatan != null;

  Future<void> _confirmDiscard() async {
    if (!_hasChanges || !mounted) { Navigator.pop(context); return; }
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Buang perubahan?'),
        content: const Text('Isian pengiriman yang belum disimpan akan hilang.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Tetap di sini')),
          if (widget.draft != null)
            TextButton(onPressed: () async {
              if (await _writeDraft() && dialogContext.mounted) {
                _keepingDraft = true;
                Navigator.pop(dialogContext, true);
              } else if (dialogContext.mounted) {
                Navigator.pop(dialogContext, false);
              }
            }, child: const Text('Simpan draf')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Buang')),
        ],
      ),
    );
    if (discard == true && mounted) {
      _draftTimer?.cancel();
      _discarded = !_keepingDraft;
      if (_discarded) await widget.draft?.clear();
      if (mounted) Navigator.pop(context);
    }
  }

  void _validateResi(String value) {
    final resi = value.trim().toLowerCase();
    if (resi.isEmpty) {
      setState(() => _resiError = null);
      return;
    }
    final duplicate = _savedShipments.any((item) =>
        item.id != widget.existing?.id && item.nomorResi.trim().toLowerCase() == resi);
    setState(() => _resiError = duplicate ? 'Nomor resi sudah digunakan.' : null);
  }

  Future<void> _loadSavedSenders() async {
    try {
      final items = await StorageService().loadPengiriman();
      final names = <String>{};
      final phones = <String, String>{};
      final templates = <String, BarangItem>{};
      final templateUsage = <String, int>{};
      for (final item in items) {
        final name = item.pengirim.trim();
        if (name.isNotEmpty) {
          names.add(name);
          final phone = item.noTelepon.trim();
          if (phone.isNotEmpty) phones[name.toLowerCase()] = phone;
        }
        for (final itemBarang in item.barang) {
          final key = '${itemBarang.nama.trim().toLowerCase()}|${itemBarang.panjang}|${itemBarang.lebar}|${itemBarang.tinggi}|${itemBarang.berat}';
          if (itemBarang.nama.trim().isNotEmpty) {
            templates.putIfAbsent(key, () => itemBarang.copyWith(clearPhoto: true));
            templateUsage[key] = (templateUsage[key] ?? 0) + 1;
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _savedShipments = items;
        _senderPhones = phones;
        _savedSenders = names.toList()..sort((a,b) => a.toLowerCase().compareTo(b.toLowerCase()));
        _savedBarangTemplates = templates.entries.map((entry) => entry.value).toList()
          ..sort((a, b) {
            int usage(BarangItem item) {
              final key = '${item.nama.trim().toLowerCase()}|${item.panjang}|${item.lebar}|${item.tinggi}|${item.berat}';
              return templateUsage[key] ?? 0;
            }
            final byUsage = usage(b).compareTo(usage(a));
            return byUsage != 0 ? byUsage : a.nama.toLowerCase().compareTo(b.nama.toLowerCase());
          });
      });
    } catch (_) {}
  }

  void _applySender(String value) {
    final phone = _senderPhones[value.trim().toLowerCase()];
    if (phone != null && _noTelepon.text.trim().isEmpty) _noTelepon.text = phone;
  }

  Future<void> _chooseSavedSender() async {
    if (_busy || _savedSenders.isEmpty) return;
    final selected = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _SavedSenderPicker(
        senders: _savedSenders,
        phones: _senderPhones,
        currentSender: _pengirim.text,
      ),
    );
    if (selected == null || !mounted) return;
    setState(() {
      _pengirim.text = selected;
      _pengirimError = null;
    });
    _applySender(selected);
  }

  Future<void> _useLastShipment() async {
    if (_busy || widget.existing != null || _savedShipments.isEmpty) return;
    final last = _savedShipments.reduce((a,b) => a.tanggal.isAfter(b.tanggal) ? a : b);
    if (!mounted) return;
    setState(() {
      _pengirim.text = last.pengirim;
      _noTelepon.text = last.noTelepon;
      _namaPenerima.text = last.namaPenerima;
      _beratGlobalController.text = last.beratGlobal == null ? '' : _formatNumber(last.beratGlobal!);
      _useGlobalWeight = last.beratGlobal != null;
      if (last.pengirim.trim().isNotEmpty) _pengirimError = null;
    });
    final city = last.kotaKabupaten.trim().toLowerCase();
    final kec = last.kecamatan.trim().toLowerCase();
    IndonesiaRegion? selectedCity;
    for (final item in _kotaKabupaten) { if (item.name.trim().toLowerCase() == city) { selectedCity = item; break; } }
    if (selectedCity != null) {
      // Select the city before loading its districts so the form reflects
      // the copied region and the district picker uses the correct parent.
      setState(() {
        _selectedKotaKabupaten = selectedCity;
        _kotaError = null;
        _kecamatanError = null;
      });
      await _loadKecamatan(selectedCity);
      if (!mounted) return;
      IndonesiaRegion? selectedKec;
      for (final item in _kecamatan) {
        if (item.name.trim().toLowerCase() == kec) {
          selectedKec = item;
          break;
        }
      }
      setState(() {
        _selectedKecamatan = selectedKec;
        _draftChanged();
        if (selectedKec != null) _kecamatanError = null;
      });
    }
  }

  Future<void> _quickAddBarang() async {
    if (_busy || _savedBarangTemplates.isEmpty) return;
    final search = TextEditingController();
    final picked = await showModalBottomSheet<BarangItem>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setModalState) {
          final query = search.text.trim().toLowerCase();
          final filtered = _savedBarangTemplates.where((item) {
            return query.isEmpty || item.nama.toLowerCase().contains(query);
          }).toList();
          return SafeArea(
            child: SizedBox(
              height: MediaQuery.of(context).size.height * .72,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                    child: TextField(
                      controller: search,
                      autofocus: true,
                      onChanged: (_) => setModalState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Cari barang lama',
                        prefixIcon: Icon(Icons.search),
                      ),
                    ),
                  ),
                  Expanded(
                    child: ListView.separated(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, index) {
                        final item = filtered[index];
                        return ListTile(
                          leading: const Icon(Icons.inventory_2_outlined),
                          title: Text(item.nama),
                          subtitle: Text('${item.panjang} × ${item.lebar} × ${item.tinggi} cm${_useGlobalWeight ? '' : ' • ${item.berat} kg/unit'}'),
                          onTap: () => Navigator.pop(sheetContext, item),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    search.dispose();
    if (picked == null || !mounted) return;
    final draft = BarangItem(
      id: const Uuid().v4(),
      nama: picked.nama,
      jumlah: picked.jumlah,
      panjang: picked.panjang,
      lebar: picked.lebar,
      tinggi: picked.tinggi,
      berat: picked.berat,
    );
    await _editTemplateAsNewItem(draft);
  }

  Future<void> _editTemplateAsNewItem(BarangItem draft) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final item = await showBarangFormSheet(
        context,
        existing: draft,
        focusQuantity: true,
        showWeightField: !_useGlobalWeight,
      );
      if (item != null && mounted) {
        if (item.photoPath != null) _sessionPhotoPaths.add(item.photoPath!);
        setState(() {
          _barang.add(item);
          _barangError = null;
          _draftChanged();
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadWilayah() async {
    try {
      final data = await IndonesiaRegionService.loadAllKabupatenKota();
      if (!mounted) return;
      IndonesiaRegion? selected;
      final source = _source;
      if (source?.kotaKabupaten.isNotEmpty == true) {
        final target = source!.kotaKabupaten.trim().toLowerCase();
        for (final item in data) {
          if (item.name.trim().toLowerCase() == target) {
            selected = item;
            break;
          }
        }
      }
      setState(() {
        _kotaKabupaten = data;
        _selectedKotaKabupaten = selected;
        _loadingWilayah = false;
        _wilayahError = null;
      });
      if (selected != null) await _loadKecamatan(selected);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingWilayah = false;
        _wilayahError =
            'Daftar wilayah offline gagal dimuat. Coba tutup dan buka kembali form.';
      });
    }
  }

  Future<void> _loadKecamatan(IndonesiaRegion kota) async {
    setState(() {
      _loadingKecamatan = true;
      _kecamatan = const [];
      _selectedKecamatan = null;
    });
    try {
      final data = await IndonesiaRegionService.loadKecamatan(kota.code);
      if (!mounted) return;
      IndonesiaRegion? selected;
      final source = _source;
      if (source?.kecamatan.isNotEmpty == true) {
        final target = source!.kecamatan.trim().toLowerCase();
        for (final item in data) {
          if (item.name.trim().toLowerCase() == target) {
            selected = item;
            break;
          }
        }
      }
      setState(() {
        _kecamatan = data;
        _selectedKecamatan = selected;
        _loadingKecamatan = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingKecamatan = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Daftar kecamatan offline gagal dimuat. Silakan coba pilih kota/kabupaten lagi.',
          ),
        ),
      );
    }
  }

  Future<IndonesiaRegion?> _pickRegion({
    required String title,
    required String hint,
    required List<IndonesiaRegion> regions,
    IndonesiaRegion? selected,
  }) async {
    if (regions.isEmpty) return null;
    final controller = TextEditingController();
    try {
      return await showModalBottomSheet<IndonesiaRegion>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        builder: (sheetContext) => StatefulBuilder(
          builder: (context, setModalState) {
            final q = controller.text.trim().toLowerCase();
            final filtered = q.isEmpty
                ? regions
                : regions
                    .where(
                      (r) =>
                          r.name.toLowerCase().contains(q) ||
                          r.type.toLowerCase().contains(q),
                    )
                    .toList();

            return Material(
              color: Colors.white,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(24),
              ),
              clipBehavior: Clip.antiAlias,
              child: SafeArea(
                top: false,
                child: SizedBox(
                  height: MediaQuery.of(context).size.height * .72,                  child: Column(
                    children: [
                      const SizedBox(height: 12),
                      Container(
                        width: 42,
                        height: 4,
                        decoration: BoxDecoration(
                          color: AppColors.border,
                          borderRadius: const BorderRadius.all(
                            Radius.circular(4),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
                        child: TextField(
                          controller: controller,
                          autofocus: true,
                          textInputAction: TextInputAction.search,
                          onChanged: (_) => setModalState(() {}),
                          decoration: InputDecoration(
                            labelText: title,
                            hintText: hint,
                            prefixIcon: const Icon(Icons.search),
                            suffixIcon: controller.text.isEmpty
                                ? null
                                : IconButton(
                                    icon: const Icon(Icons.clear),
                                    onPressed: () {
                                      controller.clear();
                                      setModalState(() {});
                                    },
                                  ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: filtered.isEmpty
                            ? const Center(
                                child: Text('Tidak ada wilayah yang cocok.'),
                              )
                            : ListView.separated(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  0,
                                  12,
                                  20,
                                ),
                                itemCount: filtered.length,
                                separatorBuilder: (_, __) =>
                                    const Divider(height: 1),
                                itemBuilder: (_, i) {
                                  final item = filtered[i];
                                  final isSelected =
                                      item.code == selected?.code;
                                  return ListTile(
                                    leading: Icon(
                                      item.type == 'Kota'
                                          ? Icons.location_city_outlined
                                          : Icons.place_outlined,
                                    ),
                                    title: Text(item.name),
                                    subtitle: Text(item.type),
                                    trailing: isSelected
                                        ? const Icon(Icons.check_circle)
                                        : null,
                                    onTap: () =>
                                        Navigator.pop(sheetContext, item),
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      );
    } finally {
      controller.dispose();
    }
  }

  Future<void> _selectKotaKabupaten() async {
    if (_busy || _loadingWilayah) return;
    final value = await _pickRegion(
      title: 'Cari Kabupaten/Kota',
      hint: 'Ketik nama kabupaten atau kota...',
      regions: _kotaKabupaten,
      selected: _selectedKotaKabupaten,
    );
    if (value == null || !mounted) return;
    setState(() {
      _selectedKotaKabupaten = value;
      _kotaError = null;
      _kecamatanError = null;
    });
    _draftChanged();
    await _loadKecamatan(value);
    if (!mounted || _kecamatan.isEmpty || _busy) return;
    await _selectKecamatan();
  }

  Future<void> _selectKecamatan() async {
    if (_busy || _loadingKecamatan || _selectedKotaKabupaten == null) return;
    final value = await _pickRegion(
      title: 'Cari Kecamatan',
      hint: 'Ketik nama kecamatan...',
      regions: _kecamatan,
      selected: _selectedKecamatan,
    );
    if (value != null && mounted) {
      setState(() {
        _selectedKecamatan = value;
        _draftChanged();
        _kecamatanError = null;
      });
    }
  }

  Future<void> _addBatch() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    try {
      final added = await showBulkItemsSheet(context, _barang.length);
      if (!mounted || added == null || added.isEmpty) return;
      setState(() {
        _missingOnly = false;
        _barang.addAll(added);
        _barangError = null;
      });
      _draftChanged();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addItem() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _missingOnly = false;
    });
    try {
      final item = await showBarangFormSheet(
        context,
        previous: _barang.lastOrNull,
        initialName: 'Barang ${_barang.length + 1}',
        showWeightField: !_useGlobalWeight,
        onSaveAndAddAnother: (item) async {
          if (!mounted) return;
          if (item.photoPath != null) _sessionPhotoPaths.add(item.photoPath!);
          setState(() {
            _barang.add(item);
            _barangError = null;
            _draftChanged();
          });
        },
      );
      if (item != null && mounted) {
        if (item.photoPath != null &&
            !_originalPhotoPaths.contains(item.photoPath)) {
          _sessionPhotoPaths.add(item.photoPath!);
        }
        setState(() {
          _barang.add(item);
          _barangError = null;
          _draftChanged();
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editItem(int index, {bool camera = false}) async {
    if (_busy || index < 0 || index >= _barang.length) return;
    final before = _barang[index];
    final beforePhoto = before.photoPath;
    setState(() => _busy = true);
    try {
      final item = await showBarangFormSheet(
        context,
        existing: before,
        openCamera: camera,
        showWeightField: !_useGlobalWeight,
      );
      if (item != null && mounted) {
        final newPhoto = item.photoPath;
        if (newPhoto != null &&
            newPhoto.isNotEmpty &&
            !_originalPhotoPaths.contains(newPhoto) &&
            newPhoto != beforePhoto) {
          _sessionPhotoPaths.add(newPhoto);
        }
        if (beforePhoto != null && _sessionPhotoPaths.contains(beforePhoto)) {
          _sessionPhotoPaths.add(beforePhoto);
        }
        setState(() {
          _barang[index] = item;
          if (!_barang.any(_needsPhoto)) _missingOnly = false;
          _barangError = null;
          _draftChanged();
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _removeItem(int index) {
    if (_busy || index < 0 || index >= _barang.length) return;
    setState(() {
      _removed = (index, _barang.removeAt(index));
      if (!_barang.any(_needsPhoto)) _missingOnly = false;
    });
    _draftChanged();
  }

  void _undoRemove() {
    final removed = _removed!;
    setState(() {
      _barang.insert(removed.$1, removed.$2);
      _removed = null;
      _barangError = null;
    });
    _draftChanged();
  }

  Future<void> _scanResi() async {
    if (_busy) return;
    final result = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const BarcodeScannerScreen()),
    );
    if (result != null && mounted) { setState(() => _resi.text = result); _validateResi(result); }
  }

  Future<void> _scrollToFirstError({
    required bool pengirimEmpty,
    required bool barangEmpty,
  }) async {
    GlobalKey? target;
    if (_resiError != null) {
      target = _resiKey;
    } else if (pengirimEmpty) {
      target = _pengirimKey;
    } else if (barangEmpty) {
      target = _barangKey;
    }
    if (target == null || !mounted) return;
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;
    final targetContext = target.currentContext;
    if (targetContext == null || !targetContext.mounted) return;
    await Scrollable.ensureVisible(
      targetContext,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
      alignment: 0.12,
    );
  }

  void _save() {
    _validateResi(_resi.text);
    final pengirimEmpty = _pengirim.text.trim().isEmpty;
    final invalidGlobalWeight = _useGlobalWeight &&
        _beratGlobalController.text.trim().isNotEmpty &&
        (_globalWeight == null || !_globalWeight!.isFinite || _globalWeight! < 0);
    final barangEmpty = _barang.isEmpty;
    setState(() {
      _pengirimError = pengirimEmpty ? 'Nama pengirim wajib diisi.' : null;
      _kotaError = null;
      _kecamatanError = null;
      _barangError = barangEmpty ? 'Tambahkan minimal satu barang.' : null;
    });
    if (_resiError != null) {
      _resiFocus.requestFocus();
      _scrollToFirstError(
        pengirimEmpty: pengirimEmpty,
        barangEmpty: barangEmpty,
      );
      return;
    }
    if (invalidGlobalWeight) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Berat global harus berupa angka nol atau lebih.')));
      return;
    }
    if (pengirimEmpty || barangEmpty) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      _scrollToFirstError(
        pengirimEmpty: pengirimEmpty,
        barangEmpty: barangEmpty,
      );
      return;
    }

    final result = _shipment();
    _draftTimer?.cancel();
    if (widget.draft != null) unawaited(_writeDraft());
    _saved = true;
    Navigator.pop(context, result);
  }

  Pengiriman _shipment() => Pengiriman(
      id: widget.existing?.id ?? widget.draft?.id ?? const Uuid().v4(),
      pengirim: _pengirim.text.trim(),
      namaPenerima: _namaPenerima.text.trim(),
      beratGlobal: _useGlobalWeight ? (_globalWeight?.isFinite == true ? _globalWeight : 0) : null,
      noTelepon: _noTelepon.text.trim(),
      tanggal: _tanggal,
      nomorResi: _resi.text.trim(),
      kotaKabupaten: _selectedKotaKabupaten?.name ?? '',
      kecamatan: _selectedKecamatan?.name ?? '',
      barang: _barang.map((x) => x.copyWith()).toList(),
    );
  @override
  void dispose() {
    _draftTimer?.cancel();
    if (!_saved && !_keepingDraft && !_discarded && widget.draft != null) {
      if (_hasChanges) {
        _keepingDraft = true;
        unawaited(_writeDraft());
      } else {
        unawaited(widget.draft!.clear());
      }
    }
    WidgetsBinding.instance.removeObserver(this);
    final currentPhotoPaths = _barang
        .map((b) => b.photoPath)
        .whereType<String>()
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toSet();
    final cleanupPaths = _saved || _keepingDraft
        ? _sessionPhotoPaths.difference(currentPhotoPaths)
        : _sessionPhotoPaths;
    if (cleanupPaths.isNotEmpty) {
      final paths = List<String>.from(cleanupPaths);
      Future.microtask(() => PhotoStorageService.deleteAll(paths));
    }
    _pengirim.dispose();
    _namaPenerima.dispose();
    _beratGlobalController.dispose();
    _noTelepon.dispose();
    _resi.dispose();
    _resiFocus.dispose();
    _formScrollController.dispose();
    super.dispose();
  }

  Widget _regionField({
    required String label,
    required String hint,
    required IconData icon,
    required bool enabled,
    required VoidCallback? onTap,
    IndonesiaRegion? value,
  }) => InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(12),
        child: InputDecorator(
          decoration: InputDecoration(
            labelText: label,
            prefixIcon: Icon(icon),
            suffixIcon: const Icon(Icons.arrow_drop_down),
          ),
          child: Text(
            value?.name ?? hint,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: value == null ? Colors.grey.shade600 : null,
            ),
          ),
        ),
      );


  Widget _buildBarangCard(int i) {
    final b = _barang[i];
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        onTap: _busy ? null : () => _editItem(i),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 0,
        ),
        leading: _needsPhoto(b)
            ? IconButton.filledTonal(
                tooltip: 'Ambil foto ${b.nama}',
                onPressed: _busy ? null : () => _editItem(i, camera: true),
                icon: const Icon(Icons.add_a_photo_outlined),
              )
            : GestureDetector(
                onTap: () => showPhotoPreview(context, b.photoPath!),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.file(
                    File(b.photoPath!),
                    width: 48,
                    height: 48,
                    fit: BoxFit.cover,
                    cacheWidth: 144,
                    cacheHeight: 144,
                    errorBuilder: (_, __, ___) => const SizedBox(
                      width: 48,
                      height: 48,
                      child: Icon(Icons.broken_image_outlined),
                    ),
                  ),
                ),
              ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                b.nama,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 6),
            const Icon(
              Icons.edit_outlined,
              size: 16,
              color: AppColors.muted,
            ),
          ],
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            '${b.jumlah} pcs • ${_formatNumber(b.panjang)} × ${_formatNumber(b.lebar)} × ${_formatNumber(b.tinggi)} cm\n${b.kubikasi.toStringAsFixed(3)} m³${_useGlobalWeight ? '' : ' • ${b.totalBerat.toStringAsFixed(2)} kg'}',
          ),
        ),
        isThreeLine: true,
        trailing: IconButton(
          tooltip: 'Hapus Barang',
          onPressed: _busy ? null : () => _removeItem(i),
          icon: const Icon(Icons.delete_outline),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) { if (!didPop && !_busy) _confirmDiscard(); },
      child: Material(
      color: Colors.white,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.only(bottom: bottom),
          child: Column(
          children: [
            Expanded(child: SingleChildScrollView(
              controller: _formScrollController,
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(width: 42, height: 4, color: AppColors.border),
              ),
              const SizedBox(height: 16),
              Text(
                widget.duplicateFrom != null
                    ? 'Duplikat Pengiriman'
                    : widget.existing == null
                        ? 'Tambah Pengiriman'
                        : 'Edit Pengiriman',
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 16),
              if (widget.existing == null && widget.initialBarang != null && widget.initialBarang!.isNotEmpty) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.primarySoft,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.auto_awesome_outlined, size: 20, color: AppColors.primary),
                      SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Data barang dari kalkulator sudah diisi otomatis. Ketuk barang untuk mengubah nama, ukuran, berat, atau foto.',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (_draftFailed)
                const Text('Draf gagal disimpan. Periksa ruang penyimpanan.', style: TextStyle(color: Colors.red))
              else if (widget.draft?.initial != null)
                const Text('Melanjutkan draf pengiriman', style: TextStyle(fontWeight: FontWeight.bold)),
              KeyedSubtree(
                key: _resiKey,
                child: TextField(
                controller: _resi,
                focusNode: _resiFocus,
                textInputAction: TextInputAction.next,
                onChanged: _validateResi,
                decoration: InputDecoration(
                  labelText: 'Nomor Resi',
                  hintText: 'Opsional, bisa diisi nanti',
                  errorText: _resiError,
                  suffixIcon: IconButton(
                    tooltip: 'Scan Resi',
                    onPressed: _busy ? null : _scanResi,
                    icon: const Icon(Icons.qr_code_scanner_outlined),
                  ),
                ),
                scrollPadding: const EdgeInsets.only(bottom: 180),
              ),
              ),

              const SizedBox(height: 12),
              if (widget.existing == null && widget.duplicateFrom == null && _savedShipments.isNotEmpty) ...[
                Align(
                  alignment: Alignment.centerLeft,
                  child: ActionChip(
                    avatar: const Icon(Icons.history, size: 18),
                    label: const Text('Tujuan terakhir'),
                    onPressed: _busy ? null : _useLastShipment,
                  ),
                ),
              ],
              KeyedSubtree(
                key: _pengirimKey,
                child: Autocomplete<String>(
                initialValue: TextEditingValue(text: _pengirim.text),
                optionsBuilder: (value) {
                  final query = value.text.trim().toLowerCase();
                  final matches = _savedSenders
                      .where(
                        (name) =>
                            query.isEmpty ||
                            name.toLowerCase().contains(query),
                      )
                      .toList();

                  // Tetap izinkan nama baru diketik meskipun belum ada di
                  // daftar pengirim yang tersimpan.
                  if (value.text.trim().isNotEmpty &&
                      !matches.any(
                        (name) =>
                            name.toLowerCase() ==
                            value.text.trim().toLowerCase(),
                      )) {
                    return [value.text.trim(), ...matches];
                  }
                  return matches;
                },
                onSelected: (value) {
                  _pengirim.text = value;
                  _applySender(value);
                  _pengirim.selection = TextSelection.collapsed(
                    offset: _pengirim.text.length,
                  );
                },
                displayStringForOption: (value) => value,
                fieldViewBuilder:
                    (context, controller, focusNode, onFieldSubmitted) {
                  if (controller.text != _pengirim.text) {
                    controller.value = TextEditingValue(text: _pengirim.text, selection: TextSelection.collapsed(offset: _pengirim.text.length));
                  }
                  return TextField(
                    controller: controller,
                    focusNode: focusNode,
                    textInputAction: TextInputAction.next,
                    onChanged: (value) {
                      _pengirim.text = value;
                      _applySender(value);
                      if (_pengirimError != null && value.trim().isNotEmpty) {
                        setState(() => _pengirimError = null);
                      }
                    },
                    onSubmitted: (_) => onFieldSubmitted(),
                    decoration: InputDecoration(
                      labelText: 'Nama Pengirim',
                      errorText: _pengirimError,
                      hintText: _savedSenders.isEmpty
                          ? 'Ketik nama pengirim'
                          : 'Ketik atau pilih pengirim',
                      prefixIcon: const Icon(Icons.person_outline),
                      suffixIcon: _savedSenders.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Pilih pelanggan tersimpan',
                              onPressed: _busy ? null : _chooseSavedSender,
                              icon: const Icon(Icons.arrow_drop_down),
                            ),
                    ),
                    scrollPadding: const EdgeInsets.only(bottom: 180),
                  );
                },
                optionsViewBuilder: (context, onSelected, options) {
                  return Align(
                    alignment: Alignment.topLeft,
                    child: Material(
                      elevation: 8,
                      borderRadius: BorderRadius.circular(14),
                      clipBehavior: Clip.antiAlias,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 260),
                        child: ListView.separated(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          shrinkWrap: true,
                          itemCount: options.length,
                          separatorBuilder: (_, __) =>
                              const Divider(height: 1),
                          itemBuilder: (context, index) {
                            final name = options.elementAt(index);
                            final isNew = !_savedSenders.any(
                              (saved) =>
                                  saved.toLowerCase() == name.toLowerCase(),
                            );
                            return ListTile(
                              leading: Icon(
                                isNew
                                    ? Icons.add_circle_outline
                                    : Icons.person_outline,
                              ),
                              title: Text(
                                isNew ? 'Gunakan "$name"' : name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: isNew
                                  ? const Text('Pengirim baru')
                                  : null,
                              onTap: () => onSelected(name),
                            );
                          },
                        ),
                      ),
                    ),
                  );
                },
              ),
              ),
              const SizedBox(height: 12),
              ExpansionTile(
                title: const Text('Penerima, tanggal & tujuan'),
                tilePadding: EdgeInsets.zero,
                initiallyExpanded: _source != null,
                maintainState: true,
                children: [
              TextField(
                controller: _namaPenerima,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Nama Penerima (opsional)',
                  prefixIcon: Icon(Icons.person_pin_outlined),
                ),
                scrollPadding: const EdgeInsets.only(bottom: 180),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _noTelepon,
                keyboardType: TextInputType.phone,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'No. Telepon',
                  prefixIcon: Icon(Icons.phone_outlined),
                ),
                scrollPadding: const EdgeInsets.only(bottom: 180),
              ),
              const SizedBox(height: 12),
              InkWell(
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _tanggal,
                    firstDate: DateTime(1900),
                    lastDate: DateTime(2100),
                  );
                  if (picked != null && mounted) {
                    setState(() => _tanggal = picked);
                    _draftChanged();
                  }
                },
                child: InputDecorator(
                  decoration: const InputDecoration(labelText: 'Tanggal'),
                  child: Row(
                    children: [
                      Expanded(child: Text(_date(_tanggal))),
                      const Icon(Icons.calendar_today_outlined, size: 20),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              if (_loadingWilayah)
                const InputDecorator(
                  decoration: InputDecoration(labelText: 'Kota/Kab. Tujuan'),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      SizedBox(width: 10),
                      Text('Memuat daftar wilayah offline...'),
                    ],
                  ),
                )
              else
                KeyedSubtree(
                  key: _kotaKey,
                  child: _regionField(
                  label: 'Kota/Kab. Tujuan',
                  hint: 'Pilih kota/kabupaten tujuan',
                  icon: Icons.location_city_outlined,
                  enabled: !_busy,
                  onTap: _selectKotaKabupaten,
                  value: _selectedKotaKabupaten,
                ),
                ),
              if (_kotaError != null)
                Padding(
                  padding: const EdgeInsets.only(left: 12, top: 6),
                  child: Text(_kotaError!, style: const TextStyle(fontSize: 12, color: Colors.red)),
                ),
              if (_wilayahError != null) ...[
                const SizedBox(height: 6),
                Text(
                  _wilayahError!,
                  style: const TextStyle(fontSize: 12, color: Colors.red),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _busy ? null : _loadWilayah,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Muat ulang wilayah'),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              KeyedSubtree(
                key: _kecamatanKey,
                child: _regionField(
                label: 'Kecamatan Tujuan',
                hint: _selectedKotaKabupaten == null
                    ? 'Pilih kota/kabupaten tujuan terlebih dahulu'
                    : 'Pilih kecamatan tujuan',
                icon: Icons.place_outlined,
                enabled: _selectedKotaKabupaten != null &&
                    !_loadingKecamatan &&
                    !_busy,
                onTap: _selectKecamatan,
                value: _selectedKecamatan,
              ),
              ),
              if (_kecamatanError != null)
                Padding(
                  padding: const EdgeInsets.only(left: 12, top: 6),
                  child: Text(_kecamatanError!, style: const TextStyle(fontSize: 12, color: Colors.red)),
                ),
              if (_loadingKecamatan) ...[
                const SizedBox(height: 6),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: LinearProgressIndicator(minHeight: 2),
                ),
              ],
              const SizedBox(height: 12),
              const SizedBox(height: 18),

                ],
              ),
              Card(
                margin: const EdgeInsets.only(top: 4, bottom: 12),
                child: Column(
                  children: [
                    SwitchListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                      title: const Text('Gunakan berat global'),
                      subtitle: const Text('Satu nilai berat untuk seluruh pengiriman, bukan per barang.'),
                      value: _useGlobalWeight,
                      onChanged: _busy ? null : (value) => setState(() { _useGlobalWeight = value; _draftChanged(); }),
                    ),
                    if (_useGlobalWeight)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                        child: TextField(
                          controller: _beratGlobalController,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(
                            labelText: 'Berat total pengiriman',
                            hintText: 'Masukkan berat keseluruhan',
                            suffixText: 'kg',
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              KeyedSubtree(
                key: _barangKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        const Text(
                          'Daftar Barang',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _addBatch,
                          icon: const Icon(Icons.playlist_add, size: 20),
                          label: const Text('Input massal'),
                        ),
                        if (_savedBarangTemplates.isNotEmpty)
                          OutlinedButton.icon(
                            onPressed: _busy ? null : _quickAddBarang,
                            icon: const Icon(Icons.history, size: 18),
                            label: const Text(
                              'Barang Lama',
                              maxLines: 1,
                              softWrap: false,
                            ),
                          ),
                        if (_missingOnly)
                          ActionChip(
                            label: const Text('Tampilkan semua'),
                            onPressed: _busy ? null : _toggleMissing,
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (_barangError != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          _barangError!,
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.red,
                          ),
                        ),
                      ),
                    if (_barang.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 20),
                        child: Center(child: Text('Belum ada barang.')),
                      ),
                    for (var i = 0; i < _barang.length; i++)
                      if (!_missingOnly || _needsPhoto(_barang[i])) _buildBarangCard(i),
                  ],
                ),
              ),
            ],
          ),
        ),
            ),
            _shipmentActions(),
          ],
        ),
      )),
    ),
    );
  }

  Widget _shipmentActions() {
    final missing = _barang.where(_needsPhoto).length;
    final pcs = _barang.fold<int>(0, (sum, item) => sum + item.jumlah);
    final volume = _barang.fold<double>(0, (sum, item) => sum + item.kubikasi);
    final weight = _useGlobalWeight
        ? (_globalWeight ?? 0)
        : _barang.fold<double>(0, (sum, item) => sum + item.totalBerat);
    return Material(
      elevation: 8,
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (_removed != null)
            Row(children: [
              Expanded(child: Text('${_removed!.$2.nama} dihapus', maxLines: 1, overflow: TextOverflow.ellipsis)),
              TextButton(onPressed: _busy ? null : _undoRemove, child: const Text('Urungkan')),
            ]),
          if (_barang.isNotEmpty)
            Row(children: [
              Expanded(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${_barang.length} barang • $pcs pcs',
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  Text('${volume.toStringAsFixed(3)} m³ • ${weight.toStringAsFixed(2)} kg',
                    style: const TextStyle(color: AppColors.muted, fontSize: 12)),
                ],
              )),
              if (missing > 0)
                TextButton.icon(
                  style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6)),
                  onPressed: _busy ? null : _toggleMissing,
                  icon: Icon(_missingOnly ? Icons.list : Icons.no_photography_outlined, size: 17),
                  label: Text(_missingOnly ? 'Semua barang' : '$missing tanpa foto',
                    style: const TextStyle(fontSize: 12)),
                )
              else
                const Padding(padding: EdgeInsets.symmetric(vertical: 14),
                  child: Text('Foto lengkap', style: TextStyle(color: Color(0xFF047857), fontSize: 12))),
            ])
          else
            const SizedBox(height: 10),
          Row(children: [
            Expanded(flex: 5, child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4)),
              onPressed: _busy ? null : _addItem,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Tambah Barang', textAlign: TextAlign.center),
            )),
            const SizedBox(width: 8),
            Expanded(flex: 6, child: FilledButton(
              style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6)),
              onPressed: _busy ? null : _save,
              child: Text(widget.existing == null ? 'Simpan Pengiriman' : 'Simpan Perubahan',
                textAlign: TextAlign.center),
            )),
          ]),
        ]),
      ),
    );
  }
}

class _SavedSenderPicker extends StatefulWidget {
  final List<String> senders;
  final Map<String, String> phones;
  final String currentSender;

  const _SavedSenderPicker({
    required this.senders,
    required this.phones,
    required this.currentSender,
  });

  @override
  State<_SavedSenderPicker> createState() => _SavedSenderPickerState();
}

class _SavedSenderPickerState extends State<_SavedSenderPicker> {
  late final TextEditingController _searchController;

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _searchController.text.trim().toLowerCase();
    final filtered = widget.senders
        .where((name) => name.toLowerCase().contains(query))
        .toList();

    return SizedBox(
      height: MediaQuery.of(context).size.height * .72,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: TextField(
              controller: _searchController,
              autofocus: true,
              textInputAction: TextInputAction.search,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Cari pelanggan / pengirim',
                hintText: 'Ketik nama pelanggan',
                prefixIcon: Icon(Icons.search),
              ),
            ),
          ),
          Expanded(
            child: filtered.isEmpty
                ? const Center(
                    child: Text('Pelanggan belum ada. Ketik nama baru pada formulir.'),
                  )
                : ListView.separated(
                    itemCount: filtered.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final name = filtered[index];
                      final phone = widget.phones[name.toLowerCase()];
                      return ListTile(
                        leading: const CircleAvatar(
                          child: Icon(Icons.person_outline),
                        ),
                        title: Text(name),
                        subtitle: phone == null || phone.isEmpty ? null : Text(phone),
                        trailing: widget.currentSender.trim().toLowerCase() ==
                                name.toLowerCase()
                            ? const Icon(Icons.check_circle_outline)
                            : null,
                        onTap: () => Navigator.pop(context, name),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
