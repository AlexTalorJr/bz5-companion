/// v0.2.53+252 — UUIDv5 (RFC 9562 §5.5) БЕЗ НОВОЙ ЗАВИСИМОСТИ.
///
/// Нужен записи о зарядке: одна и та же стоянка обязана получить один и
/// тот же ключ после переустановки и восстановления, иначе сервер получит
/// вторую запись. Причина не брать пакет `crypto` — та же, что у
/// uuid_v7.dart: SHA-1 здесь двадцать строк, а пропущенная зависимость
/// видна только на CI. Стойкость SHA-1 роли не играет: ключ должен быть
/// повторяемым, а не секретным.
library;

import 'dart:convert';

List<int> _sha1(List<int> msg) {
  const m32 = 0xFFFFFFFF;
  int rotl(int x, int n) => ((x << n) | (x >> (32 - n))) & m32;
  final bits = msg.length * 8;
  final data = <int>[...msg, 0x80];
  while (data.length % 64 != 56) {
    data.add(0);
  }
  for (var s = 56; s >= 0; s -= 8) {
    data.add((bits >> s) & 0xFF);
  }
  var h0 = 0x67452301, h1 = 0xEFCDAB89, h2 = 0x98BADCFE;
  var h3 = 0x10325476, h4 = 0xC3D2E1F0;
  final w = List<int>.filled(80, 0);
  for (var off = 0; off < data.length; off += 64) {
    for (var i = 0; i < 16; i++) {
      final p = off + i * 4;
      w[i] = (data[p] << 24) |
          (data[p + 1] << 16) |
          (data[p + 2] << 8) |
          data[p + 3];
    }
    for (var i = 16; i < 80; i++) {
      w[i] = rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
    }
    var a = h0, b = h1, c = h2, d = h3, e = h4;
    for (var i = 0; i < 80; i++) {
      final int f, k;
      if (i < 20) {
        f = (b & c) | ((~b & m32) & d);
        k = 0x5A827999;
      } else if (i < 40) {
        f = b ^ c ^ d;
        k = 0x6ED9EBA1;
      } else if (i < 60) {
        f = (b & c) | (b & d) | (c & d);
        k = 0x8F1BBCDC;
      } else {
        f = b ^ c ^ d;
        k = 0xCA62C1D6;
      }
      final t = (rotl(a, 5) + f + e + k + w[i]) & m32;
      e = d;
      d = c;
      c = rotl(b, 30);
      b = a;
      a = t;
    }
    h0 = (h0 + a) & m32;
    h1 = (h1 + b) & m32;
    h2 = (h2 + c) & m32;
    h3 = (h3 + d) & m32;
    h4 = (h4 + e) & m32;
  }
  return [
    for (final h in [h0, h1, h2, h3, h4])
      for (var s = 24; s >= 0; s -= 8) (h >> s) & 0xFF
  ];
}

/// UUIDv5 строкой в нижнем регистре. [namespace] — uuid.
String uuidV5(String namespace, String name) {
  final ns = namespace.replaceAll('-', '');
  final b = _sha1([
    for (var i = 0; i < 32; i += 2) int.parse(ns.substring(i, i + 2), radix: 16),
    ...utf8.encode(name),
  ]).sublist(0, 16);
  b[6] = 0x50 | (b[6] & 0x0F);
  b[8] = 0x80 | (b[8] & 0x3F);
  final hex = StringBuffer();
  for (var i = 0; i < 16; i++) {
    if (i == 4 || i == 6 || i == 8 || i == 10) hex.write('-');
    hex.write(b[i].toRadixString(16).padLeft(2, '0'));
  }
  return hex.toString();
}
