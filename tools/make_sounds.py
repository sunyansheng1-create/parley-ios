"""Generate the bundled ringtones (16-bit mono WAV, 28 s each, loopable) so no audio assets are needed.

CallKit plays a custom ringtone file once (max 30 s), so every file is a full 28 s of ringing."""
import math, os, random, struct, wave

SR = 16000
LEN = 28.0
OUT = os.path.join(os.path.dirname(__file__), "..", "Parley", "Sounds")
os.makedirs(OUT, exist_ok=True)
random.seed(7)


def fade(i, n, a=0.004, r=0.01):
    t = i / SR
    d = n / SR
    return max(0.0, min(1.0, t / a, (d - t) / r))


def tone(freqs, dur, amp=0.6, decay=0.0, harm=(1.0,), square=False):
    n = int(dur * SR)
    out = []
    for i in range(n):
        t = i / SR
        v = 0.0
        for f in freqs:
            for k, h in enumerate(harm, 1):
                v += h * math.sin(2 * math.pi * f * k * t)
        v /= max(1, len(freqs))
        if square:
            v = max(-1.0, min(1.0, v * 2.2))
        e = fade(i, n)
        if decay:
            e *= math.exp(-decay * t)
        out.append(amp * v * e)
    return out


def silence(dur):
    return [0.0] * int(dur * SR)


def mix(a, b):
    n = max(len(a), len(b))
    return [(a[i] if i < len(a) else 0.0) + (b[i] if i < len(b) else 0.0) for i in range(n)]


def fill(pattern):
    """Repeat a pattern until LEN seconds."""
    total = int(LEN * SR)
    out = []
    while len(out) < total:
        out += pattern
    return out[:total]


def save(name, samples):
    peak = max(1e-9, max(abs(s) for s in samples))
    g = 0.92 / peak if peak > 0.92 else 1.0
    with wave.open(os.path.join(OUT, name), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(b"".join(struct.pack("<h", int(max(-1, min(1, s * g)) * 32767)) for s in samples))


# 闹钟: the classic digital alarm clock, four sharp beeps then a short gap (default)
beep = tone([2700], 0.07, amp=0.8, harm=(1.0, 0.35), square=True)
alarm = []
for _ in range(4):
    alarm += beep + silence(0.07)
alarm += silence(0.45)
save("ring_alarm.wav", fill(alarm))

# 清脆铃声: bright bell strikes
def bell(f, amp=0.7):
    a = tone([f], 1.0, amp=amp, decay=4.5)
    b = tone([f * 2.76], 1.0, amp=amp * 0.45, decay=7.0)
    c = tone([f * 5.4], 1.0, amp=amp * 0.25, decay=10.0)
    return mix(mix(a, b), c)

b1 = bell(1318.5)
bellp = mix(b1, silence(0.0)) [: int(0.55 * SR)] + mix(bell(1318.5), silence(0.0))[: int(0.55 * SR)]
bellp += bell(1760.0)[: int(0.9 * SR)] + silence(0.5)
save("ring_bell.wav", fill(bellp))

# 警报: two-tone rising/falling siren
siren = []
for cyc in range(2):
    n = int(0.8 * SR)
    ph = 0.0
    for i in range(n):
        f = 650 + 650 * (i / n)
        ph += 2 * math.pi * f / SR
        siren.append(0.7 * math.sin(ph) * fade(i, n, 0.01, 0.01))
    ph = 0.0
    for i in range(n):
        f = 1300 - 650 * (i / n)
        ph += 2 * math.pi * f / SR
        siren.append(0.7 * math.sin(ph) * fade(i, n, 0.01, 0.01))
save("ring_siren.wav", fill(siren))

# 震撼: kick drum + synth stab, impactful
def kick():
    n = int(0.35 * SR)
    out, ph = [], 0.0
    for i in range(n):
        t = i / SR
        f = 40 + 110 * math.exp(-t * 28)
        ph += 2 * math.pi * f / SR
        out.append(0.95 * math.sin(ph) * math.exp(-t * 9))
    return out


def stab(f):
    return tone([f, f * 1.5, f * 2.0], 0.22, amp=0.55, decay=6.0, harm=(1.0, 0.5, 0.3), square=True)


imp = mix(kick(), stab(220)) + silence(0.2)
imp = imp[: int(0.55 * SR)] + mix(kick(), stab(220))[: int(0.55 * SR)] + mix(kick(), stab(330))[: int(0.4 * SR)]
imp += mix(kick(), stab(440))[: int(0.5 * SR)] + silence(0.45)
save("ring_impact.wav", fill(imp))

# 经典电话
classic = tone([440, 480], 0.45, amp=0.7) + silence(0.15) + tone([440, 480], 0.45, amp=0.7) + silence(1.95)
save("ring_classic.wav", fill(classic))

# 轻柔琶音
soft = []
for f in (523.25, 659.25, 783.99, 1046.5):
    soft += tone([f], 0.32, amp=0.6, decay=4.0)
save("ring_soft.wav", fill(soft + silence(1.4)))

# 电子滴滴
dig = []
for _ in range(3):
    dig += tone([1320], 0.09, amp=0.7) + silence(0.08)
dig += silence(0.15)
for _ in range(3):
    dig += tone([1320], 0.09, amp=0.7) + silence(0.08)
save("ring_digital.wav", fill(dig + silence(1.2)))

# 仅震动: silent so only vibration is felt
save("ring_silent.wav", silence(LEN))

# ringback heard by the caller while waiting
save("ringback.wav", tone([425], 1.0, amp=0.3) + silence(3.0))
print("ok", sorted(os.listdir(OUT)))
