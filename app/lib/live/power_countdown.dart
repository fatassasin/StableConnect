import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';

// 关机 / 重启只在手机上提示一次：点了就弹倒计时，电脑那边同时开始默默计时（不再弹 Windows 自己的提示），
// 到点电脑直接关。倒计时窗里能取消、能马上关；退出 App 或清掉后台不影响（计时在电脑上）。
// 秒数在"编辑快捷键"里关机 / 重启的修改窗口里填，不设上限。

/// 关机 / 重启。[seconds] <= 0：不倒计时，马上关。返回出错提示（null = 好了，或者取消了）
Future<String?> runPowerOff(BuildContext context, RemoteApi api, {required bool restart, required int seconds}) async {
  Future<String> go(int s) => restart ? api.restart(delaySeconds: s) : api.shutdown(delaySeconds: s);
  try {
    await go(seconds < 0 ? 0 : seconds);
  } on ApiException catch (e) {
    return e.message;
  } catch (e) {
    return '$e';
  }
  if (seconds <= 0 || !context.mounted) return null;
  return showDialog<String>(
    context: context,
    useRootNavigator: false, // 弹在 App 自己里面（模拟器里不跑到手机框外面）
    barrierDismissible: false,
    builder: (_) =>
        PowerCountdown(name: restart ? '重启' : '关机', seconds: seconds, onCancel: api.cancelShutdown, onNow: () => go(0)),
  );
}

/// "1:05:09" / "2:30" / "45 秒"
String powerCountdownText(int s) {
  String two(int v) => v.toString().padLeft(2, '0');
  if (s >= 3600) return '${s ~/ 3600}:${two(s % 3600 ~/ 60)}:${two(s % 60)}';
  if (s >= 60) return '${s ~/ 60}:${two(s % 60)}';
  return '$s 秒';
}

class PowerCountdown extends StatefulWidget {
  const PowerCountdown({
    super.key,
    required this.name,
    required this.seconds,
    required this.onCancel,
    required this.onNow,
    this.now = DateTime.now,
  });

  final String name;
  final int seconds;
  final Future<String> Function() onCancel;
  final Future<String> Function() onNow;

  /// 现在几点（测试里换成假时钟）
  final DateTime Function() now;

  @override
  State<PowerCountdown> createState() => _PowerCountdownState();
}

class _PowerCountdownState extends State<PowerCountdown> {
  // 按到点的时刻算，不按跳了几下算：App 在后台时计时器会停，回来照样对得上电脑那边
  late final DateTime end;
  late int left = widget.seconds;
  Timer? timer;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    end = widget.now().add(Duration(seconds: widget.seconds));
    timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      final l = (end.difference(widget.now()).inMilliseconds / 1000).ceil();
      if (l <= 0) {
        timer?.cancel();
        if (mounted) Navigator.pop(context); // 电脑那边到点自己关
        return;
      }
      if (l != left) setState(() => left = l);
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> act(Future<String> Function() f) async {
    if (busy) return;
    setState(() => busy = true);
    HapticFeedback.lightImpact();
    String? err;
    try {
      await f();
    } on ApiException catch (e) {
      err = e.message;
    } catch (e) {
      err = '$e';
    }
    timer?.cancel();
    if (mounted) Navigator.pop(context, err);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const ValueKey('power-countdown'),
      title: Text('${powerCountdownText(left)}后${widget.name}'),
      actions: [
        TextButton(
          key: const ValueKey('power-cancel'),
          onPressed: busy ? null : () => act(widget.onCancel),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('power-now'),
          onPressed: busy ? null : () => act(widget.onNow),
          child: Text('马上${widget.name}'),
        ),
      ],
    );
  }
}

/// 修改关机 / 重启快捷键时的倒计时秒数框：直接填，只收数字，不设上限
class PowerDelayField extends StatefulWidget {
  const PowerDelayField({
    super.key,
    required this.seconds,
    required this.onChanged,
    this.color = Colors.white,
    this.fill = const Color(0x22FFFFFF),
  });

  final int seconds;
  final ValueChanged<int> onChanged;
  final Color color, fill;

  @override
  State<PowerDelayField> createState() => _PowerDelayFieldState();
}

class _PowerDelayFieldState extends State<PowerDelayField> {
  late final controller = TextEditingController(text: '${widget.seconds}');

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(color: widget.color, fontSize: 14);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 52,
          height: 30,
          child: TextField(
            controller: controller,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            textAlign: TextAlign.center,
            style: style,
            cursorColor: widget.color,
            decoration: InputDecoration(
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
              filled: true,
              fillColor: widget.fill,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
            ),
            onChanged: (t) {
              final v = int.tryParse(t);
              if (v != null) widget.onChanged(v.clamp(0, 2147483647)); // 电脑那边按 32 位整数收，约 68 年
            },
          ),
        ),
        const SizedBox(width: 4),
        Text('秒', style: TextStyle(color: widget.color.withValues(alpha: 0.55), fontSize: 13)),
      ],
    );
  }
}
