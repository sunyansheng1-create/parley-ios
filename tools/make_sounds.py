"""Generate the bundled ringtones (16-bit mono WAV) so no audio assets are needed."""
import math, os, struct, wave

SR = 22050
OUT = os.path.join(os.path.dirname(__file__), "..", "Parley", "Sounds")
os.makedirs(OUT, exist_ok=True)


def env(i, n, a=0.01, r=0.04):
    t = i / SR
    d = n / SR
    return min(1.0, t / a, (d - t) / r)


def tone(freqs, dur, amp=0.45, decay=0.0):
    n = int(dur * SR)
    out = []
    for i in range(n):
        t = i / SR
        v = sum(math.sin(2 * math.pi * f * t) for f in freqs) / len(freqs)
        e = max(0.0, env(i, n))
        if decay:
            e *= math.exp(-decay * t)
        out.append(amp * v * e)
    return out


def silence(dur):
    return [0.0] * int(dur * SR)


def save(name, samples):
    with wave.open(os.path.join(OUT, name), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(b"".join(struct.pack("<h", int(max(-1, min(1, s)) * 32767)) for s in samples))


# classic phone ring: two bursts, pause
save("ring_classic.wav", tone([440, 480], 0.45) + silence(0.15) + tone([440, 480], 0.45) + silence(1.95))
# soft arpeggio
soft = []
for f in (523.25, 659.25, 783.99, 1046.5):
    soft += tone([f], 0.32, amp=0.5, decay=4.0)
save("ring_soft.wav", soft + silence(1.7))
# digital beeps
dig = []
for _ in range(3):
    dig += tone([1320], 0.09, amp=0.5) + silence(0.08)
dig += silence(0.15)
for _ in range(3):
    dig += tone([1320], 0.09, amp=0.5) + silence(0.08)
save("ring_digital.wav", dig + silence(1.6))
# vibrate-only: silent loop so only the vibration is felt
save("ring_silent.wav", silence(3.0))
# ringback heard by the caller while waiting
save("ringback.wav", tone([425], 1.0, amp=0.3) + silence(3.0))
print("ok", os.listdir(OUT))
