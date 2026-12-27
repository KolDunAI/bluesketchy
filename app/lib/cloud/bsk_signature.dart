import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Подпись содержания проекта .bsk: сам документ и пользовательские записи,
/// без времени сохранения, превью, истории отмен и кэша геометрии. Проект,
/// который открыли и закрыли без правок, сохраняет подпись, хотя байты файла
/// другие. Читается только оглавление ZIP (там есть CRC каждой записи).
String bskSignature(Uint8List bytes) {
  final parts = _entries(bytes);
  if (parts == null) return 'raw:${md5.convert(bytes)}';
  final own = parts.where((e) => !_derived(e.$1)).map((e) => '${e.$1}:${e.$2}:${e.$3}').toList()..sort();
  return md5.convert(utf8.encode(own.join('\n'))).toString();
}

bool _derived(String name) =>
    name == 'manifest.json' || name == 'thumbnail.png' || name.startsWith('cache/') || name.startsWith('history/');

/// Записи ZIP: имя, CRC-32, размер. null — это не (целый) ZIP.
List<(String, int, int)>? _entries(Uint8List b) {
  final d = ByteData.sublistView(b);
  var end = b.length - 22;
  final lowest = end - 0xFFFF;
  while (end >= 0 && end >= lowest && d.getUint32(end, Endian.little) != 0x06054b50) {
    end--;
  }
  if (end < 0 || end < lowest) return null;
  final count = d.getUint16(end + 10, Endian.little);
  var p = d.getUint32(end + 16, Endian.little);
  final out = <(String, int, int)>[];
  for (var i = 0; i < count; i++) {
    if (p + 46 > end || d.getUint32(p, Endian.little) != 0x02014b50) return null;
    final n = d.getUint16(p + 28, Endian.little);
    final skip = d.getUint16(p + 30, Endian.little) + d.getUint16(p + 32, Endian.little);
    if (p + 46 + n > end) return null;
    final name = utf8.decode(Uint8List.sublistView(b, p + 46, p + 46 + n), allowMalformed: true);
    out.add((name, d.getUint32(p + 16, Endian.little), d.getUint32(p + 24, Endian.little)));
    p += 46 + n + skip;
  }
  return out;
}
