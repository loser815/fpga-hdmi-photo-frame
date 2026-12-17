# -*- coding: utf-8 -*-
"""
Ambient sound model for hdmi_audio_ambient_i2s_64fs.v

Reproduces the fixed-point generator as a float model at 48 kHz so candidate
sounds can be auditioned as WAV before synthesising a bitstream.

Image -> sound mapping used by the player:
    idx 0  Anlogic logo   : soft arpeggio
    idx 1  sea            : surf (low-passed noise + slow swell)
    idx 2  desert         : band hiss
    idx 3  forest         : NEW  wind through leaves (rustle bursts)
    idx 4  lake           : NEW  sparse water droplets
"""
import os
import wave

import numpy as np

FS = 48000


# ----------------------------------------------------------------------------
# building blocks mirroring the Verilog one-pole filters
#   y += (x - y) >> k          fc ~= FS * 2^-k / (2*pi)
# ----------------------------------------------------------------------------
def lp(x, k):
    a = 2.0 ** (-k)
    y = np.empty_like(x)
    acc = 0.0
    for i in range(x.size):
        acc += a * (x[i] - acc)
        y[i] = acc
    return y


def fast_lp(x, k):
    """Same response, vectorised via FFT-free recursive convolution."""
    a = 2.0 ** (-k)
    n = x.size
    # impulse response of one-pole: a * (1-a)^m
    # truncated where it is negligible
    m = int(min(n, np.ceil(np.log(1e-6) / np.log(max(1.0 - a, 1e-9)))))
    h = a * (1.0 - a) ** np.arange(m)
    return np.convolve(x, h)[:n]


# ----------------------------------------------------------------------------
# LFOs exactly as in hardware: lfo1/lfo2 free running counters folded into a
# triangle wave in the top 8 bits.
# ----------------------------------------------------------------------------
def lfo_tri(n, bits):
    i = np.arange(n, dtype=np.int64) % (2 ** bits)
    half = i >> (bits - 1)          # 0 or 1
    frac = (i >> (bits - 9)) & 0xFF  # top 8 bits below the fold
    return np.where(half == 1, 255 - frac, frac) / 255.0


def white(n, rng):
    return rng.uniform(-1.0, 1.0, n)


# ----------------------------------------------------------------------------
# NEW: wind through leaves (idx 3)
#   gentle low wind bed + irregular rustle bursts made of the 1..4 kHz band
# ----------------------------------------------------------------------------
def sound_leaves(n, rng, level=1.0):
    nz = white(n, rng)
    bed = fast_lp(nz, 6)            # ~120 Hz wind body
    l2 = fast_lp(nz, 3)
    mid = l2 - bed                  # ~120..950 Hz
    raw_leaf = fast_lp(nz, 1) - l2          # ~950..3800 Hz rustle
    leaf = fast_lp(raw_leaf, 2)             # extra roll-off: softer, no hiss

    # irregular burst envelope: each burst has its own attack/decay
    env = np.zeros(n)
    t = 0
    while t < n:
        gap = int(rng.uniform(0.10, 0.55) * FS)     # spacing between gusts
        t += gap
        if t >= n:
            break
        dur = int(rng.uniform(0.12, 0.45) * FS)
        amp = rng.uniform(0.45, 1.0)
        i = np.arange(min(dur, n - t))
        # fast attack, exponential decay
        atk = int(0.015 * FS) + 1
        e = np.where(i < atk, i / atk, np.exp(-(i - atk) / (0.09 * FS)))
        env[t:t + i.size] = np.maximum(env[t:t + i.size], e * amp)
        t += dur

    # slow 11 s swell so the forest breathes
    swell = 0.75 + 0.25 * lfo_tri(n, 19)

    sig = (0.55 * bed * swell
           + env * (0.95 * leaf + 0.55 * mid))
    return level * sig


