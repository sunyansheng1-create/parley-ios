"""Import the web chat-room sounds (proxy-portal-work/static) into the iOS app."""
import shutil, wave, os
SRC = r"C:\Users\min\proxy-portal-work\static"
OUT = os.path.join(os.path.dirname(__file__), "..", "Parley", "Sounds")
w = wave.open(os.path.join(SRC, "ring.wav"))
params, frames = w.getparams(), w.readframes(w.getnframes())
with wave.open(os.path.join(OUT, "ring_lounge.wav"), "wb") as o:   # 5 cycles = 25 s (< CallKit's 30 s limit)
    o.setparams(params)
    o.writeframes(frames * 5)
shutil.copy(os.path.join(SRC, "chime.wav"), os.path.join(OUT, "chime.wav"))
shutil.copy(os.path.join(SRC, "ringback.wav"), os.path.join(OUT, "ringback.wav"))
