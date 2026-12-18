import 'dart:convert';
import 'dart:math';

const serviceUuid = 'a6180001-6629-4b43-98e7-cb80bd391ae0';
const rxUuid = 'a6180003-6629-4b43-98e7-cb80bd391ae0';
const txUuid = 'a6180004-6629-4b43-98e7-cb80bd391ae0';

/// Firmware v1 uses newline-delimited UTF-8 JSON, not the retired binary draft.
List<List<int>> encodeRequest(
  int id,
  String op,
  Map<String, dynamic> args, {
  int mtu = 23,
}) {
  final body = utf8.encode(
    jsonEncode({'v': 1, 'id': id, 'op': op, 'args': args}),
  );
  if (body.length > 2048) throw const FormatException('请求超过 2048 字节');
  final bytes = [...body, 10];
  final size = min(180, mtu - 3);
  if (size < 1) throw const FormatException('无效 MTU');
  return [
    for (var i = 0; i < bytes.length; i += size)
      bytes.sublist(i, min(i + size, bytes.length)),
  ];
}

class LineDecoder {
  final List<int> _buffer = [];
  DateTime? _last;
  void clear() {
    _buffer.clear();
    _last = null;
  }

  List<Map<String, dynamic>> add(List<int> bytes) {
    final now = DateTime.now();
    if (_last != null && now.difference(_last!).inSeconds > 5) clear();
    _last = now;
    final messages = <Map<String, dynamic>>[];
    for (final byte in bytes) {
      if (byte == 10) {
        final frame = List<int>.of(_buffer);
        _buffer.clear();
        final value = jsonDecode(utf8.decode(frame));
        if (value is! Map<String, dynamic> || value['v'] != 1) {
          throw const FormatException('不支持的设备应答');
        }
        messages.add(value);
      } else {
        if (_buffer.length >= 2048 || byte == 0) {
          clear();
          throw const FormatException('设备应答长度异常');
        }
        _buffer.add(byte);
      }
    }
    return messages;
  }
}
