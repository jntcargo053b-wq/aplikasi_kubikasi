import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import '../models/pengiriman.dart';

/// One unfinished new shipment. Edits and calculator imports are independent.
class ShipmentDraft {
  static const key = 'nextcube_new_shipment_draft_v1';
  final SharedPreferences _prefs;
  final Pengiriman? initial;
  final String weightText;
  final String id;

  ShipmentDraft._(this._prefs, this.initial, this.weightText)
    : id = initial?.id ?? const Uuid().v4();

  static Future<ShipmentDraft> open(List<Pengiriman> saved) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(key);
    if (raw != null) {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final item = Pengiriman.fromJson(map);
      if (item.barang.length != (map['barang'] as List).length) {
        throw const FormatException('Draf tidak lengkap');
      }
      if (!saved.any((e) => e.id == item.id)) {
        return ShipmentDraft._(prefs, item, map['weightText'] as String);
      }
      await prefs.remove(key);
    }
    return ShipmentDraft._(prefs, null, '');
  }

  Future<bool> write(Pengiriman shipment, String weight) => _prefs.setString(
    key,
    jsonEncode({...shipment.toJson(), 'weightText': weight}),
  );

  Future<bool> clear() => _prefs.remove(key);
}
