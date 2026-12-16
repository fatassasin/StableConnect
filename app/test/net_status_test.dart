import 'package:flutter_test/flutter_test.dart';
import 'package:stableconnect/live/net_status.dart';

void main() {
  NetStatus net({String kind = 'direct', int kbps = 12000, int top = 12000, int loss = 0, int rtt = 40}) =>
      NetStatus.fromJson({
        't': 'net',
        'kind': kind,
        'path': kind == 'relay' ? '中转（香港）' : '直连（IPv6）',
        'kbps': kbps,
        'fps': kbps >= 4000 ? 60 : 30,
        'top': top,
        'loss': loss,
        'rtt': rtt,
      })!;

  test('顺畅的直连是绿色', () {
    expect(netHealth(net()), NetHealth.good);
  });

  test('走中转、自动降了画质、有点丢包都是黄色', () {
    expect(netHealth(net(kind: 'relay', kbps: 1500)), NetHealth.fair);
    expect(netHealth(net(kbps: 4000)), NetHealth.fair);
    expect(netHealth(net(loss: 5)), NetHealth.fair);
  });

  test('丢包很多或者画面一直没来是红色', () {
    expect(netHealth(net(loss: 15)), NetHealth.bad);
    expect(netHealth(net(), noPicture: true), NetHealth.bad);
    expect(netHealth(null), NetHealth.unknown);
  });

  test('一行字说清楚线路、画质、收到的帧数、丢包和延迟', () {
    final n = net(kind: 'relay', kbps: 1500, loss: 3, rtt: 180);
    expect(netSummary(n, receivedFps: 28.6), '中转（香港） · 自动降到 1.5 Mbps · 收到 29/30 帧 · 丢包 3% · 延迟 180 ms');
    expect(netSummary(n, compact: true), '中转 · 已降画质 · 丢包 3%');
    expect(
      netSummary(n, receivedFps: 28.6, traffic: 1450000),
      '中转（香港） · 自动降到 1.5 Mbps · 流量 1.4 MB/秒 · 收到 29/30 帧 · 丢包 3% · 延迟 180 ms',
    );
    expect(netSummary(n, compact: true, traffic: 1450000), '中转 · 已降画质 · 丢包 3%');
    expect(NetStatus.traffic(320400), '320 KB/秒');
    expect(netSummary(net(loss: -1, rtt: 0)), '直连（IPv6） · 12 Mbps');
  });

  test('用 H.265 时完整的一行里写出来', () {
    final n = NetStatus.fromJson({
      'kind': 'direct',
      'path': '直连（IPv6）',
      'kbps': 4000,
      'fps': 60,
      'top': 4000,
      'codec': 'H.265',
    })!;
    expect(netSummary(n), '直连（IPv6） · 4 Mbps H.265');
    expect(netSummary(n, compact: true), '直连');
  });

  test('路上排队时间：完整的一行里超过 30 ms 才写，超过 80 ms 变黄；电脑发了几帧也读得到', () {
    NetStatus at(int queue) => NetStatus.fromJson({
      'kind': 'direct',
      'path': '直连（IPv6）',
      'kbps': 4000,
      'fps': 60,
      'top': 4000,
      'loss': 0,
      'queue': queue,
      'sent': 42,
    })!;
    expect(netSummary(at(10)), '直连（IPv6） · 4 Mbps · 丢包 0%');
    expect(netSummary(at(120)), '直连（IPv6） · 4 Mbps · 丢包 0% · 排队 120 ms');
    expect(netSummary(at(120), compact: true), '直连 · 丢包 0%');
    expect(netHealth(at(10)), NetHealth.good);
    expect(netHealth(at(120)), NetHealth.fair);
    expect(at(10).sent, 42);
    final old = NetStatus.fromJson({'kind': 'direct', 'kbps': 4000, 'fps': 60, 'top': 4000})!;
    expect(old.queue, -1);
    expect(old.sent, -1);
  });

  test('纠错包：开了才在完整的一行里写"纠错 +N%"', () {
    final m = {'kind': 'direct', 'path': '直连（IPv6）', 'kbps': 4000, 'fps': 60, 'top': 4000, 'loss': 2};
    final on = NetStatus.fromJson({...m, 'fec': 15})!;
    expect(netSummary(on), '直连（IPv6） · 4 Mbps · 丢包 2% · 纠错 +15%');
    expect(netSummary(on, compact: true), '直连 · 丢包 2%');
    expect(netSummary(NetStatus.fromJson(m)!), '直连（IPv6） · 4 Mbps · 丢包 2%');
    expect(
      netSummary(NetStatus.fromJson({...m, 'fec': 30, 'fecAuto': true})!),
      '直连（IPv6） · 4 Mbps · 丢包 2% · 纠错 自动 +30%',
    );
    expect(netSummary(NetStatus.fromJson({...m, 'fec': 0, 'fecAuto': true})!), '直连（IPv6） · 4 Mbps · 丢包 2% · 纠错 自动 待命');
  });
}
