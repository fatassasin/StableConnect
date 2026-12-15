import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// 电脑（Windows）上放界面音效：用 Windows 自带的 PlaySound 直接从内存放一段 wav。
///
/// 为什么不用 audioplayers：它在 Windows 上把播放器放回"池子"再拿出来用时，
/// 一次点击会响好几声。PlaySound 每调用一次只响一次（新的一声会盖掉还没放完的上一声，
/// 界面音效都很短，听不出来）。
class WinSound {
  WinSound._(this._data);

  final Pointer<Uint8> _data;

  static const _sndAsync = 0x0001, _sndNoDefault = 0x0002, _sndMemory = 0x0004;

  static final int Function(Pointer<Uint8>, int, int) _playSound = DynamicLibrary.open('winmm.dll')
      .lookupFunction<Int32 Function(Pointer<Uint8>, IntPtr, Uint32), int Function(Pointer<Uint8>, int, int)>(
        'PlaySoundW',
      );

  /// wav 文件的内容拷到一块一直保留的内存里（PlaySound 异步播放时要一直能读到）。
  /// volume < 1 时把声音按比例调小（只支持 16 位 PCM，别的格式原样放）
  static WinSound fromWav(Uint8List wav, {double volume = 1}) {
    final bytes = Uint8List.fromList(wav);
    if (volume < 1) _scale(bytes, volume);
    final p = malloc<Uint8>(bytes.length);
    p.asTypedList(bytes.length).setAll(0, bytes);
    return WinSound._(p);
  }

  void play() => _playSound(_data, 0, _sndMemory | _sndAsync | _sndNoDefault);

  static void _scale(Uint8List b, double volume) {
    final d = ByteData.sublistView(b);
    if (b.length < 44 || d.getUint16(34, Endian.little) != 16) return; // 不是 16 位
    var i = 12;
    while (i + 8 <= b.length) {
      final size = d.getUint32(i + 4, Endian.little);
      if (b[i] == 0x64 && b[i + 1] == 0x61 && b[i + 2] == 0x74 && b[i + 3] == 0x61) {
        // "data"
        final end = (i + 8 + size).clamp(0, b.length);
        for (var j = i + 8; j + 1 < end; j += 2) {
          d.setInt16(j, (d.getInt16(j, Endian.little) * volume).round(), Endian.little);
        }
        return;
      }
      i += 8 + size + (size & 1);
    }
  }
}
