# -*- coding: utf-8 -*-
"""
Round 5: chime clusters for image 4.

Chosen texture = the "wind chime" candidate (C), but each event is now a
cluster of 2-3 short pings instead of a single one.
"""
import os
import wave

import numpy as np

FS = 48000


def lp(x, k):
    a = 2.0 ** (-k)
    n = x.size
    m = int(min(n, np.ceil(np.log(1e-6) / np.log(max(1.0 - a, 1e-9)))))
    h = a * (1.0 - a) ** np.arange(m)
    return np.convolve(x, h)[:n]


def chime_clusters(n, rng, f_rng=(1700.0, 3100.0), tau=0.09, tau_jit=0.25,
                   in_gap=(0.10, 0.32), cluster_gap=(1.2, 2.6),
                   n_min=2, n_max=3, h2=0.15, bed=0.12):
    nz = rng.uniform(-1.0, 1.0, n)
    sig = bed * (nz - lp(nz, 1))          # very quiet air under the chimes

    t = int(rng.uniform(0.10, 0.50) * FS)
    while t < n:
        k = int(rng.integers(n_min, n_max + 1))
        for _ in range(k):
            f0 = rng.uniform(*f_rng)
            tu = tau * rng.uniform(1.0 - tau_jit, 1.0 + tau_jit)
            d = int(min(tu * 8 * FS, n - t))
            if d <= 0:
                break
            i = np.arange(d)
            ph = 2 * np.pi * f0 * i / FS
            atk = int(0.003 * FS) + 1
            e = np.where(i < atk, i / atk, 1.0) * np.exp(-(i / FS) / tu)
            body = np.sin(ph) + h2 * np.sin(2 * ph) * np.exp(-(i / FS) / (tu * 0.6))
            sig[t:t + d] += rng.uniform(0.55, 1.0) * e * body
            t += int(rng.uniform(*in_gap) * FS)
            if t >= n:
                break
        t += int(rng.uniform(*cluster_gap) * FS)
    return sig


def normalize(sig, peak=0.5):
    m = np.max(np.abs(sig))
    return sig * (peak / m) if m > 0 else sig


def write_wav(path, sig, fs=FS):
    x = np.clip(sig, -1.0, 1.0)
    pcm = (x * 32767.0).astype(np.int16)
    st = np.repeat(pcm[:, None], 2, axis=1).tobytes()
    with wave.open(path, "wb") as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(fs)
        w.writeframes(st)


def main():
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "out5")
    os.makedirs(out, exist_ok=True)
    n = int(16.0 * FS)
    jobs = [
        # E: warm chimes, longer ring, clusters of 2-3
        ("E_chime_pair", lambda r: chime_clusters(
            n, r, f_rng=(1700, 3100), tau=0.10, in_gap=(0.12, 0.34),
            cluster_gap=(1.3, 2.8), h2=0.15)),
        # F: brighter and crisper, shorter ring, tighter clusters
        ("F_chime_crisp", lambda r: chime_clusters(
            n, r, f_rng=(2200, 3600), tau=0.065, in_gap=(0.09, 0.26),
            cluster_gap=(1.1, 2.4), h2=0.22, bed=0.10)),
    ]
    for name, fn in jobs:
        rng = np.random.default_rng(abs(hash(name)) % (2 ** 32))
        sig = normalize(fn(rng), 0.5)
        p = os.path.join(out, name + ".wav")
        write_wav(p, sig)
        seg = sig[:1 << 18].astype(float) * np.hanning(1 << 18)
        P = np.abs(np.fft.rfft(seg)) ** 2
        f = np.fft.rfftfreq(1 << 18, 1 / FS)
        print("%-16s rms=%.3f centroid=%4.0fHz  %s"
              % (name, float(np.sqrt(np.mean(sig ** 2))),
                 (f * P).sum() / P.sum(), p))


if __name__ == "__main__":
    main()
