"""Generate android/app/src/main/res/raw/ring.wav: a 30 s phone-style ringtone (played by the notification channel)."""
import math, struct, wave, os

RATE = 16000
OUT = os.path.join(os.path.dirname(__file__), "..", "android", "app", "src", "main", "res", "raw", "ring.wav")
os.makedirs(os.path.dirname(OUT), exist_ok=True)


def tone(freqs, dur, vol=0.55):
    n = int(RATE * dur)
    out = []
    for i in range(n):
        t = i / RATE
        env = min(1.0, i / (RATE * 0.01), (n - i) / (RATE * 0.02))        # short fade in/out: no clicks
        v = sum(math.sin(2 * math.pi * f * t) for f in freqs) / len(freqs)
        out.append(int(32767 * vol * env * v))
    return out


def silence(dur):
    return [0] * int(RATE * dur)


# "ding-ding-ding-ding ... pause" repeated; 4 s per cycle
cycle = []
for f in (988, 784, 988, 784):
    cycle += tone([f, f * 2], 0.16) + silence(0.06)
cycle += silence(0.35)
for f in (988, 784, 988, 784):
    cycle += tone([f, f * 2], 0.16) + silence(0.06)
cycle += silence(2.0)

samples = []
while len(samples) < RATE * 30:
    samples += cycle
samples = samples[: RATE * 30]

with wave.open(OUT, "wb") as w:
    w.setnchannels(1)
    w.setsampwidth(2)
    w.setframerate(RATE)
    w.writeframes(b"".join(struct.pack("<h", s) for s in samples))
print(OUT, os.path.getsize(OUT) // 1024, "KB")
