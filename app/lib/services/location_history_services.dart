import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

class LocationHistoryService {
  static const String _key = 'location_history';

  static String _todayStr() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  static String _timeStr() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }

  /// Format tanggal untuk ditampilkan di UI
  /// '2026-05-27' → 'Hari ini', '2026-05-26' → 'Kemarin', sisanya → '27 Mei 2026'
  static String formatDateLabel(String dateStr) {
    final today = _todayStr();
    if (dateStr == today) return 'Hari ini';

    try {
      final parts = dateStr.split('-');
      final date = DateTime(
          int.parse(parts[0]), int.parse(parts[1]), int.parse(parts[2]));
      final yesterday = DateTime.now().subtract(const Duration(days: 1));
      if (date.year == yesterday.year &&
          date.month == yesterday.month &&
          date.day == yesterday.day) {
        return 'Kemarin';
      }
      const months = [
        '', 'Jan', 'Feb', 'Mar', 'Apr', 'Mei', 'Jun',
        'Jul', 'Agu', 'Sep', 'Okt', 'Nov', 'Des'
      ];
      return '${date.day} ${months[date.month]} ${date.year}';
    } catch (_) {
      return dateStr;
    }
  }

  /// Simpan satu lokasi baru. Duplikat koordinat yang sama persis diabaikan.
  static Future<void> saveLocation({
    required double lat,
    required double long,
    String? timeOverride,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final List<String> existing = prefs.getStringList(_key) ?? [];

    final latStr = lat.toStringAsFixed(6);
    final longStr = long.toStringAsFixed(6);

    if (existing.isNotEmpty) {
      final latest = jsonDecode(existing.first);
      if (latest['lat'] == latStr && latest['long'] == longStr) return;
    }

    final entry = {
      'date': _todayStr(),
      'time': timeOverride ?? _timeStr(),
      'lat': latStr,
      'long': longStr,
      'status': 'Luar Zona',
    };

    existing.insert(0, jsonEncode(entry));
    if (existing.length > 200) existing.removeLast();
    await prefs.setStringList(_key, existing);
  }

  /// Import semua history dari Firebase RTDB.
  static Future<void> importFromFirebase(
      Map<String, dynamic> allEntries) async {
    final prefs = await SharedPreferences.getInstance();
    final List<String> existing = prefs.getStringList(_key) ?? [];

    final Set<String> existingKeys = existing.map((e) {
      final decoded = jsonDecode(e) as Map;
      return '${decoded['lat']}_${decoded['long']}';
    }).toSet();

    final sorted = allEntries.entries.toList()
      ..sort((a, b) => b.key.compareTo(a.key));

    final List<String> toInsert = [];

    for (final entry in sorted) {
      final data = Map<String, dynamic>.from(entry.value as Map);
      if (data['gpsFixed'] == false) continue;

      final lat = data['lat'];
      // FIX: SIM800L push ID pakai 'lng', root pakai 'long' — support keduanya
      final long = data['lng'] ?? data['long'];
      if (lat == null || long == null) continue;

      final latStr = (lat as num).toDouble().toStringAsFixed(6);
      final longStr = (long as num).toDouble().toStringAsFixed(6);
      final key = '${latStr}_$longStr';
      if (existingKeys.contains(key)) continue;

      existingKeys.add(key);
      toInsert.add(jsonEncode({
        'date': _todayStr(),
        'time': _timeStr(),
        'lat': latStr,
        'long': longStr,
        'status': 'Luar Zona',
      }));
    }

    if (toInsert.isEmpty) return;

    final merged = [...toInsert, ...existing];
    if (merged.length > 200) merged.removeRange(200, merged.length);
    await prefs.setStringList(_key, merged);
  }

  static Future<List<Map<String, dynamic>>> getHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final List<String> raw = prefs.getStringList(_key) ?? [];
    return raw.map((e) => Map<String, dynamic>.from(jsonDecode(e))).toList();
  }

  /// Ambil history digroup per tanggal, urut terbaru dulu.
  /// Return: [ { 'date': '2026-05-27', 'label': 'Hari ini', 'points': [...] }, ... ]
  static Future<List<Map<String, dynamic>>> getHistoryGroupedByDate() async {
    final all = await getHistory();
    final Map<String, List<Map<String, dynamic>>> grouped = {};
    for (final item in all) {
      final date = item['date'] as String? ?? _todayStr();
      grouped.putIfAbsent(date, () => []).add(item);
    }

    // Urutkan tanggal terbaru dulu
    final sortedDates = grouped.keys.toList()
      ..sort((a, b) => b.compareTo(a));

    return sortedDates.map((date) => {
      'date': date,
      'label': formatDateLabel(date),
      'points': grouped[date]!,
    }).toList();
  }

  static Future<void> deleteHistoryItem(int index) async {
    final prefs = await SharedPreferences.getInstance();
    final List<String> existing = prefs.getStringList(_key) ?? [];
    if (index >= 0 && index < existing.length) {
      existing.removeAt(index);
      await prefs.setStringList(_key, existing);
    }
  }

  static Future<void> clearHistory() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }
}