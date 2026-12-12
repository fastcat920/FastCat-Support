import 'dart:convert';

/// Display-only aggregation. Never merges requests, grants or execution IDs.
class FastCatAssistanceProgress {
  final Map<String, Map<String, dynamic>> _rows = {};
  int? created;
  static bool ended(String status) => const {
        'succeeded',
        'failed',
        'rolled_back',
        'not_started',
        'expired',
        'revoked',
        'declined'
      }.contains(status);
  bool merge(Map<String, dynamic> state) {
    var changed = false;
    for (final kind in ['requests', 'repairs']) {
      for (final raw in state[kind] as List? ?? []) {
        final row = Map<String, dynamic>.from(raw as Map);
        final id = row['id'];
        if (id is! String || id.isEmpty) continue;
        final key = '$kind:$id';
        row['progressKey'] = key;
        if (jsonEncode(_rows[key]) == jsonEncode(row)) continue;
        if (created == null) {
          final valid = [
            ...(state['requests'] as List? ?? []),
            ...(state['repairs'] as List? ?? [])
          ]
              .map((r) => r['created'])
              .whereType<num>()
              .where((n) => n > 0)
              .toList();
          created = valid.isEmpty
              ? DateTime.now().millisecondsSinceEpoch
              : valid.reduce((a, b) => a < b ? a : b).toInt();
        }
        _rows[key] = row;
        changed = true;
      }
    }
    return changed;
  }

  List<Map<String, dynamic>> get rows {
    final result = _rows.values.toList();
    result.sort((a, b) {
      final order =
          ((a['created'] as num?) ?? 0).compareTo((b['created'] as num?) ?? 0);
      return order != 0
          ? order
          : (a['progressKey'] as String).compareTo(b['progressKey'] as String);
    });
    return result;
  }

  Map<String, List<Map<String, dynamic>>> get batches {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final row in rows) {
      final id = row['batchId'] as String? ?? 'summary';
      (groups[id] ??= []).add(row);
    }
    return groups;
  }

  void clear() {
    _rows.clear();
    created = null;
  }
}
