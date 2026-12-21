import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:stableconnect/ui/step_loader.dart';

void main() {
  test('音效加载到一半进了实时画面：做完手上这一步就停，离开后从没做的接着做', () async {
    final done = <int>[];
    final second = Completer<void>();
    var live = false;
    final loader = StepLoader([
      () async => done.add(0),
      () async {
        await second.future;
        done.add(1);
      },
      () async => done.add(2),
    ], paused: () => live);

    unawaited(loader.run());
    await pumpEventQueue();
    expect(done, [0]);

    live = true; // 进实时画面
    var idle = false;
    unawaited(loader.idle.then((_) => idle = true));
    await pumpEventQueue();
    expect(idle, isFalse); // 手上这一步还没完，要等
    second.complete();
    await pumpEventQueue();
    expect(done, [0, 1]); // 第三步没做
    expect((idle, loader.done), (true, false));

    await loader.run(); // 还在实时画面里：什么都不做
    expect(done, [0, 1]);

    live = false;
    await loader.run();
    expect(done, [0, 1, 2]);
    expect(loader.done, isTrue);
  });

  test('App 一打开就进了实时画面：一步都不做，也不用等', () async {
    var n = 0;
    final loader = StepLoader([() async => n++], paused: () => true);
    await loader.run();
    await loader.idle;
    expect(n, 0);
  });
}
