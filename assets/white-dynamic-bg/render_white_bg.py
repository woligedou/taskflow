import subprocess
from pathlib import Path

import numpy as np
from PIL import Image

HERE = Path(__file__).resolve().parent
SRC = HERE / "source-white-a.png"
OUT = HERE.parent.parent / "TaskFlow-纯白动态背景-5s.mp4"
LOG = HERE / "ffmpeg_render.log"

W, H = 1920, 1080
FPS = 30
DURATION = 5
N = FPS * DURATION  # 150 frames

img = Image.open(SRC).convert("RGB")
sw, sh = img.size
target_ratio = W / H
src_ratio = sw / sh
if src_ratio > target_ratio:
    new_w = int(round(sh * target_ratio))
    left = (sw - new_w) // 2
    img = img.crop((left, 0, left + new_w, sh))
else:
    new_h = int(round(sw / target_ratio))
    top = (sh - new_h) // 2
    img = img.crop((0, top, sw, top + new_h))
img = img.resize((W, H), Image.Resampling.LANCZOS)
base = np.asarray(img, dtype=np.float32)

yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
xn = xx / W
yn = yy / H

# Precompute spatial phase terms once
sp1 = (2.0 * np.pi) * (0.85 * xn + 0.35 * yn)
sp2 = (2.0 * np.pi) * (0.45 * xn - 0.70 * yn)

# Static tiny tileable dither pattern (no temporal flicker, prevents 8-bit banding)
rng = np.random.default_rng(42)
small_dither = rng.uniform(-0.45, 0.45, size=(64, 64)).astype(np.float32)
reps_y = int(np.ceil(H / 64))
reps_x = int(np.ceil(W / 64))
dither = np.tile(small_dither, (reps_y, reps_x))[:H, :W][..., None]

cmd = [
    "ffmpeg", "-y", "-v", "warning",
    "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS),
    "-i", "-",
    "-c:v", "libx264", "-preset", "medium", "-crf", "14",
    "-pix_fmt", "yuv420p", "-movflags", "+faststart", "-an",
    str(OUT),
]

frames_sample = {}
with open(LOG, "wb") as logf:
    proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=logf)
    try:
        for i in range(N):
            phase = (i / N) * 2.0 * np.pi

            wave1 = np.sin(sp1 - phase)
            cx = 0.5 + 0.24 * np.cos(phase)
            cy = 0.5 + 0.20 * np.sin(phase)
            glow = np.exp(-(((xn - cx) ** 2) / (2 * 0.36 ** 2) + ((yn - cy) ** 2) / (2 * 0.42 ** 2)))
            glow -= float(glow.mean())
            wave2 = np.sin(sp2 + 2.0 * phase)

            delta = 3.2 * wave1 + 8.5 * glow + 1.8 * wave2
            frame = np.clip(base + delta[..., None] + dither, 0.0, 255.0).astype(np.uint8)

            if i in (0, 37, 75, 112):
                frames_sample[i] = frame.copy()

            proc.stdin.write(frame.tobytes())
        proc.stdin.close()
        ret = proc.wait(timeout=60)
    finally:
        if proc.poll() is None:
            proc.kill()

if ret != 0:
    raise RuntimeError(f"ffmpeg failed ({ret}): {LOG.read_text(errors='ignore')[-1500:]}")

for idx, arr in frames_sample.items():
    Image.fromarray(arr).save(HERE / f"sample_frame_{idx:03d}.png")

print(f"Saved MP4: {OUT}")
print(f"MP4 size bytes: {OUT.stat().st_size}")
print(f"Base mean brightness (0-255): {float(base.mean()):.2f}")
