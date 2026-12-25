from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

HERE = Path(__file__).resolve().parent
SRC = HERE / "source-white-a.png"
OUT = HERE.parent.parent / "TaskFlow-纯净柔光白-手机竖屏-1080x1920.png"

W, H = 1080, 1920

src = Image.open(SRC).convert("RGB")
src_arr = np.asarray(src, dtype=np.float32)
src_mean = float(src_arr.mean())

# Keep only the ultra-low-frequency tonal distribution (pure smooth gradients, zero object detail)
low = src.resize((48, 27), Image.Resampling.BOX)
field = low.resize((W, H), Image.Resampling.BICUBIC).filter(ImageFilter.GaussianBlur(radius=110))
arr = np.asarray(field, dtype=np.float32)

# Match original A overall brightness so white softness is identical
target_mean = src_mean - 0.8
arr = arr + (target_mean - float(arr.mean()))
arr = np.clip(arr, 0.0, 255.0)

# Tiny static dither to prevent 8-bit gradient banding
rng = np.random.default_rng(7)
arr = np.clip(arr + rng.uniform(-0.4, 0.4, size=arr.shape).astype(np.float32), 0.0, 255.0).astype(np.uint8)

Image.fromarray(arr).save(OUT, optimize=True)
center_mean = float(arr[H // 2 - 140 : H // 2 + 140, W // 2 - 90 : W // 2 + 90].mean())
rg_diff = float(np.abs(arr[..., 0].astype(float) - arr[..., 1]).mean())
print(f"Saved: {OUT}")
print(f"Size bytes: {OUT.stat().st_size}")
print(f"Mean brightness: {arr.mean():.2f}, center: {center_mean:.2f}, min: {arr.min()}, R-G diff: {rg_diff:.3f}")
