# -*- coding: utf-8 -*-
"""
Bit-exact Python model of the new paths in hdmi_audio_ambient_i2s_64fs.v
(same integer arithmetic, same shifts, same LUT) so levels and spectrum can be
checked before flashing.
"""
import numpy as np

FS = 48000
AMP = 1500000
SINE = [0, 12, 25, 37, 49, 60, 71, 81, 90, 98, 106, 112, 117, 122, 125, 126,
        127, 126, 125, 122, 117, 112, 106, 98, 90, 81, 71, 60, 49, 37, 25, 12,
        0, -12, -25, -37, -49, -60, -71, -81, -90, -98, -106, -112, -117, -122, -125, -126,
        -127, -126, -125, -122, -117, -112, -106, -98, -90, -81, -71, -60, -49, -37, -25, -12]


def s24(v):
    v &= 0xFFFFFF
    return v - 0x1000000 if v >= 0x800000 else v


def sat24(v):
    v = int(v)
    return 8388607 if v > 8388607 else (-8388608 if v < -8388608 else v)


def run(n, idx, seed=0x12345678):
    """idx 3 = leaves, idx 4 = water, 1 = sea (reference)"""
    lfsr = seed
    lp1 = lp2 = lp3 = lp4 = lp5 = 0
    lfo1 = lfo2 = lfo3 = 0
    g_st, g_gap, g_hold, g_lvl, g_div = 0, 105600, 0, 128, 0
    w_ph_lo = w_ph_hi = 0
    w_inc_lo, w_inc_hi = 15211343, 62615904
    inc_lo_cur = 15211343
    w_e_lo = w_e_hi = 0
    w_t, w_next = 0, 120000
    out = np.empty(n, dtype=np.int32)

    for i in range(n):
        fb = ((lfsr >> 31) ^ (lfsr >> 21) ^ (lfsr >> 1) ^ lfsr) & 1
        lfsr = ((lfsr << 1) | fb) & 0xFFFFFFFF
        nz = s24((lfsr & 0xFFFFFF) ^ 0x800000)

        lp1 += (nz - lp1) >> 6
        lp2 += (nz - lp2) >> 3
        lp3 += (nz - lp3) >> 1
        lp4 += (nz - lp4) >> 2
        lp5 += (nz - lp5) >> 5
        lp1, lp2, lp3, lp4, lp5 = (sat24(v) for v in
                                   (lp1, lp2, lp3, lp4, lp5))

        lfo1 = (lfo1 + 1) & 0x7FFFF
        lfo2 = (lfo2 + 1) & 0x1FFFF
        lfo3 = (lfo3 + 1) & 0xFFFFF
        wave_a = (~(lfo1 >> 10) & 0xFF) if (lfo1 >> 18) & 1 else ((lfo1 >> 10) & 0xFF)
        wave_b = (~(lfo2 >> 8) & 0xFF) if (lfo2 >> 16) & 1 else ((lfo2 >> 8) & 0xFF)
        tri_t = wave_a
        tri_b = (~(lfo3 >> 11) & 0xFF) if (lfo3 >> 19) & 1 else ((lfo3 >> 11) & 0xFF)

        # ---- leaves gate FSM ----
        g_div = (g_div + 1) & 0x3F
        if g_st == 0:                       # G_FULL
            if g_gap == 0:
                g_st = 1
                g_gap = 105600 + (lfsr & 0x1FFFF)
            else:
                g_gap -= 1
        elif g_st == 1:                     # G_DOWN
            if g_div == 63:
                if g_lvl <= 9:
                    g_st = 2
                    g_hold = 14400 + ((lfsr >> 1) & 0x7FFF)
                else:
                    g_lvl -= 1
        elif g_st == 2:                     # G_HOLD
            if g_hold == 0:
                g_st = 3
            else:
                g_hold -= 1
        else:                               # G_UP
            if g_div == 63:
                if g_lvl >= 128:
                    g_lvl = 128
                    g_st = 0
                else:
                    g_lvl += 1

        # ---- water scheduling ----
        w_t += 1
        if w_t >= w_next:
            w_t = 0
            w_next = 120000 + (lfsr & 0xFFFF)
            w_e_lo = w_e_hi = 0
            w_ph_lo = w_ph_hi = 0
            sel = (lfsr >> 1) & 3
            w_inc_lo = [15211343, 17895697, 19685267, 17895697][sel]
            inc_lo_cur = w_inc_lo
            sel = (lfsr >> 3) & 3
            w_inc_hi = [62615904, 73329344, 84954240, 73329344][sel]
        else:
            w_ph_lo = (w_ph_lo + inc_lo_cur) & 0xFFFFFFFF
            w_ph_hi = (w_ph_hi + w_inc_hi) & 0xFFFFFFFF
            # pitch bends down ~25 % over the first 85 ms, like a real drop
            if w_t < 4096:
                inc_lo_cur -= w_inc_lo >> 12
            if w_t < 672:
                w_e_lo = 65535 if w_e_lo > 65439 else w_e_lo + 96
            elif w_e_lo != 0:
                w_e_lo -= (w_e_lo >> 12) + 1
            if w_t < 3600:
                w_e_hi = 0
            elif w_t < 5040:
                w_e_hi = 65535 if w_e_hi > 65487 else w_e_hi + 48
            elif w_e_hi != 0:
                w_e_hi -= (w_e_hi >> 14) + 1

        dark = lp4 - lp5
        bright = lp3 - lp4

        if idx == 3:
            lv_top = ((tri_t >> 1) & 0x7F) + 13         # 13..140
            lv_br = ((tri_b >> 3) & 0x1F) + 112         # 112..143
            lv_sum = (dark >> 1) - (dark >> 5) + ((bright * lv_top) >> 8)
            lv_core = 8388607 if lv_sum > 8388607 else (-8388608 if lv_sum < -8388608 else lv_sum)
            lv_gain = ((lv_br * g_lvl) >> 7) & 0xFF
            mix = (lv_core * lv_gain) >> 9
        elif idx == 4:
            ea = (w_e_lo >> 9) & 0x7F
            eb = (w_e_hi >> 9) & 0x7F
            wt_a = SINE[(w_ph_lo >> 26) & 0x3F] * ea
            wt_b = SINE[((w_ph_lo << 1) >> 26) & 0x3F] * ea
            wt_c = SINE[(w_ph_hi >> 26) & 0x3F] * eb
            w_body = (wt_a >> 7) + (wt_b >> 10) + (wt_c >> 7)
            mix = (w_body << 13) + (lp1 >> 8)
        else:                                            # sea, reference
            mix = (lp2 * (40 + (wave_a >> 1))) >> 10

        out[i] = AMP if mix > AMP else (-AMP if mix < -AMP else mix)

    return out


def report(name, x):
    pk = int(np.abs(x).max())
    rms = float(np.sqrt(np.mean(x.astype(np.float64) ** 2)))
    clip = int(np.sum(np.abs(x) >= AMP))
    seg = x[:1 << 18].astype(float) * np.hanning(1 << 18)
    P = np.abs(np.fft.rfft(seg)) ** 2
    f = np.fft.rfftfreq(1 << 18, 1 / FS)
    cent = float((f * P).sum() / P.sum())
    print("%-10s peak=%7d (%.0f%% AMP)  rms=%7.0f (%.1f%% AMP)  clip=%d  centroid=%4.0fHz"
          % (name, pk, 100.0 * pk / AMP, rms, 100.0 * rms / AMP, clip, cent))


if __name__ == "__main__":
    n = int(20 * FS)
    report("sea", run(n, 1))
    report("leaves", run(n, 3))
    report("water", run(n, 4))
