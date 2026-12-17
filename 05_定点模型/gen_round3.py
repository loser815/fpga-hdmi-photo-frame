# -*- coding: utf-8 -*-
"""
Round 3
  leaves : L2 brightness, but with gaps between gusts and a slowly morphing
           timbre (dark band <-> bright top) so it never sits on one tone
  water  : low muffled onset that resolves into a clear bright ring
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


# ----------------------------------------------------------------------------
# leaves: morphing timbre + breath gaps
# ----------------------------------------------------------------------------
def leaves_morph(n, rng, morph_s=14.0, top_min=0.12, top_max=1.05,
                 gap_s=(2.2, 4.5), gap_len=(0.25, 0.65), gap_floor=0.06):
    nz = white(n, rng)
    low = lp(nz, 5)          # < 240 Hz
    l2 = lp(nz, 2)           # < 1900 Hz
    l1 = lp(nz, 1)           # < 6000 Hz
    dark = (l2 - low) * 0.9
    bright = (l1 - l2) * 1.0

    t = np.arange(n) / FS
    # timbre travels between "dark leaves" and "airy leaves" every morph_s
    g = top_min + (top_max - top_min) * (0.5 - 0.5 * np.cos(2 * np.pi * t / morph_s))
    band = dark + g * bright

    breath = 1.0 + 0.12 * np.sin(2 * np.pi * t / 23.0 + 1.1)

    # gentle gaps: level falls to gap_floor then comes back
    gate = np.ones(n)
    tt = 0.0
    while tt < t[-1]:
        tt += rng.uniform(*gap_s)
        start = int(tt * FS)
        if start >= n:
            break
        L = int(rng.uniform(*gap_len) * FS)
        ramp = int(0.12 * FS)
        seg = min(L, n - start)
        # down ramp, hold, up ramp
        e = np.ones(seg) * gap_floor
        a = min(ramp, seg)
        e[:a] = np.linspace(1.0, gap_floor, a)
        if seg > 2 * a:
            b = min(ramp, seg - a)
            e[-b:] = np.linspace(gap_floor, 1.0, b)
        gate[start:start + seg] = np.minimum(gate[start:start + seg], e)
        tt += L / FS

    sig = band * breath * gate + 0.22 * lp(nz, 6) * breath
    return sig


# ----------------------------------------------------------------------------
# water: muffled plop that ends with a clear bright ring
# ----------------------------------------------------------------------------
def water_glint(n, rng, f_lo=(190.0, 260.0), f_hi=(1150.0, 1650.0),
                tau_lo=0.085, tau_hi=0.22, fade_in=0.055,
                gap=(2.0, 4.0), bed=0.10, hi_amp=0.75):
    nz = white(n, rng)
    sig = bed * lp(nz, 6)
    soft = lp(nz, 2)          # used to muffle the very first part

    t0 = int(rng.uniform(0.15, 0.7) * FS)
    while t0 < n:
        flo = rng.uniform(*f_lo)
        fhi = rng.uniform(*f_hi)
        tlo = tau_lo * rng.uniform(0.85, 1.25)
        thi = tau_hi * rng.uniform(0.85, 1.30)
        dur = int(min((thi * 7 + fade_in) * FS, n - t0))
        if dur <= 0:
            break
        i = np.arange(dur)
        ti = i / FS

        # --- muffled body: low sine, slight downward bend, soft attack
        ph_lo = 2 * np.pi * np.cumsum(flo * (1 - 0.28 * (1 - np.exp(-ti / (tlo * 0.6))))) / FS
        atk = int(0.014 * FS) + 1
        a_lo = np.where(i < atk, 0.5 - 0.5 * np.cos(np.pi * i / atk), 1.0)
        e_lo = a_lo * np.exp(-ti / tlo)
        body = np.sin(ph_lo) * e_lo
        # a second low partial gives it weight instead of an edge
        body += 0.35 * np.sin(2 * ph_lo) * e_lo

        # --- clear ring: arrives late, decays slowly, slight upward shimmer
        ph_hi = 2 * np.pi * np.cumsum(fhi * (1 + 0.04 * (1 - np.exp(-ti / 0.09)))) / FS
        fi = np.clip((ti - fade_in) / 0.030, 0.0, 1.0)      # 30 ms fade in
        e_hi = fi * np.exp(-np.maximum(ti - fade_in, 0.0) / thi)
        ring = hi_amp * np.sin(ph_hi) * e_hi

        seg = (body + ring) * rng.uniform(0.7, 1.0)
        sig[t0:t0 + dur] += seg
        t0 += int(rng.uniform(*gap) * FS)
    return sig


# ----------------------------------------------------------------------------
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
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "out3")
    os.makedirs(out, exist_ok=True)
    n = int(20.0 * FS)

    jobs = [
        # 1 leaves: medium gaps, clear timbre travel
        ("L3a_leaves_gappy", lambda r: leaves_morph(
            n, r, morph_s=14.0, top_min=0.10, top_max=1.10,
            gap_s=(2.2, 4.5), gap_len=(0.30, 0.70), gap_floor=0.08)),
        # 2 leaves: more frequent, deeper gaps, slower morph
        ("L3b_leaves_breathy", lambda r: leaves_morph(
            n, r, morph_s=22.0, top_min=0.05, top_max=1.25,
            gap_s=(1.6, 3.2), gap_len=(0.35, 0.85), gap_floor=0.02)),
        # 3 water: short muffled start, clear ring tail
        ("W4a_water_glint", lambda r: water_glint(
            n, r, f_lo=(190, 250), f_hi=(1200, 1600),
            tau_lo=0.075, tau_hi=0.20, fade_in=0.050, hi_amp=0.80)),
        # 4 water: softer onset, longer clearer ring
        ("W4b_water_ring", lambda r: water_glint(
            n, r, f_lo=(170, 220), f_hi=(900, 1250),
            tau_lo=0.095, tau_hi=0.30, fade_in=0.075, hi_amp=0.95,
            gap=(2.4, 4.6))),
    ]
    for name, fn in jobs:
        rng = np.random.default_rng(abs(hash(name)) % (2 ** 32))
        sig = normalize(fn(rng), 0.5)
        p = os.path.join(out, name + ".wav")
        write_wav(p, sig)
        print("%-20s rms=%.3f  %s" % (name, float(np.sqrt(np.mean(sig ** 2))), p))


if __name__ == "__main__":
    main()
