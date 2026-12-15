"""合成 Reach 的界面音效：新拟态按键（按下 / 松开）和滑条刻度。全部用程序从零算出来。"""
import math, random, struct, wave, sys, os

SR = 48000
out_dir = sys.argv[1]


def body(modes, n, seed):
    """几个快速衰减的振动叠在一起：(频率 Hz, 音量, 衰减毫秒)"""
    rnd = random.Random(seed)
    buf = [0.0] * n
    for f, a, d in modes:
        ph = rnd.random() * 2 * math.pi
        tau = d / 1000
        for i in range(n):
            t = i / SR
            buf[i] += a * math.exp(-t / tau) * math.sin(2 * math.pi * f * t + ph)
    return buf


def click(n, ms, amp, cutoff, seed):
    """碰撞瞬间的短噪声，用低通让它"闷"一点（cutoff 越低越闷）"""
    rnd = random.Random(seed)
    k = 1 - math.exp(-2 * math.pi * cutoff / SR)
    y = 0.0
    buf = [0.0] * n
    for i in range(n):
        y += k * (rnd.uniform(-1, 1) - y)
        buf[i] = amp * y * math.exp(-(i / SR) / (ms / 1000))
    return buf


def sound(modes, noise_ms, noise_amp, cutoff, total_ms, seed=1):
    n = int(SR * total_ms / 1000)
    a = body(modes, n, seed)
    b = click(n, noise_ms, noise_amp, cutoff, seed + 7)
    buf = [x + y for x, y in zip(a, b)]
    ramp = int(SR * 0.0003)
    for i in range(ramp):
        buf[i] *= i / ramp
    fade = int(SR * 0.004)
    for i in range(fade):
        buf[-1 - i] *= i / fade
    return buf


def save(name, buf, peak):
    m = max(abs(v) for v in buf) or 1
    with wave.open(os.path.join(out_dir, name), 'wb') as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
        w.writeframes(b''.join(struct.pack('<h', int(v / m * peak * 32767)) for v in buf))


# ---------- 按键音：按下（重一点、低一点）+ 松开（轻一点、高一点） ----------
# A 软按键：像按下一颗软软的塑料键，"嗒—嗒"
save('key-a-down.wav', sound([(310, 1.0, 11), (880, 0.45, 5), (2100, 0.15, 2)], 2.5, 0.9, 2600, 70, 1), 0.75)
save('key-a-up.wav',   sound([(520, 1.0, 6), (1450, 0.4, 3)], 1.5, 0.7, 3200, 45, 2), 0.32)
# B 硅胶键：遥控器那种硅胶按键，很闷，几乎只有"噗"
save('key-b-down.wav', sound([(210, 1.0, 16), (560, 0.35, 7)], 4, 0.8, 1200, 90, 3), 0.8)
save('key-b-up.wav',   sound([(330, 1.0, 8)], 2.5, 0.6, 1500, 50, 4), 0.22)
# C 轻触开关：更清楚的一声"咔嗒"，但不刺耳
save('key-c-down.wav', sound([(620, 1.0, 6), (1800, 0.55, 3), (3900, 0.2, 1.2)], 1.2, 1.0, 5000, 50, 5), 0.7)
save('key-c-up.wav',   sound([(900, 1.0, 4), (2500, 0.4, 2)], 0.9, 0.8, 5500, 35, 6), 0.35)

# ---------- 滑条刻度：拖动时每过一格响一下，非常短、很轻 ----------
# 细：像拨动表冠的"嘀"
save('tick-fine.wav', sound([(1700, 1.0, 1.6), (4200, 0.3, 0.8)], 0.5, 0.5, 6000, 18, 8), 0.45)
# 柔：更低更软的"哒"
save('tick-soft.wav', sound([(760, 1.0, 3), (1900, 0.3, 1.4)], 0.8, 0.5, 2500, 24, 9), 0.5)
print('ok')


# App 用的刻度音：同一个"细"，按 5 个音高各做一份（滑条越往右音调越高）
for i, k in enumerate([0.9, 0.96, 1.02, 1.08, 1.15]):
    save(f'tick-fine-{i}.wav', sound([(1700 * k, 1.0, 1.6), (4200 * k, 0.3, 0.8)], 0.5, 0.5, 6000, 18, 8), 0.45)
print('ticks ok')


# ---------- 轻点音（只有按下一声，没有松开的回弹声）：轻、舒服、不起眼 ----------
def drop(f0, f1, sweep_ms, decay_ms, total_ms, seed):
    """音高往下滑一点的软"嘀"：像一小滴水落下（f0 → f1）"""
    n = int(SR * total_ms / 1000)
    buf = [0.0] * n
    ph = 0.0
    for i in range(n):
        t = i / SR
        f = f1 + (f0 - f1) * math.exp(-t / (sweep_ms / 1000))
        ph += 2 * math.pi * f / SR
        buf[i] = math.exp(-t / (decay_ms / 1000)) * math.sin(ph)
    attack = int(SR * 0.0012)  # 1.2 毫秒淡入：没有"啪"的硬边
    for i in range(attack):
        buf[i] *= i / attack
    fade = int(SR * 0.004)
    for i in range(fade):
        buf[-1 - i] *= i / fade
    return buf

# 1 纸：指尖点在厚纸上，几乎只有一点点"沙"，最不起眼
save('tap-1-paper.wav', sound([(1250, 0.35, 2.5), (2900, 0.12, 1.2)], 3.0, 1.0, 2200, 30, 21), 0.30)
# 2 木珠（默认）：小木珠碰一下（像算盘珠），短、脆、不抢耳朵
#   （试过的另外两种木头：嗒 [(780,1,6),(1250,.6,4),(2900,.1,1.2)] 噪声 .7/.45/3200；软木 [(560,1,4.5),(1500,.2,1.8)] 噪声 1.2/.5/1600）
save('tap-2-wood.wav', sound([(1300, 1.0, 2.8), (3200, 0.3, 1.2)], 0.6, 0.4, 4000, 25, 32), 0.34)
# 3 水滴：软软的"嘀"，音高往下滑一点，最圆
save('tap-3-drop.wav', drop(1150, 720, 6, 9, 40, 23), 0.30)
print('taps ok')

