import 'package:material_ui/material_ui.dart';

import '../api.dart';

/// 顶部工具栏"电脑音量"点开后的小卡片：只有一根滑动条 + 百分比。
/// 拖动时边拖边改（上一个请求没回来就只记最新的值，回来了再发，不会把电脑堵住）
class PcVolumeSlider extends StatefulWidget {
  const PcVolumeSlider({super.key, required this.api});

  final RemoteApi api;

  @override
  State<PcVolumeSlider> createState() => _PcVolumeSliderState();
}

class _PcVolumeSliderState extends State<PcVolumeSlider> {
  double? _level;
  String? _error;
  bool _busy = false;
  int? _pending;

  @override
  void initState() {
    super.initState();
    widget.api
        .volume()
        .then((v) {
          if (mounted) setState(() => _level = v.level.toDouble());
        })
        .catchError((Object e) {
          if (mounted) setState(() => _error = e is ApiException ? e.message : '读不到电脑音量');
        });
  }

  void _push(int v) {
    if (_busy) {
      _pending = v;
      return;
    }
    _busy = true;
    widget.api
        .setVolume(v)
        .then<void>((_) {
          if (mounted && _error != null) setState(() => _error = null);
        })
        .catchError((Object e) {
          if (mounted) setState(() => _error = e is ApiException ? e.message : '改不了电脑音量');
        })
        .whenComplete(() {
          _busy = false;
          final p = _pending;
          _pending = null;
          if (p != null && p != v) _push(p);
        });
  }

  @override
  Widget build(BuildContext context) {
    final level = _level;
    return SizedBox(
      height: 56,
      child: Padding(
        padding: const EdgeInsets.only(left: 6, right: 16),
        child: level == null && _error != null
            ? Center(
                child: Text(_error!, style: const TextStyle(color: Colors.white54, fontSize: 13)),
              )
            : Row(
                children: [
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 4,
                        activeTrackColor: Colors.white,
                        inactiveTrackColor: Colors.white24,
                        thumbColor: Colors.white,
                        overlayColor: Colors.white12,
                        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 9),
                      ),
                      child: Slider(
                        key: const ValueKey('pc-volume-slider'),
                        value: level ?? 0,
                        max: 100,
                        onChanged: level == null
                            ? null
                            : (v) {
                                setState(() => _level = v);
                                _push(v.round());
                              },
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 42,
                    child: Text(
                      level == null ? '…' : '${level.round()}%',
                      key: const ValueKey('pc-volume-text'),
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 14,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
