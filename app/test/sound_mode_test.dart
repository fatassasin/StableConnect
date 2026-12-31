import 'package:flutter_test/flutter_test.dart';
import 'package:stableconnect/live/sound_mode.dart';

void main() {
  SoundMode mode({
    bool leaving = false,
    bool speaker = false,
    bool mic = true,
    bool bg = false,
    bool bgSound = false,
    bool raw = false,
    bool canQuiet = true,
  }) => soundMode(
    leaving: leaving,
    speaker: speaker,
    mic: mic,
    inBackground: bg,
    backgroundSound: bgSound,
    rawSound: raw,
    canQuiet: canQuiet,
  );

  test('喇叭关着：不管麦克风开没开、在不在后台，都是同一个模式（来回切 App 不重设声音）', () {
    for (final mic in [true, false]) {
      for (final bg in [true, false]) {
        for (final bgSound in [true, false]) {
          expect(mode(mic: mic, bg: bg, bgSound: bgSound), SoundMode.quiet);
        }
      }
    }
  });

  test('喇叭开着：和以前一样', () {
    expect(mode(speaker: true), SoundMode.call);
    expect(mode(speaker: true, mic: false), SoundMode.call);
    expect(mode(speaker: true, bg: true), SoundMode.background);
    expect(mode(speaker: true, bg: true, bgSound: true), SoundMode.call);
    expect(mode(speaker: true, mic: false, bg: true, bgSound: true), SoundMode.background);
  });

  test('原声播放：喇叭开着也不进"通话"；切到后台照旧；声音模块不支持时退回"通话"', () {
    expect(mode(speaker: true, raw: true), SoundMode.quiet);
    expect(mode(speaker: true, raw: true, mic: false), SoundMode.quiet);
    expect(mode(speaker: true, raw: true, bg: true), SoundMode.background);
    expect(mode(speaker: true, raw: true, bg: true, bgSound: true), SoundMode.quiet);
    expect(mode(raw: true, bg: true), SoundMode.quiet);
    expect(mode(speaker: true, raw: true, canQuiet: false), SoundMode.call);
    expect(mode(speaker: true, raw: true, leaving: true), SoundMode.ambient);
  });

  test('声音模块不支持时退回以前的做法；离开实时画面总是环境音', () {
    expect(mode(canQuiet: false), SoundMode.call);
    expect(mode(canQuiet: false, bg: true), SoundMode.background);
    expect(mode(leaving: true), SoundMode.ambient);
    expect(mode(leaving: true, speaker: true), SoundMode.ambient);
  });

  test('喇叭关着切到后台就停止录音，开着"后台声音和麦克风"时不停', () {
    bool pause({SoundMode m = SoundMode.quiet, bool mic = true, bool bg = true, bool bgSound = false}) =>
        pauseMic(mode: m, mic: mic, inBackground: bg, backgroundSound: bgSound);
    expect(pause(), isTrue);
    expect(pause(bg: false), isFalse);
    expect(pause(bgSound: true), isFalse);
    expect(pause(mic: false), isFalse);
    expect(pause(m: SoundMode.background), isFalse);
    expect(pause(m: SoundMode.call), isFalse);
  });

  test('后台无声常驻：实时画面里不管喇叭开没开都放；关掉、切走就断开、已经断开了、离开实时画面时不放', () {
    bool keep({SoundMode m = SoundMode.background, bool on = true, int secs = 300, bool bg = true, bool conn = true}) =>
        keepSilent(mode: m, enabled: on, keepSecs: secs, inBackground: bg, connected: conn);
    for (final m in [SoundMode.quiet, SoundMode.background, SoundMode.call]) {
      expect(keep(m: m), isTrue);
      expect(keep(m: m, bg: false, conn: false), isTrue); // 正在连：在前台就先放起来
      expect(keep(m: m, secs: -1), isTrue);
      expect(keep(m: m, on: false), isFalse);
      expect(keep(m: m, secs: 0), isFalse);
      expect(keep(m: m, conn: false), isFalse);
    }
    expect(keep(m: SoundMode.ambient), isFalse);
  });
}
