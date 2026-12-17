# -*- coding: utf-8 -*-
"""
Round 2: continuous leaf rustle + softer water drops.

Kept as a float model at 48 kHz so candidates can be auditioned before a
bitstream is built. Every block maps onto cheap FPGA arithmetic
(one-pole filters, phase accumulators, small LUTs).
"""
import os
import wave

import numpy as np

FS = 48000


def lp(x, k):
    """y += (x - y) >> k   ->   one-pole low pass, fc ~= FS * 2^-k / (2*pi)"""
    a = 2.0 ** (-k)
    n = x.size
    m = int(min(n, np.ceil(np.log(1e-6) / np.log(max(1.0 - a, 1e-9)))))
    h = a * (1.0 - a) ** np.arange(m)
    return np.convolve(x, h)[:n]


def white(n, rng):
    return rng.uniform(-1.0, 1.0, n)


# ----------------------------------------------------------------------------
# continuous leaf rustle
#   band 240..1900 Hz noise (soft "sha-sha", no top-end hiss)
#   + very slow breathing + tiny random tremble, never goes silent
# ----------------------------------------------------------------------------
def leaves_cont(n, rng, bright=1.0, tremble=1.0, top=0.0):
    nz = white(n, rng)
    low = lp(nz, 5)          # < 240 Hz
    l2 = lp(nz, 2)           # < 1900 Hz
    band = l2 - low
    band = lp(band, 2)       # extra softening of the very top
    if top > 0:              # add real 2..6 kHz content (airier leaves)
        band = band + top * (lp(nz, 1) - l2)

    # slow breathing, ~20 s period, only +-15 %
    t = np.arange(n) / FS
    breath = 1.0 + 0.15 * np.sin(2 * np.pi * t / 20.0 + 0.7)

    # random tremble: slow random level wobble, ~2 Hz
    wob = lp(white(n, rng), 12)
    wob = wob / (np.abs(wob).max() + 1e-9)
    trem = 1.0 + 0.18 * tremble * wob

    sig = bright * band * breath * trem

    # a whisper of low wind so it is not pure hiss
    sig = sig + 0.30 * lp(nz, 6) * breath
    return sig


# ----------------------------------------------------------------------------
# water drops, soft
#   damped sine with slow attack, low pitch, gentle downward bend,
#   plus a quiet low "body" partial -> "duop" instead of piercing "tick"
# ----------------------------------------------------------------------------
def water_drop(n, rng, f0=420.0, tau=0.095, atk_s=0.012, bend=0.25,
               second=0.30, body=0.25, gap=(1.6, 3.6), bed=0.10):
    nz = white(n, rng)
    sig = bed * lp(nz, 6)

    t = int(rng.uniform(0.10, 0.60) * FS)
    while t < n:
        f = f0 * rng.uniform(0.85, 1.20)
        tu = rng.uniform(0.85, 1.25)
        tauu = tau * tu
        dur = int(min(tauu * 7 * FS, n - t))
        if dur <= 0:
            break
        i = np.arange(dur)
        ti = i / FS
        freq = f * (1.0 - bend * (1.0 - np.exp(-ti / (tauu * 0.5))))
        ph = 2 * np.pi * np.cumsum(freq) / FS
        tone = np.sin(ph)
        if second > 0:
            tone = tone + second * np.sin(2 * ph) * np.exp(-ti / (tauu * 0.45))
        atk = int(atk_s * FS) + 1
        e = np.where(i < atk, 0.5 - 0.5 * np.cos(np.pi * i / atk), 1.0)
        e = e * np.exp(-ti / tauu)
        sig[t:t + dur] += rng.uniform(0.55, 1.0) * e * tone
        if body > 0:
            # low, fast-decaying thump: gives the drop weight instead of edge
            bl = 0.55 * f
            pb = 2 * np.pi * np.cumsum(np.full(dur, bl)) / FS
            eb = np.exp(-ti / (tauu * 0.55))
            sig[t:t + dur] += body * rng.uniform(0.55, 1.0) * eb * np.sin(pb)
        t += int(rng.uniform(*gap) * FS)
    return sig


# ----------------------------------------------------------------------------
# water splash: short filtered-noise "shh" instead of a tone
#   clearly different character from the tonal drips
# ----------------------------------------------------------------------------
def water_splash(n, rng, tau=0.045, gap=(1.8, 3.8), bed=0.10, thump=0.35):
    nz = white(n, rng)
    sig = bed * lp(nz, 6)
    lo = lp(nz, 3)
    hi = lp(nz, 1)
    band = hi - lo + 0.3 * (lo - lp(nz, 6))

    t = int(rng.uniform(0.10, 0.60) * FS)
    while t < n:
        tauu = tau * rng.uniform(0.75, 1.35)
        dur = int(min(tauu * 8 * FS, n - t))
        if dur <= 0:
            break
        i = np.arange(dur)
        ti = i / FS
        atk = int(0.004 * FS) + 1
        e = np.where(i < atk, i / atk, 1.0) * np.exp(-ti / tauu)
        sig[t:t + dur] += 2.2 * e * band[t:t + dur]
        if thump > 0:
            ft = rng.uniform(160.0, 240.0)
            pi_ = 2 * np.pi * np.cumsum(np.full(dur, ft)) / FS
            sig[t:t + dur] += thump * np.exp(-ti / (tauu * 2.5)) * np.sin(pi_)
        t += int(rng.uniform(*gap) * FS)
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


def rms(s):
    return float(np.sqrt(np.mean(s ** 2)))


def main():
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "out2")
    os.makedirs(out, exist_ok=True)
    n = int(16.0 * FS)

    jobs = [
        # 1  leaves: soft, mostly mid band, dark
        ("L1_leaves_soft", lambda r: leaves_cont(n, r, bright=0.8, tremble=0.8, top=0.0)),
        # 2  leaves: clearly brighter / airier, more top end
        ("L2_leaves_airy", lambda r: leaves_cont(n, r, bright=0.9, tremble=1.8, top=0.7)),
        # 3  water: low round "duop"
        ("W1_drop_round", lambda r: water_drop(n, r, f0=400, tau=0.10, atk_s=0.014,
                                               bend=0.30, second=0.28, body=0.30)),
        # 4  water: deep slow "plop", very sparse
        ("W2_drop_plop", lambda r: water_drop(n, r, f0=210, tau=0.16, atk_s=0.024,
                                              bend=0.40, second=0.05, body=0.55,
                                              gap=(2.6, 5.0))),
        # 5  water: filtered-noise splash, no tone at all
        ("W3_drop_splash", lambda r: water_splash(n, r, tau=0.05, gap=(1.8, 3.8))),
    ]
    for name, fn in jobs:
        rng = np.random.default_rng(abs(hash(name)) % (2 ** 32))
        sig = normalize(fn(rng), 0.5)
        p = os.path.join(out, name + ".wav")
        write_wav(p, sig)
        print("%-16s rms=%.3f  %s" % (name, rms(sig), p))


if __name__ == "__main__":
    main()