# ----------------------------------------------------------------------------
# NEW: sparse water droplets (idx 4)
#   very quiet lake bed + individual drips, 1.2..2.8 s apart
#   drip = damped sinusoid with a slight downward pitch bend + soft attack
# ----------------------------------------------------------------------------
def sound_water(n, rng, level=1.0, wave_kind="sine"):
    nz = white(n, rng)
    bed = 0.10 * fast_lp(nz, 6)          # barely audible room/lake tone
    sig = bed.copy()

    t = int(rng.uniform(0.05, 0.5) * FS)
    while t < n:
        f0 = rng.uniform(620.0, 1250.0)
        tau = rng.uniform(0.045, 0.085)          # decay time constant
        amp = rng.uniform(0.55, 1.0)
        dur = int(min(tau * 6 * FS, n - t))
        if dur <= 0:
            break
        i = np.arange(dur)
        ti = i / FS
        # pitch glides down ~18 % over the decay, like a real drop
        freq = f0 * (1.0 - 0.18 * (1.0 - np.exp(-ti / 0.05)))
        phase = 2 * np.pi * np.cumsum(freq) / FS
        body = np.sin(phase) + 0.18 * np.sin(2 * phase)
        if wave_kind == "tri":
            body = 2 / np.pi * np.arcsin(np.sin(phase))
        # 3 ms soft attack, exponential decay
        atk = int(0.003 * FS) + 1
        e = np.where(i < atk, i / atk, 1.0) * np.exp(-ti / tau)
        sig[t:t + dur] += amp * e * body
        t += int(rng.uniform(1.15, 2.80) * FS)
    return level * sig


# ----------------------------------------------------------------------------
# existing generators, for A/B reference
# ----------------------------------------------------------------------------
def sound_sea(n, rng, level=1.0):
    nz = white(n, rng)
    lp2 = fast_lp(nz, 3)
    lfo1 = lfo_tri(n, 19)
    return level * (0.55 + 0.45 * lfo1) * lp2


def sound_sand(n, rng, level=1.0):
    nz = white(n, rng)
    bp = fast_lp(nz, 1) - fast_lp(nz, 3)
    lfo2 = lfo_tri(n, 17)
    return level * (0.45 + 0.55 * lfo2) * bp


def sound_roar(n, rng, level=1.0):
    """current idx 3: 88 Hz saw + tremolo, 1 s burst every 3 s"""
    t = np.arange(n) / FS
    saw = 2.0 * ((t * 88.0) % 1.0) - 1.0
    saw = fast_lp(saw, 2)
    trem = 0.75 + 0.25 * np.sign(np.sin(2 * np.pi * 20.0 * t))
    cyc = t % 3.0
    env = np.where(cyc < 0.2, cyc / 0.2,
                   np.where(cyc < 1.0, 1.0,
                            np.where(cyc < 1.6, 1.0 - (cyc - 1.0) / 0.6, 0.0)))
    return level * env * trem * saw


def sound_wind(n, rng, level=1.0):
    """current idx 4: very low-passed noise, slow modulation"""
    nz = white(n, rng)
    bed = fast_lp(nz, 6)
    return level * (0.55 + 0.45 * lfo_tri(n, 19)) * bed


# ----------------------------------------------------------------------------
def normalize(sig, peak=0.5):
    m = np.max(np.abs(sig))
    return sig * (peak / m) if m > 0 else sig


def write_wav(path, sig, fs=FS):
    x = np.clip(sig, -1.0, 1.0)
    pcm = (x * 32767.0).astype(np.int16)
    st = np.repeat(pcm[:, None], 2, axis=1).tobytes()   # stereo, same on L/R
    with wave.open(path, "wb") as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(fs)
        w.writeframes(st)


def rms(sig):
    return float(np.sqrt(np.mean(sig ** 2)))


def main():
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "out")
    os.makedirs(out, exist_ok=True)
    dur = 14.0
    n = int(dur * FS)

    jobs = [
        ("new_04_leaves", lambda r: sound_leaves(n, r)),
        ("new_05_water_sine", lambda r: sound_water(n, r, wave_kind="sine")),
        ("new_05_water_tri", lambda r: sound_water(n, r, wave_kind="tri")),
        ("old_04_roar", lambda r: sound_roar(n, r)),
        ("old_05_wind", lambda r: sound_wind(n, r)),
        ("ref_02_sea", lambda r: sound_sea(n, r)),
        ("ref_03_desert", lambda r: sound_sand(n, r)),
    ]
    for name, fn in jobs:
        rng = np.random.default_rng(hash(name) & 0xFFFFFFFF)
        sig = normalize(fn(rng), 0.5)
        p = os.path.join(out, name + ".wav")
        write_wav(p, sig)
        print("%-20s rms=%6.3f  peak=0.500  %s" % (name, rms(sig), p))


if __name__ == "__main__":
    main()
