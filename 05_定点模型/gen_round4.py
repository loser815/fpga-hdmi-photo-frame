# -*- coding: utf-8 -*-
"""
Round 4: crisp / clean variants for image 4 (forest).

The complaint about the previous version was that it had too much
low-mid body, so it read as "noise".  These four candidates drop the
240..1900 Hz band and keep only the airy top, in different textures.
All blocks map onto one-pole filters, envelopes and a small sine table
(i.e. they can be ported to the FPGA without wide multipliers).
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


def white(n, rng):
    return rng.uniform(-1.0, 1.0, n)


def bands(n, rng):
    nz = white(n, rng)
    l1 = lp(nz, 1)      # ~3.8 kHz
    l2 = lp(nz, 2)      # ~1.9 kHz
    l3 = lp(nz, 3)      # ~955 Hz
    l5 = lp(nz, 5)      # ~240 Hz
    top = l1 - l2       # 1.9 .. 6 kHz   bright but not thin
    air = nz - l1       # > 3.8 kHz      very airy
    mid = l2 - l3       # 0.95 .. 1.9 kHz
    body = l3 - l5      # 240 .. 955 Hz
    return dict(nz=nz, top=top, air=air, mid=mid, body=body, l2=l2, l3=l3)


# A: continuous airy rustle, no body, gently breathing
def cand_A(n, rng):
    b = bands(n, rng)
    t = np.arange(n) / FS
    am = 0.85 + 0.15 * np.sin(2 * np.pi * t / 17.0)
    return (0.65 * b["mid"] + 1.0 * b["top"]) * am


# B: crisp grains - short bright ticks, a few per second
def cand_B(n, rng, rate=(4.0, 9.0), tau=0.030):
    b = bands(n, rng)
    env = np.zeros(n)
    t = 0
    while t < n:
        t += int(rng.uniform(1.0 / rate[1], 1.0 / rate[0]) * FS)
        if t >= n:
            break
        d = int(tau * 6 * FS)
        i = np.arange(min(d, n - t))
        atk = int(0.002 * FS) + 1
        e = np.where(i < atk, i / atk, 1.0) * np.exp(-(i / FS) / tau)
        env[t:t + i.size] += rng.uniform(0.5, 1.0) * e[:i.size]
    return env * b["top"] * 1.6 + 0.25 * b["top"]


# C: soft chime pings on a very quiet air bed
def cand_C(n, rng, f=(1700.0, 3100.0), tau=0.09):
    b = bands(n, rng)
    sig = 0.12 * b["air"]
    t = int(rng.uniform(0.05, 0.4) * FS)
    while t < n:
        f0 = rng.uniform(*f)
        tu = tau * rng.uniform(0.8, 1.3)
        d = int(min(tu * 7 * FS, n - t))
        i = np.arange(d)
        ph = 2 * np.pi * f0 * i / FS
        atk = int(0.003 * FS) + 1
        e = np.where(i < atk, i / atk, 1.0) * np.exp(-(i / FS) / tu)
        sig[t:t + d] += rng.uniform(0.5, 1.0) * e * np.sin(ph)
        t += int(rng.uniform(0.35, 1.6) * FS)
    return sig


# D: dry-leaf crackle - very short bright flecks, denser, no tone
def cand_D(n, rng, rate=(8.0, 16.0), tau=0.020):
    b = bands(n, rng)
    env = np.zeros(n)
    t = 0
    while t < n:
        t += int(rng.uniform(1.0 / rate[1], 1.0 / rate[0]) * FS)
        if t >= n:
            break
        d = int(tau * 6 * FS)
        i = np.arange(min(d, n - t))
        atk = int(0.001 * FS) + 1
        e = np.where(i < atk, i / atk, 1.0) * np.exp(-(i / FS) / tau)
        env[t:t + i.size] += rng.uniform(0.3, 1.0) * e[:i.size]
    return env * b["air"] * 1.5 + 0.45 * b["top"]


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
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "out4")
    os.makedirs(out, exist_ok=True)
    n = int(16.0 * FS)
    jobs = [
        ("A_airy", lambda r: cand_A(n, r)),
        ("B_ticks", lambda r: cand_B(n, r)),
        ("C_chime", lambda r: cand_C(n, r)),
        ("D_crackle", lambda r: cand_D(n, r)),
    ]
    for name, fn in jobs:
        rng = np.random.default_rng(abs(hash(name)) % (2 ** 32))
        sig = normalize(fn(rng), 0.5)
        p = os.path.join(out, name + ".wav")
        write_wav(p, sig)
        seg = sig[:1 << 18].astype(float) * np.hanning(1 << 18)
        P = np.abs(np.fft.rfft(seg)) ** 2
        f = np.fft.rfftfreq(1 << 18, 1 / FS)
        print("%-10s rms=%.3f centroid=%4.0fHz  %s"
              % (name, float(np.sqrt(np.mean(sig ** 2))),
                 (f * P).sum() / P.sum(), p))


if __name__ == "__main__":
    main()
