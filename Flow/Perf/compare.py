"""Compares the pictures of two versions pixel by pixel: compare.py <before> <now> <table.md>"""
import pathlib
import sys

import numpy as np

W, H = 324, 394
before, now, table = map(pathlib.Path, sys.argv[1:4])
lines = ["| picture | mean difference (of 255) | biggest | pixels off by more than 2 | more than 8 | PSNR dB |", "|---|---|---|---|---|---|"]
worst = []
total = np.zeros(256, np.int64)
for f in sorted(before.glob("*.rgb")):
    a = np.frombuffer(f.read_bytes(), np.uint8).reshape(H, W, 4)[..., :3].astype(int)
    b = np.frombuffer((now / f.name).read_bytes(), np.uint8).reshape(H, W, 4)[..., :3].astype(int)
    d = np.abs(a - b)
    p = d.max(axis=2)
    total += np.bincount(p.ravel(), minlength=256)
    mse = float((d.astype(float) ** 2).mean())
    psnr = 99.0 if mse == 0 else 10 * np.log10(255 ** 2 / mse)
    worst.append((float(d.mean()), int(p.max()), 100 * float((p > 2).mean()), 100 * float((p > 8).mean()), psnr))
    lines.append(f"| {f.stem} | {worst[-1][0]:.4f} | {worst[-1][1]} | {worst[-1][2]:.3f} % | {worst[-1][3]:.4f} % | {psnr:.1f} |")
for f in sorted(before.glob("*.f32")):
    a, b = (np.fromfile(d / f.name, np.float32) for d in (before, now))
    lines.append(f"| {f.stem}, amount of light | {np.abs(a - b).mean() * 255:.4f} | {np.abs(a - b).max() * 255:.2f} | | | |")
w = np.array(worst)
lines.append(f"| **all {len(w)}, mean** | {w[:, 0].mean():.4f} | {w[:, 1].mean():.1f} | {w[:, 2].mean():.3f} % | {w[:, 3].mean():.4f} % | {w[:, 4].mean():.1f} |")
lines.append(f"| **all {len(w)}, worst** | {w[:, 0].max():.4f} | {int(w[:, 1].max())} | {w[:, 2].max():.3f} % | {w[:, 3].max():.4f} % | {w[:, 4].min():.1f} |")
share = 100 * total / total.sum()
lines += ["", f"Same colour: {share[0]:.2f} % of all pixels. Off by 1: {share[1]:.2f} %. Off by 2: {share[2]:.2f} %. More: {share[3:].sum():.3f} %."]
table.write_text("\n".join(lines) + "\n", encoding="utf8")
print("\n".join(lines))
