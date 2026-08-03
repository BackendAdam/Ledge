# Ledge — Seismic Science Backbone

**Scope.** Everything needed to (a) turn a user-chosen *magnitude* or *intensity* into a real
acceleration time history, (b) propagate it to the floor the room sits on, (c) predict — analytically
— whether each object in the room stays put, slides, rocks, or overturns, and (d) score the
resulting hazard defensibly.

**Status of numbers.** Every coefficient below is either (i) quoted from a cited primary source, or
(ii) explicitly labelled as an engineering fit / estimate. Nothing is presented as published that is
not. Where a value is our own calibration it says **[Ledge fit]**.

**Units convention used throughout this document**
| Quantity | Unit | Notes |
|---|---|---|
| Acceleration | m/s² internally; g for UI; cm/s² for GMICE | 1 g = 9.80665 m/s² = 980.665 cm/s² |
| Velocity | m/s internally; cm/s for GMICE | |
| Length | m | |
| Mass | kg | |
| Angle | rad | |

---
---

# 1. Intensity scales: MMI ↔ PGA ↔ PGV ↔ (M, R)

## 1.1 Why two entry points

A user picking **"magnitude 7.0 at 15 km"** and a user picking **"intensity VIII"** must both end up
at the same internal quantity: a target **PGA (g)**, **PGV (cm/s)**, **duration (s)** and **dominant
period (s)**. The pipeline is:

```
(M, R, Vs30) --GMPE--> PGA_rock --site factor--> PGA_surface --GMICE--> MMI
      MMI --inverse GMICE--> PGA, PGV
      PGA, PGV, M --> synthetic accelerogram (§2)
```

## 1.2 Wald et al. (1999) — the classic MMI↔PGA/PGV regressions

Wald, D.J., Quitoriano, V., Heaton, T.H., Kanamori, H. (1999). *Relationships between Peak Ground
Acceleration, Peak Ground Velocity, and Modified Mercalli Intensity in California*, **Earthquake
Spectra 15(3), 557–564**. https://pubs.usgs.gov/publication/70021541

Forward (ground motion → intensity), **PGA in cm/s², PGV in cm/s**:

```
I_MM = 3.66 · log10(PGA) − 1.66        valid  V ≤ I_MM ≤ VIII      (σ ≈ 1.08)
I_MM = 3.47 · log10(PGV) + 2.35        valid  V ≤ I_MM ≤ IX        (σ ≈ 0.98)
```

Inverse (intensity → ground motion):

```
log10(PGA) = (I_MM + 1.66) / 3.66
log10(PGV) = (I_MM − 2.35) / 3.47
```

Wald's own recommendation, still used by ShakeMap: **use PGA below MMI ≈ VII and PGV above MMI ≈
VII**, because low intensities are driven by what people *feel* (high-frequency acceleration) and
high intensities by *damage* (velocity/energy).

Below MMI V these relations are extrapolations. ShakeMap historically clamped MMI ≥ V for the
acceleration branch and used `MMI = 1` for imperceptible motion.

## 1.3 Worden et al. (2012) — the current USGS ShakeMap GMICE (`wgrw12`) ✅ preferred

Worden, C.B., Gerstenberger, M.C., Rhoades, D.A., Wald, D.J. (2012). *Probabilistic Relationships
between Ground-Motion Parameters and Modified Mercalli Intensity in California*, **BSSA 102(1),
204–221**, doi:10.1785/0120110156.
Reference implementation: https://github.com/usgs/shakemap/blob/main/shakelib/gmice/wgrw12.py
(coefficients below transcribed from that source, verified).

**Piecewise-linear form**, with `Y` = PGA in **cm/s²**, PGV in **cm/s**, SA in **cm/s²**:

```
segment L (low):   log10(Y) ≤ T1'        MMI = C1' + C2' · log10(Y)
segment 1 (mid):   T1' < log10(Y) ≤ T1   MMI = C1  + C2  · log10(Y)
segment 2 (high):  log10(Y) > T1         MMI = C3  + C4  · log10(Y)
```

**Primary coefficients (`__constants`)**

| IMT | C1 | C2 | C3 | C4 | C5 | C6 | C7 | T1 (log10 amp) | T2 (MMI) | σ_MMI | σ_lnPGM |
|---|---|---|---|---|---|---|---|---|---|---|---|
| PGA | 1.78 | 1.55 | −1.60 | 3.70 | −0.91 | 1.02 | −0.17 | 1.57 | 4.22 | 0.66 | 0.35 |
| PGV | 3.78 | 1.47 | 2.89 | 3.16 | 0.90 | 0.00 | −0.18 | 0.53 | 4.56 | 0.63 | 0.38 |
| SA 0.3 s | 1.26 | 1.69 | −4.15 | 4.14 | −1.05 | 0.60 | 0.00 | 2.21 | 4.99 | 0.82 | 0.44 |
| SA 1.0 s | 2.50 | 1.51 | 0.20 | 2.90 | 2.27 | −0.49 | −0.29 | 1.65 | 4.98 | 0.75 | 0.47 |
| SA 3.0 s | 3.81 | 1.17 | 1.99 | 3.01 | 1.91 | −0.57 | −0.21 | 0.99 | 4.96 | 0.89 | 0.64 |

**Low-amplitude segment (`__constants2`)**

| IMT | C1' | C2' | T1' | T2' |
|---|---|---|---|---|
| PGA | 1.71 | 2.08 | 0.14 | 2.0 |
| PGV | 4.62 | 2.17 | −1.21 | 2.0 |
| SA 0.3 s | 1.15 | 1.92 | 0.44 | 2.0 |
| SA 1.0 s | 2.71 | 2.17 | −0.33 | 2.0 |
| SA 3.0 s | 7.35 | 3.45 | −1.55 | 2.0 |

**Optional M/R correction** (improves fit when magnitude and distance are known):
`MMI += C5 + C6·log10(R) + C7·M`, with `R` clipped to [10, 300] km and `M` clipped to [3.0, 7.3].
Omit this term when the user is picking a bare intensity.

**Inverse** (MMI → amplitude): invert the same segments, selecting on MMI vs `T2`, `T2'`.

```
MMI ≤ T2'  →  log10(Y) = (MMI − C1') / C2'
T2' < MMI ≤ T2 → log10(Y) = (MMI − C1) / C2
MMI > T2   →  log10(Y) = (MMI − C3) / C4
```

**Sanity check (do this in a unit test):** MMI 5.0 → PGA = 10^((5.0+1.60)/3.70) = 60.8 cm/s² =
**0.062 g**; PGV = 10^((5.0−2.89)/3.16) = **4.6 cm/s**. MMI 8.0 → PGA = 10^(9.6/3.7) = 396 cm/s² =
**0.40 g**; PGV = 10^(5.11/3.16) = **41 cm/s**. Both agree with Wald 1999 to ~15 %.

## 1.4 MMI → PGA/PGV table for the UI

Blends the ShakeMap "Instrumental Intensity" scale (ShakeMap Technical Manual, *Products and
Formats*, https://ghsc.code-pages.usgs.gov/esi/shakemap/manual4_0/ug_products.html) with the Worden
2012 inverse. **Use these as the UI presets.**

| MMI | Roman | PGA (g) range | PGA midpoint (g) | PGV (cm/s) | Perceived shaking | Potential damage | What happens to objects in a room |
|---|---|---|---|---|---|---|---|
| 1 | I | < 0.0017 | 0.001 | Not felt | None | Nothing. |
| 2–3 | II–III | 0.0017 – 0.014 | 0.005 | Weak | None | Hanging lamps swing slightly. Parked cars rock. Nothing moves. |
| 4 | IV | 0.014 – 0.039 | 0.025 | 1.1 – 3.4 | Light | None | Dishes/windows rattle. Standing objects vibrate but do not move. Walls creak. |
| 5 | V | 0.039 – 0.092 | 0.062 | 3.4 – 8.1 | Moderate | Very light | Small unstable objects overturn (vases, picture frames). Liquids spill. Pictures swing/fall. Doors swing. Tall slender objects (aspect > 5) begin to rock. |
| 6 | VI | 0.092 – 0.18 | 0.13 | 8.1 – 16 | Strong | Light | Books off shelves. Pictures off walls. Furniture *moves* (slides). Some heavy furniture overturns. Glassware breaks. Plaster cracks. |
| 7 | VII | 0.18 – 0.34 | 0.25 | 16 – 31 | Very strong | Moderate | **Most unanchored tall furniture overturns.** Unbraced water heaters topple. Contents thrown off shelves. Unreinforced masonry chimneys fall. |
| 8 | VIII | 0.34 – 0.65 | 0.47 | 31 – 60 | Severe | Moderate/Heavy | Heavy furniture overturned and moved metres. Appliances walk/topple. Wall-mounted items fail. Windows break. |
| 9 | IX | 0.65 – 1.24 | 0.90 | 60 – 116 | Violent | Heavy | Essentially everything unanchored is displaced or overturned. Objects thrown (free flight). |
| 10+ | X+ | > 1.24 | 1.5 | > 116 | Extreme | Very heavy | Objects launched; vertical acceleration exceeds 1 g. |

Boundaries above come from the standard ShakeMap intensity-bin table (PGA in %g:
0.17 / 1.4 / 3.9 / 9.2 / 18 / 34 / 65 / 124). Use these bin edges verbatim — they are what USGS
prints on every ShakeMap, so users will recognise them.

### 1.4.1 Key engineering thresholds to hard-code

| Threshold | Value | Meaning |
|---|---|---|
| Human perception | 0.001 g | MMI I/II boundary |
| Objects rattle | 0.014 g | MMI IV |
| Slender objects start to rock (aspect 6:1) | 0.167 g | `a > g·b/h`, b/h = 1/6 |
| Typical bookcase rocks (aspect 3:1, b/h = 0.33) | 0.33 g | |
| Sliding starts on wood-on-wood (μ = 0.35) | 0.35 g | |
| Sliding starts on carpet (μ = 0.7) | 0.70 g | |
| ASCE 7 design basis, high-seismic site | S_DS ≈ 1.0 g | ~MMI IX at grade |

## 1.5 Magnitude + distance → PGA (GMPE)

For a UI that says "M7.0, 15 km away". Use a simple, fully published GMPE — the sophistication of
NGA-West2 is not warranted when the downstream model is a rigid-block idealisation.

### Joyner & Boore (1981), still the cleanest implementable form

Joyner, W.B. & Boore, D.M. (1981), *Peak horizontal acceleration and velocity from strong-motion
records…*, **BSSA 71(6), 2011–2038**.

```
log10 PGA(g) = −1.02 + 0.249·M − log10(R) − 0.00255·R
R = sqrt(d_jb² + 7.3²)          [km]
σ(log10) = 0.26
Valid: 5.0 ≤ M ≤ 7.7,  d_jb ≤ 370 km,  rock/soil average
```

Companion PGV relation (Joyner & Boore 1981/1988):

```
log10 PGV(cm/s) = −0.67 + 0.489·M − log10(R) − 0.00256·R,  R = sqrt(d_jb² + 4.0²)
σ(log10) = 0.33
```

**Worked example.** M 7.0, d_jb = 15 km → R = √(225+53.3) = 16.68 km.
`log10 PGA = −1.02 + 1.743 − 1.222 − 0.0425 = −0.542` → **PGA = 0.287 g** → Worden 2012 gives
MMI = −1.60 + 3.70·log10(281.6) = **7.5**. That is exactly the intensity USGS reports for a M7
at 15 km on stiff soil. ✅

### Modern alternative (if you want NGA-West2 quality)

Boore, Stewart, Seyhan & Atkinson (2014), **Earthquake Spectra 30(3), 1057–1085** ("BSSA14").
Full coefficient tables in PEER Report 2013/05, https://peer.berkeley.edu/publications.
Recommended only if you later need spectral ordinates; the coefficient table is ~30 columns.

### Site amplification (Vs30 / NEHRP site class)

ASCE 7-16 Table 11.4-1/11.4-2 short-period (`Fa`) and 1-s (`Fv`) factors. For PGA use `Fa`
at the appropriate S_S level; for a first-order model use `Fpga ≈ Fa`.

| Site class | Description | Vs30 (m/s) | Fa @ S_S=0.25 | Fa @ S_S=0.75 | Fa @ S_S≥1.25 | Fv @ S_1=0.1 | Fv @ S_1≥0.5 |
|---|---|---|---|---|---|---|---|
| A | Hard rock | > 1524 | 0.8 | 0.8 | 0.8 | 0.8 | 0.8 |
| B | Rock | 762–1524 | 0.9 | 0.9 | 0.9 | 0.8 | 0.8 |
| C | Very dense soil / soft rock | 366–762 | 1.3 | 1.2 | 1.2 | 1.5 | 1.4 |
| D | Stiff soil (default) | 183–366 | 1.6 | 1.2 | 1.0 | 2.4 | 1.7 |
| E | Soft clay | < 183 | 2.4 | 1.2 | 0.9 | 4.2 | 2.4 |

Simple continuous alternative (BSSA14 linear site term):
`ln(amp) = c · ln(Vs30/760)` with `c ≈ −0.60` for PGA, `c ≈ −0.90` for 1-s SA, floor Vs30 at 150 m/s.

---
---

# 2. Ground-motion time series

## 2.1 Real accelerograms — what you can legally ship

| Source | URL | Licence / redistribution | Format | Sample rate |
|---|---|---|---|---|
| **ESM — Engineering Strong Motion database (ORFEUS/INGV)** ⭐ best licence | https://esm-db.eu/ | **CC BY 4.0** — genuinely redistributable with attribution | MiniSEED + ASCII (`.asc`) with full header | 100–200 Hz |
| **CESMD / COSMOS Virtual Data Center** (USGS + CGS + NOAA) | https://www.strongmotioncenter.org/ ; VDC event pages e.g. El Centro 1940 → https://www.strongmotioncenter.org/vdc/scripts/event.plx?evt=88 | US Federal / State — **US Government works are public domain (17 U.S.C. §105)**; CGS records ask for citation. Verify per record. | COSMOS V1/V2/V3 `.V2` ASCII (8F10.5 blocks), also `.smc` | 100–200 Hz raw; V2 corrected usually decimated to 100 or 200 sps |
| **NOAA/NCEI digitized strong-motion accelerograms 1933–1994** | https://www.ncei.noaa.gov/access/metadata/landing-page/bin/iso?id=gov.noaa.ngdc.mgg.hazards%3AG01145 | US Federal, public domain | ASCII | 50–100 Hz (older records digitized at 50 sps) |
| **USGS National Strong Motion Project** | https://earthquake.usgs.gov/monitoring/nsmp/ | Public domain | COSMOS / SMC | 200 Hz |
| **PEER NGA-West2** | https://ngawest2.berkeley.edu/ | ❌ **Do not redistribute.** Institutional email required; ~200 records / 2 weeks; explicit copyright restriction | `.AT2` (4 header lines, then 5F15.6) | Per record, `NPTS`/`DT` in header (commonly DT = 0.005 or 0.01 s) |
| **NIED K-NET / KiK-net (Japan; Kobe 1995, Tohoku 2011)** | https://www.kyoshin.bosai.go.jp/ | Free registration; **redistribution restricted** — link, don't bundle | `.knt` ASCII | 100 Hz (K-NET95: 100 Hz) |
| **CWA Taiwan (Chi-Chi 1999)** | https://gdms.cwa.gov.tw/ | Registration; restricted | ASCII | 200 Hz |
| **Iranian, Turkish (AFAD)** | https://tadas.afad.gov.tr/ | Free, permissive | ASCII | 100–200 Hz |

### 2.1.1 Practical recommendation for Ledge

**Ship a small curated pack from ESM (CC BY 4.0) plus US-federal CESMD records, and generate
everything else synthetically.** Bundling PEER `.AT2` files in an app binary violates their terms.

### 2.1.2 The canonical El Centro record (for validation)

- Event: **1940-05-19 Imperial Valley, M_w 6.9**, Station **El Centro Array #9 (USGS 117)**.
- The universally circulated "El Centro NS" digitization: **Δt = 0.02 s (50 Hz), 1559 points,
  31.18 s total, PGA = 0.3188 g = 341.7 cm/s²**, PGV ≈ 33.4 cm/s, PGD ≈ 10.9 cm.
- Use this exact record as the **golden test case** for the block solver. A 2b = 0.20 m,
  2h = 1.80 m block (α = 6.34°) with μ = 0.5 on El Centro NS should **rock but not overturn**;
  the same block at 2× scaling of the record should overturn. Encode this as a regression test.

### 2.1.3 Reference record properties (for scaling checks)

| Record | M_w | Δt (s) | Duration (s) | PGA (g) | PGV (cm/s) | Dominant period (s) |
|---|---|---|---|---|---|---|
| El Centro 1940, Array 9, 180° | 6.9 | 0.02 | 31.2 | 0.319 | 33.4 | 0.55 |
| Loma Prieta 1989, Corralitos 000 | 6.9 | 0.005 | 39.9 | 0.644 | 55.2 | 0.35 |
| Northridge 1994, Sylmar Olive View 360 | 6.7 | 0.01 | 30.0 | 0.843 | 129.4 | 1.0 (fling) |
| Northridge 1994, Newhall 090 | 6.7 | 0.01 | 40.0 | 0.583 | 74.8 | 0.9 |
| Kobe 1995, JMA 000 | 6.9 | 0.02 | 48.0 | 0.821 | 81.3 | 0.85 |
| Chi-Chi 1999, TCU068 EW | 7.6 | 0.004 | 90.0 | 0.566 | 263 | 4–5 (fling step) |

(Values are the standard published PGA/PGV for these components; treat as approximate metadata,
recompute from whatever file you actually load.)

## 2.2 Synthetic accelerogram generation — the definitive recipe

This is what Ledge should default to: it is legally clean, parameterisable by (M, R, soil, target
PGA), and reproducible from a seed.

### Step 1 — Choose the power spectral density

**Kanai–Tajimi** (Kanai 1957; Tajimi 1960) — soil column as a SDOF filter on white bedrock noise:

```
                1 + 4 ζg² (ω/ωg)²
S_KT(ω) = S0 · ───────────────────────────────────
             [1 − (ω/ωg)²]² + 4 ζg² (ω/ωg)²
```

Problem: `S_KT(0) = S0 ≠ 0`, so velocity and displacement diverge. **Always use Clough–Penzien**
(Clough & Penzien, *Dynamics of Structures*, 2nd ed., §; Penzien & Watabe 1975), which adds a
second-order high-pass:

```
                1 + 4 ζg² (ω/ωg)²                       (ω/ωf)⁴
S_CP(ω) = S0 · ──────────────────────────── · ──────────────────────────────
             [1−(ω/ωg)²]² + 4ζg²(ω/ωg)²     [1−(ω/ωf)²]² + 4ζf²(ω/ωf)²
```

**Parameter values** — Der Kiureghian, A. & Neuenhofer, A. (1992), *Response spectrum method for
multi-support seismic excitations*, **EESD 21(8), 713–740**, Table 1:

| Soil condition | ω_g (rad/s) | f_g (Hz) | ζ_g | ω_f (rad/s) | ζ_f | Dominant ground period T_g (s) |
|---|---|---|---|---|---|---|
| **Firm / rock** (NEHRP B–C) | 15.0 | 2.39 | 0.60 | 1.50 | 0.60 | 0.42 |
| **Medium / stiff soil** (NEHRP C–D) | 10.0 | 1.59 | 0.40 | 1.00 | 0.60 | 0.63 |
| **Soft soil** (NEHRP D–E) | 5.0 | 0.80 | 0.20 | 0.50 | 0.60 | 1.26 |

Rule used above: `ω_f = 0.1 ω_g`, `ζ_f = 0.6`. The original Kanai–Tajimi "firm ground" values are
`ω_g = 5π = 15.71 rad/s, ζ_g = 0.64`.

`S0` is irrelevant if you rescale to a target PGA at the end (Step 5) — set `S0 = 1`.

### Step 2 — Envelope (nonstationarity)

**Jennings, Housner & Tsai (1968) / Amin & Ang (1968)** three-branch envelope:

```
         (t / t1)²                     0 ≤ t < t1     (rise, quadratic)
e(t) =   1                             t1 ≤ t ≤ t2    (strong-motion plateau)
         exp[ −c (t − t2) ]            t > t2         (coda decay)
```

**Parameter values by magnitude** [Ledge fit, calibrated to Jennings et al. 1968 Table 1 and to
Kempton & Stewart (2006) D5-95 trends]:

| M_w | t1 (s) | plateau length D = t2−t1 (s) | c (1/s) | total length (s) |
|---|---|---|---|---|
| 5.0 | 1.0 | 3.0 | 0.60 | 12 |
| 5.5 | 1.5 | 5.0 | 0.45 | 18 |
| 6.0 | 2.0 | 7.5 | 0.35 | 25 |
| 6.5 | 2.5 | 10.0 | 0.28 | 32 |
| 7.0 | 3.0 | 13.5 | 0.22 | 42 |
| 7.5 | 4.0 | 18.0 | 0.18 | 55 |
| 8.0 | 5.0 | 25.0 | 0.14 | 75 |

Jennings et al.'s original published sets are: M 5.5 → (t1, t2, c) = (1, 5, 0.3);
M 6.5 → (2, 12, 0.2); M 7.5 → (4, 24, 0.10); M 8.0+ → (6, 36, 0.07). Use those if you want a
purely-cited table; the Ledge fit above is a smooth interpolation of them with slightly shorter
plateaus.

Multiply the plateau length by **×1.3–1.5 for soft soil** and add **+0.06 s per km** of source
distance.

### Step 3 — Duration vs magnitude (independent check)

Significant duration `D_5–95` (Trifunac & Brady 1975 definition: time between 5 % and 95 % of Arias
intensity). Modern GMPEs: Kempton & Stewart (2006) **Earthquake Spectra 22(4)**; Bommer, Stafford &
Alarcón (2009) **BSSA 99(6), 3217–3233**.

**[Ledge fit]** calibrated to their near-source rock predictions:

```
D_5–95 (s) ≈ 10^(0.265·M − 0.725) + 0.07·R_rup      (rock)
D_5–95_soil ≈ 1.4 × D_5–95_rock
```

| M_w | D_5–95 at R=10 km, rock | at R=50 km |
|---|---|---|
| 5.0 | 4.0 s | 6.8 s |
| 6.0 | 7.4 s | 10.2 s |
| 7.0 | 13.6 s | 16.4 s |
| 8.0 | 25.0 s | 27.8 s |

**Bracketed duration** (time between first and last exceedance of 0.05 g) is what actually matters
for furniture: it is typically 0.5–0.8 × D_5–95 for moderate events and grows fast above M 7.

### Step 4 — Realise the time series (spectral representation)

**Shinozuka & Deodatis (1991)**, *Simulation of stochastic processes by spectral representation*,
**Applied Mechanics Reviews 44(4), 191–204**:

```
a_stat(t) = √2 · Σ_{k=1}^{N} √( 2 · S_CP(ω_k) · Δω ) · cos( ω_k t + φ_k )

ω_k = k·Δω        Δω = ω_u / N
ω_u = 2π · f_max,  f_max = 25 Hz         (upper cutoff — see §2.3)
N   ≥ 2048                                (avoids periodicity within the record)
φ_k ~ Uniform(0, 2π)                      i.i.d., seeded
Δt  ≤ π / ω_u = 1/(2·f_max) = 0.02 s      Nyquist; use Δt = 0.005 s (200 Hz) in practice
```

Then apply the envelope: `a(t) = e(t) · a_stat(t)`.

Implementation note: compute this with an **inverse FFT**, not a naive double loop —
`a = real(ifft(A))` where `A_k = √(2·S(ω_k)·Δω)·N·exp(i·φ_k)` for `k < N/2`, Hermitian-symmetric
above. O(N log N) instead of O(N²); a 60 s @ 200 Hz record is 12 000 samples and runs in <5 ms.

### Step 5 — Baseline correction and PGA scaling

1. **High-pass filter**: 4th-order Butterworth, zero-phase (forward–backward), corner
   `f_hp = 0.10 Hz` (for M ≥ 6.5) or `0.25 Hz` (M < 6.0). This kills the drift that would otherwise
   make the block "slide" from an artefact.
2. **Remove the mean** of the acceleration, then integrate to velocity, fit and remove a linear
   trend from the velocity, differentiate back.
3. **Scale to target PGA**:
   ```
   a_final(t) = a(t) · PGA_target / max_t |a(t)|
   ```
4. **Verify**: recompute PGV = max|∫a dt| and check it is within a factor 2 of the Worden-inverse
   PGV for the target MMI. If not, adjust `ω_g` (lower ω_g → more velocity) rather than fudging.

### Step 6 — Vertical component

`a_v(t) = 0.5–0.7 × a_h(t)` in amplitude (V/H ratio ≈ 2/3 at moderate periods, → 1.0 within ~5 km
of the fault at short periods), generated with an **independent phase seed** and a higher `ω_g`
(vertical motion is richer in high frequency: use ω_g × 1.5).

Vertical acceleration matters: it modulates the friction normal force,
`F_friction = μ·m·(g + a_v(t))`, and when `a_v < −g` the object goes ballistic.

## 2.3 Frequency content

| Property | Value |
|---|---|
| Engineering band of interest | **0.1 – 25 Hz** |
| Where furniture/rocking energy lives | 0.3 – 5 Hz (rocking blocks have effective periods 0.5–3 s under strong shaking) |
| Where "feel"/rattling lives | 5 – 20 Hz |
| Typical Fourier-amplitude corner (M6.5) | f_c ≈ 0.2 Hz; high-frequency `κ` decay above ~10 Hz |
| Dominant ground period T_g, rock | 0.15 – 0.45 s |
| Dominant ground period T_g, stiff soil | 0.4 – 0.8 s |
| Dominant ground period T_g, soft soil | 0.9 – 2.0 s |
| Sample rate to use | **200 Hz (Δt = 0.005 s)** — needed because the rocking ODE stiffens near impact |

**Important physics note.** A rocking block is *not* a linear oscillator: it **softens** as
amplitude grows (its "period" → ∞ as θ → α). It therefore responds most strongly to **long-period,
large-velocity pulses**, not to the peak of the response spectrum. This is why near-fault records
(Northridge Sylmar, Chi-Chi TCU068) overturn objects that El Centro leaves standing despite similar
PGA. Model the pulse explicitly (§4.6).

---
---

# 3. Floor / building amplification

## 3.1 ASCE 7-16 §13.3.1 — component seismic design force

**Eq. 13.3-1:**

```
        0.4 · a_p · S_DS · W_p          ⎛      2z ⎞
F_p =  ────────────────────────────  ·  ⎜ 1 + ─── ⎟
             ( R_p / I_p )              ⎝       h ⎠
```

with bounds **Eq. 13.3-2** `F_p ≤ 1.6 · S_DS · I_p · W_p` and **Eq. 13.3-3**
`F_p ≥ 0.3 · S_DS · I_p · W_p`.

| Term | Meaning | Realistic values |
|---|---|---|
| `S_DS` | Design short-period spectral response acceleration (g). `S_DS = (2/3)·F_a·S_S` | 0.2 (low seismic, e.g. much of the US East), 0.5 (moderate), **1.0–1.5 (coastal CA, Seattle, Tokyo)**. San Francisco Site D typical **S_DS ≈ 1.0–1.2** |
| `0.4·S_DS` | Effective **peak ground acceleration** at the base (≈ PGA) | S_DS = 1.0 → 0.40 g |
| `(1 + 2z/h)` | **Height amplification.** z = height of attachment above grade, h = roof height | 1.0 at grade, 2.0 at mid-height, **3.0 at roof** |
| `a_p` | Component amplification factor — 1.0 if rigid (T_p < 0.06 s), 2.5 if flexible/flexibly-attached | Cabinets/shelving/furniture: `a_p = 1.0`; suspended ceilings/lights/piping: `a_p = 2.5` |
| `R_p` | Component response modification (ductility of the *anchorage*) | 1.5 (brittle/shallow anchors), 2.5 (typical), 6.0 (ductile) |
| `I_p` | Component importance factor | 1.0 normal; **1.5** if life-safety-critical, contains hazardous material, or is required for egress |
| `W_p` | Component operating weight | see §6 |

**For simulation (not design) use the un-reduced acceleration:**

```
PFA(z)        ≈ PGA · (1 + 2 z/h)                    [peak floor acceleration]
a_component   ≈ PFA(z) · a_p                          [peak acceleration felt by the object]
```

⚠️ Do **not** divide by `R_p` for simulation. `R_p` is a design ductility allowance, not physics.
Dividing by it would under-predict real motion by 1.5–6×.

**Worked examples (S_DS = 1.0 g, so base PGA ≈ 0.40 g):**

| Building | h | z | (1+2z/h) | PFA (g) |
|---|---|---|---|---|
| 1-storey house, ground floor | 3 m | 0 | 1.0 | 0.40 |
| 2-storey house, upper floor | 6 m | 3 | 2.0 | 0.80 |
| 2-storey house, attic/roof shelf | 6 m | 5.5 | 2.83 | 1.13 |
| 20-storey tower, floor 2 | 60 m | 6 | 1.2 | 0.48 |
| 20-storey tower, floor 10 | 60 m | 30 | 2.0 | 0.80 |
| 20-storey tower, floor 20 | 60 m | 60 | 3.0 | 1.20 |

**Ledge UI mapping:** ask the user for *storey number* and *total storeys*, set `z/h = (n−1)/N`
(top-of-slab of storey n), and apply `(1 + 2z/h)`.

## 3.2 ASCE 7-22 §13.3.1 — the modern (better) form

ASCE 7-22 replaced the linear height factor with a mode-shape-aware one. Worth implementing because
it correctly captures that **stiff low-rise buildings amplify at the roof much more than tall
flexible ones do.**

```
F_p = 0.4 · S_DS · I_p · W_p · (H_f / R_μ) · (C_AR / R_po)

H_f = 1 + a1 (z/h) + a2 (z/h)^10
a1  = 1 / T_a   ≤ 2.5
a2  = [1 − (0.4/T_a)² ] ≥ 0
R_μ = sqrt( 1.1 · R / (I_e · Ω0) )   ≥ 1.3     (structure ductility reduction)
C_AR = component resonance ductility factor (1.0 rigid → 2.2 flexible; Table 13.5-1/13.6-1)
R_po = component strength factor (1.3 typical for anchorage)
```

For an unreduced *simulation* amplification, use just `H_f`:

```
PFA(z) = PGA · H_f
```

| Building | T_a | a1 | a2 | H_f at roof (z/h=1) |
|---|---|---|---|---|
| 1-storey wood house (T_a ≈ 0.11 s) | 0.11 | 2.5 (capped) | 0 (0.4/0.11 > 1) | 3.5 |
| 3-storey wood (T_a ≈ 0.26 s) | 0.26 | 2.5 (capped) | 0 | 3.5 |
| 6-storey concrete (T_a ≈ 0.55 s) | 0.55 | 1.82 | 0.47 | 3.29 |
| 20-storey steel (T_a ≈ 1.6 s) | 1.6 | 0.63 | 0.94 | 2.57 |

Note the physically correct trend: short stiff houses whip harder at the roof
(H_f ≈ 3.5) than tall towers (H_f ≈ 2.6).

## 3.3 Building fundamental period — ASCE 7-16 Eq. 12.8-7

```
T_a = C_t · h_n^x        [h_n = structural height]
```

| Structural system | C_t (h in **m**) | C_t (h in ft) | x |
|---|---|---|---|
| Steel moment-resisting frame | 0.0724 | 0.028 | 0.8 |
| Concrete moment-resisting frame | 0.0466 | 0.016 | 0.9 |
| Steel eccentrically braced frame / BRBF | 0.0731 | 0.030 | 0.75 |
| **All other structural systems** (incl. wood-frame houses, shear-wall, masonry) | **0.0488** | 0.020 | **0.75** |

Rule of thumb: `T ≈ 0.1 N` (N = number of storeys) for moment frames.

| Building | h_n | T_a (all-other) | T ≈ 0.1N |
|---|---|---|---|
| 1-storey house | 3 m | 0.111 s | 0.10 s |
| 2-storey house | 6 m | 0.187 s | 0.20 s |
| 4-storey apartment | 12 m | 0.315 s | 0.40 s |
| 10-storey concrete | 32 m | 0.656 s (0.0466·32^0.9 = 0.98 s for concrete MRF) | 1.0 s |
| 20-storey steel MRF | 60 m | 0.0724·60^0.8 = **1.90 s** | 2.0 s |

Measured periods of **light wood-frame single-family houses: 0.10–0.30 s** (ambient) rising to
0.3–0.5 s during strong shaking as nails yield.

## 3.4 Floor response spectrum / resonance

The object on the floor sees a *filtered* motion. Simplest useful model — cascade the floor as a
SDOF at `T_f = T_a` with damping `ζ_f = 0.05`:

```
a_floor(t) = solve SDOF( T_f, ζ_f ) driven by a_ground(t), then add ü_g:
  ẍ + 2ζ_f ω_f ẋ + ω_f² x = −ü_g(t)
  a_floor(t) = ü_g(t) + ẍ(t)          [absolute acceleration]
Scale so max|a_floor| = PGA · H_f(z)   [ties back to §3.1/3.2]
```

Component-on-floor resonance amplification (Singh's / ASCE-style):

```
A_res = 1 / (2 ζ_p)         at exact tuning T_p = T_f  (ζ_p = component damping)
```
capped at ~4–5 in practice (ASCE 7's `a_p = 2.5` embodies this cap). Furniture is heavily damped
(ζ ≈ 0.10–0.20) so real amplification is 2.5–5×, and **rocking objects detune themselves** as soon
as they lift off — another reason not to over-trust linear resonance.

**Where this matters most:** a 2-storey wood house has `T_f ≈ 0.19 s`; a stiff, heavy object on a
flexible shelf (shelf period 0.15–0.3 s) is close to tuning. That's the classic "everything came off
the second-floor bookshelf" outcome.

---
---

# 4. Rigid-block response — the core physics ⭐

This section is the **analytical ground truth** the 3D physics engine must be validated against.

## 4.1 Geometry and notation

Rectangular block, **width 2b**, **height 2h**, mass **m**, uniform density, resting on a rigid
floor. Base excitation `ü_g(t)` horizontal, `v̈_g(t)` vertical (optional).

```
R  = √(b² + h²)                     distance from base corner to centre of mass
α  = atan(b / h)                    slenderness / critical tilt angle  (Housner's α)
I_O = (4/3) m R²                    mass moment of inertia about a base corner (rect. block)
p  = √( m g R / I_O ) = √( 3g / (4R) )      frequency parameter  [rad/s]
```

`p` is **not** a natural frequency (the block has none), but it sets the timescale. Numbers:

| Object | 2b (m) | 2h (m) | aspect h/b | α (°) | R (m) | p (rad/s) | 1/p (s) |
|---|---|---|---|---|---|---|---|
| Tall bookshelf | 0.30 | 2.00 | 6.67 | 8.53 | 1.011 | 2.70 | 0.371 |
| Short bookshelf | 0.30 | 0.90 | 3.00 | 18.43 | 0.474 | 3.94 | 0.254 |
| Wardrobe | 0.60 | 2.10 | 3.50 | 15.95 | 1.092 | 2.60 | 0.385 |
| Refrigerator | 0.75 | 1.80 | 2.40 | 22.62 | 0.976 | 2.75 | 0.364 |
| Water heater (50 gal) | 0.56 | 1.50 | 2.68 | 20.5 | 0.800 | 3.03 | 0.330 |
| Vase on shelf | 0.12 | 0.35 | 2.92 | 18.9 | 0.185 | 6.30 | 0.159 |
| 55" TV on stand | 0.30 | 0.80 | 2.67 | 20.6 | 0.427 | 4.15 | 0.241 |
| Filing cabinet 4-dr | 0.46 | 1.32 | 2.87 | 19.2 | 0.699 | 3.24 | 0.308 |

⚠️ **For non-uniform mass distribution** (loaded bookshelf, top-heavy wardrobe, TV on a light
stand), replace the geometric centroid with the true centre of mass at height `h_cm` and horizontal
half-base `b`:
```
R = √(b² + h_cm²),  α = atan(b / h_cm),  I_O = I_cm + m R²,  p = √(m g R / I_O)
```
For a general body, `I_O = I_cm + mR²`; for a uniform box `I_cm = (m/12)(4b² + 4h²) = (m/3)(b²+h²)`
which gives `I_O = (4/3)mR²`. ✅

## 4.2 What happens first: slide or rock? (the master branch)

For a block on a floor with static friction coefficient `μ_s`, with base acceleration amplitude `a`:

```
Sliding initiates when     |a| > μ_s · (g + v̈_g)              → a_slide = μ_s g
Rocking (uplift) initiates when |a| > g · b / h = g · tan α    → a_rock  = g tan α
```

**Therefore:**

| Condition | Behaviour |
|---|---|
| `μ_s < tan α  (= b/h)` | **Pure sliding.** Block slides before it can uplift. Common for slender objects on slick floors. |
| `μ_s > tan α` | **Pure rocking.** Block uplifts before it can slip. Common on carpet or with rubber feet. |
| `μ_s ≈ tan α` | **Slide-rocking** (coupled). The messy regime; needs the full coupled equations. |

Worked: a bookshelf with `b/h = 0.15` (tan α = 0.15) on carpet (`μ_s = 0.7`) → **rocks**. The same
bookshelf on polished tile with plastic glides (`μ_s = 0.25`) → still rocks (0.25 > 0.15). A
refrigerator with `b/h = 0.417` on vinyl (`μ_s = 0.35`) → **slides**. This matches observation:
fridges *walk*, bookcases *fall over*.

Also include the **jump/uplift** condition: if `v̈_g < −g`, the object leaves the floor entirely
(free flight). Rare below MMI IX but should be handled.

## 4.3 Sliding — how far

Once sliding starts, integrate the **Newmark (1965) sliding-block** equations. Newmark, N.M.
(1965), *Effects of earthquakes on dams and embankments*, **Géotechnique 15(2), 139–160**.

```
State: x (relative displacement of block w.r.t. floor), ẋ

STUCK  (ẋ = 0):  remains stuck while  |m·ü_g(t)| ≤ μ_s·m·(g + v̈_g)
                 i.e. |ü_g| ≤ μ_s (g + v̈_g)

SLIDING (ẋ ≠ 0): ẍ = −ü_g(t) − μ_k · (g + v̈_g) · sign(ẋ)

Transition SLIDING → STUCK when ẋ crosses zero AND |ü_g| ≤ μ_s (g + v̈_g).
```

Integrate with RK4 or, better, a **fixed-step semi-implicit scheme with sub-stepping around zero
crossings of ẋ** (use bisection to find the crossing to 1e-6 s). Newmark's method is exact in the
limit Δt → 0 and stable at Δt = 0.005 s.

**Closed-form for a single rectangular pulse** of amplitude `a_p`, duration `t_d`, with
`a_p > μ_k g`:
```
Δv    = (a_p − μ_k g) · t_d                    velocity gained
d_slide = (a_p − μ_k g)·t_d² / 2  +  Δv² / (2 μ_k g)
        = (a_p − μ_k g) t_d² / 2 · [ 1 + (a_p − μ_k g)/(μ_k g) ]
```

**Sanity numbers** (single 0.5 s pulse, μ_k = 0.3, so μ_k g = 2.94 m/s²):

| PGA | a_p (m/s²) | Δv (m/s) | slide distance |
|---|---|---|---|
| 0.30 g | 2.94 | 0 | 0 (no slip) |
| 0.40 g | 3.92 | 0.49 | 0.163 m |
| 0.60 g | 5.88 | 1.47 | 0.735 m |
| 0.80 g | 7.85 | 2.45 | 1.63 m |

Under a full accelerogram the accumulated displacement scales roughly as
`d ≈ 0.5 · PGV² / (μ_k g) · (number of effective large pulses)`. Cumulative sliding of
**0.1–0.5 m is typical** for μ ≈ 0.3 at MMI VII–VIII; that is enough for an object on a shelf to
walk off the edge (see §4.8).

**Falling-off-a-shelf criterion:** `d_slide_cumulative > distance from object edge to shelf edge`.
This is the single most common nonstructural failure and is *pure sliding*, not rocking.

## 4.4 Rocking — Housner's equation of motion

Housner, G.W. (1963). *The behavior of inverted pendulum structures during earthquakes*,
**BSSA 53(2), 403–417**. The foundational paper — everything below descends from it.

Let `θ` be rotation about the pivoting corner, positive when rocking about the **left** corner
(O') and negative about the **right** corner (O).

**Exact nonlinear EOM** (horizontal excitation only):

```
θ̈ = − p² [ sin( α·sgn(θ) − θ )  +  (ü_g(t)/g) · cos( α·sgn(θ) − θ ) ]
```

with `p² = 3g/(4R)` (rectangular block). Expanded:

```
θ > 0 (rocking about left corner):
   θ̈ = − p² [ sin(α − θ) + (ü_g/g) cos(α − θ) ]
θ < 0 (rocking about right corner):
   θ̈ = − p² [ sin(−α − θ) + (ü_g/g) cos(−α − θ) ]
```

**With vertical excitation** — replace `g` by `(g + v̈_g(t))` in the *gravity* term only:

```
θ̈ = − p² [ (1 + v̈_g/g)·sin(α·sgn θ − θ)  +  (ü_g/g)·cos(α·sgn θ − θ) ]
```

**Linearised form** (valid for slender blocks, α < ~20°, θ small):

```
θ̈ = p² [ θ − α·sgn(θ) ]  −  p² · ü_g/g
```
Note the **positive** `+p²θ` — the rocking block is *dynamically unstable* about θ = 0; its
"stiffness" is negative. The free-rocking solution is hyperbolic, `θ ~ cosh(pt)`, not sinusoidal.

**Free-rocking period** (finite amplitude θ₀ < α), Housner's exact result:

```
T_rock = (4/p) · cosh⁻¹ [ 1 / (1 − θ₀/α) ]
```
→ **T_rock → ∞ as θ₀ → α**. This is the amplitude-softening that makes overturning a *pulse-energy*
problem, not a *spectral acceleration* problem.

### 4.4.1 Impact and the coefficient of restitution

When `θ` crosses zero, the block impacts and instantaneously switches pivot corner. Conserving
angular momentum about the *new* corner gives Housner's classical restitution:

```
r  =  θ̇_after / θ̇_before  =  1 − (3/2) · sin² α
```

Energy ratio per impact `= r²`. Notes:

- `r ≤ 1` requires nothing; `r ≥ 0` requires `sin²α ≤ 2/3`, i.e. **α ≤ 54.7°**. Above that, the
  block is so squat that the momentum-conservation model breaks down (it bounces/slides instead).
- **Experimentally r is lower than Housner's value** — measured values are typically
  `r_exp ≈ (0.75–0.95) · r_Housner` because of local crushing, bouncing and imperfect corners
  (Aslam, Godden & Scalise 1980, *Earthquake rocking response of rigid blocks*, **ASCE J. Struct.
  Div. 106(ST2)**; Peña et al. 2007, **EESD 36, 2383–2399**).
- **[Ledge recommendation]** use `r = η · (1 − 1.5 sin²α)` with material factor `η`:

| Contact | η |
|---|---|
| Hard/hard (ceramic on stone, steel on concrete) | 0.95 |
| Wood on wood, wood on tile | 0.90 |
| Wood/plastic on vinyl or laminate | 0.85 |
| Anything on carpet or a rug | 0.65 (carpet dissipates heavily and also raises μ) |
| Rubber feet | 0.70 |

**Restitution values for our object set:**

| Object | α (°) | r_Housner | r with η |
|---|---|---|---|
| Tall bookshelf | 8.53 | 0.967 | 0.870 (carpet: 0.628) |
| Wardrobe | 15.95 | 0.887 | 0.798 |
| Refrigerator | 22.62 | 0.778 | 0.739 (η=0.95) |
| Vase on shelf | 18.9 | 0.843 | 0.801 |

## 4.5 The overturning criterion — and why the static one is wrong

### 4.5.1 The (bad) static criterion

```
STATIC:  block overturns if  a_max > g · tan α  =  g · b/h
```

This says a tall bookshelf (tan α = 0.15) overturns at **0.15 g** — i.e. at MMI VI. Reality: tall
bookshelves survive MMI VI routinely and often survive MMI VII. **The static criterion
over-predicts overturning by a factor of 2–5 for real ground motion.** Why:

1. `a > g tan α` only makes the block **start to rotate**. Rotation ≠ overturning.
2. To overturn, the block must be rotated all the way to `θ = α`, which requires **work**
   `W = m g R (1 − cos α)` to be delivered before the pulse reverses.
3. Real ground motion reverses every ~0.2–0.5 s, pushing the block back.
4. Each impact removes `(1 − r²)` of the rocking energy.

### 4.5.2 The energy criterion (rigorous, implementable)

Potential energy of the centre of mass, rocking at angle θ:
```
U(θ) = m g R [ cos(α − |θ|) − cos α ]        ... measured from rest
U_max = U(α) = m g R (1 − cos α)             ... the "overturning barrier"
```

**Instantaneous overturning is certain if, at any moment,**
```
½ · I_O · θ̇²  +  m g R cos(α − |θ|)   ≥   m g R          (and the excitation is not decelerating it)
```
i.e. the block already has enough kinetic energy to climb over the balance point.

**Impulse criterion.** If the base receives a sudden velocity change `Δv` (an idealised pulse),
angular momentum about the pivot gives `θ̇₀ = 3 Δv cos α / (4R)`. Requiring
`½ I_O θ̇₀² ≥ m g R (1 − cos α)`:

```
             1        ⎡ 8 g R (1 − cos α) ⎤ ½
Δv_min  =  ─────── · ⎢ ───────────────── ⎥
            cos α     ⎣         3         ⎦
```

**Small-α approximation:** `Δv_min ≈ 2b √( g / (3h) ) ≈ 1.155 · b · √(g/h)`.

This is the **velocity criterion** — the second, essential half of the overturning condition, and
exactly the point Ishiyama, Y. (1982), *Motions of rigid bodies and criteria for overturning by
earthquake excitations*, **EESD 10(5), 635–650** (doi:10.1002/eqe.4290100502) made: *"the horizontal
velocity as well as the acceleration must be taken into account as criteria for overturning."*
Ishiyama classifies motion into six regimes — rest, slide, rotation, slide-rotation, translation
jump, rotation jump — and introduces a *tangential* restitution coefficient for the impulse at
impact. Adopt his six-state taxonomy as our state machine (§4.7).

**Δv_min values (m/s):**

| Object | b (m) | h_cm (m) | α (°) | Δv_min (m/s) | ≈ PGV (cm/s) | ≈ MMI (Worden) |
|---|---|---|---|---|---|---|
| Tall bookshelf | 0.15 | 1.00 | 8.53 | 0.176 | 17.6 | VI.9 |
| Short bookshelf | 0.15 | 0.45 | 18.4 | 0.267 | 26.7 | VII.5 |
| Wardrobe | 0.30 | 1.05 | 16.0 | 0.522 | 52.2 | VIII.7 |
| Refrigerator | 0.375 | 0.90 | 22.6 | 0.686 | 68.6 | IX.1 |
| Water heater | 0.28 | 0.75 | 20.5 | 0.480 | 48.0 | VIII.5 |
| Vase on shelf | 0.06 | 0.175 | 18.9 | 0.109 | 10.9 | VI.3 |
| 55" TV on stand | 0.15 | 0.40 | 20.6 | 0.286 | 28.6 | VII.6 |

Notice these are **PGV-like** thresholds and they line up beautifully with observed damage: small
objects go at MMI VI, bookshelves at VII, fridges at IX. The **static acceleration criterion would
have put the bookshelf at MMI VI and the fridge at MMI VII** — badly wrong. ✅

### 4.5.3 The combined (Ishiyama-style) criterion — use this as the fast screen

```
OVERTURNING requires BOTH:
  (A) PGA_floor  >  g · tan α          (must be able to lift off at all)
  (B) PGV_floor  >  k · Δv_min          (must have enough energy in one pulse)

with k ≈ 1.0 for a single near-fault pulse,
     k ≈ 1.4–2.0 for ordinary broadband motion  [Ledge fit]
     (the block dissipates at impacts and the pulse velocity is only a fraction of PGV)
```

Use `k = 1.6` as the default screen. Then confirm with the full time-history integration (§4.7).

### 4.5.4 Makris–Roussos / Zhang–Makris pulse scaling law

Makris, N. & Roussos, Y. (2000), *Rocking response of rigid blocks under near-source ground
motions*, **Géotechnique 50(3), 243–262**; Zhang, J. & Makris, N. (2001), *Rocking response of
free-standing blocks under cycloidal pulses*, **ASCE J. Eng. Mech. 127(5), 473–482**.

The dimensionless statement: for a block of slenderness `α` and frequency parameter `p` excited by a
pulse of acceleration amplitude `a_p` and circular frequency `ω_p`, the response depends **only** on

```
Π1 = a_p / (g tan α)          normalised amplitude
Π2 = ω_p / p                  normalised pulse frequency
Π3 = α                        slenderness
Π4 = r                        restitution
```

Consequences you should encode:

1. **Self-similarity / size effect.** Two geometrically similar blocks (same α) with different
   sizes respond identically *if* `ω_p/p` is the same. Since `p ∝ 1/√R`, a **larger block is more
   stable** under the same pulse: doubling all dimensions halves `p·`(pulse period ratio) and
   roughly **doubles the pulse amplitude needed to overturn**. This is why a large heavy wardrobe
   survives shaking that topples a small identical-shaped shelf unit. Do not let the physics engine
   lose this.
2. **Two overturning modes** exist: overturning **without impact** (one big pulse, low `ω_p/p`) and
   overturning **with one or more impacts** (higher `ω_p/p`). The boundary in the
   `(ω_p/p, a_p/(g tanα))` plane is *non-monotonic and fractal-edged* — there are "safe islands"
   where a *larger* pulse does *not* overturn the block. **Never present overturning as a smooth
   monotonic function of PGA.** Report it probabilistically.
3. **Asymptotes.**
   - `ω_p/p → 0` (very long pulse): boundary → `a_p/(g tan α) = 1` (the static criterion is
     recovered — and only here is it valid).
   - `ω_p/p → ∞` (very short pulse): boundary → the **velocity criterion** of §4.5.2, i.e.
     `a_p/ω_p = v_p ≥ Δv_min`. Overturning acceleration grows **linearly** with `ω_p`.
   - The "minimum overturning acceleration" over all frequencies occurs around `ω_p/p ≈ 3–6` and
     is typically **1.2–2.0 × g tan α** for `r` from Housner and α = 8–20°.
4. **Practical rule [Ledge fit]:** the **overturning acceleration spectrum** for broadband records
   is well approximated by
   ```
   a_OT / (g tan α)  ≈  1 + 0.55 · (ω_p / p)      for ω_p/p ∈ [0.5, 10]
   ```
   with `ω_p = 2π / T_p`, `T_p` = the dominant pulse period of the record (§2.3). Calibrate this
   constant against your own numerical solver on the El Centro / Sylmar / Kobe set before shipping.

### 4.5.5 Charalampakis energy-based exact criterion (2022)

Charalampakis, A.E. et al. (2022), *New insights on rocking of rigid blocks: Analytical solutions
and exact energy-based overturning criteria*, **EESD 51(8)**, doi:10.1002/eqe.3649. Gives a closed
form for the free-rocking phases between impacts, which lets you integrate exactly between impacts
rather than numerically. Worth adopting if solver performance becomes a bottleneck.

## 4.6 Pulse extraction (needed for §4.5.4)

Fit a **Mavroeidis–Papageorgiou (2003)** pulse to the velocity record
(**BSSA 93(3), 1099–1131**):

```
v(t) = A/2 · [1 + cos( 2π f_p (t − t0) / γ )] · cos( 2π f_p (t − t0) + ν ),
       for |t − t0| ≤ γ / (2 f_p)
```
Parameters: A (pulse amplitude, ≈ PGV), f_p (pulse frequency), γ (number of half-cycles, 1–3),
ν (phase), t0 (time of pulse peak). Fit by least squares to the largest-energy window; or, cheaply,
take `T_p = 1/f_p` as **the period of the peak of the pseudo-velocity response spectrum** (5 %
damping) — that's the Baker (2007) shortcut and is 1 line of code once you have a response spectrum.

## 4.7 The reference numerical solver (our ground truth)

**State machine — Ishiyama's six modes:**

```
0  REST
1  SLIDE            (translation, no rotation)
2  ROCK             (rotation, no slip at pivot)
3  SLIDE-ROCK       (rotation + slip at pivot)
4  FREE-FLIGHT      (translation jump — both corners off the floor)
5  ROCK-JUMP        (rotation jump — bounces at impact)
6  OVERTURNED       (absorbing state, |θ| ≥ α with θ̇ same sign)
```

For v1, implement modes 0, 1, 2, 6, and treat 3/4/5 as escalations (log them, approximate 3 as
whichever of 1/2 has the larger driving margin).

**Full state vector:** `[ x, ẋ, θ, θ̇, pivot ∈ {−1, 0, +1} ]`.

**Per-step algorithm (Δt = 0.002 s recommended; 0.005 s acceptable):**

```
1.  Read ü_g(t), v̈_g(t) at the current time (linear interpolation of the accelerogram).
    N(t) = m (g + v̈_g)                                  # normal force, floor to block
    if N(t) <= 0: mode = FREE-FLIGHT

2.  If mode == REST:
       rock_margin  = |ü_g| / (g + v̈_g)  −  tan α
       slide_margin = |ü_g| / (g + v̈_g)  −  μ_s
       if both < 0: stay REST
       elif rock_margin > slide_margin: mode = ROCK, θ = 0, θ̇ = 0, pivot = −sign(ü_g)
       else: mode = SLIDE

3.  If mode == SLIDE:
       ẍ = −ü_g − μ_k (g + v̈_g) sign(ẋ)
       integrate (RK4).
       On ẋ zero-crossing (bisect to 1e-7 s): if |ü_g| ≤ μ_s(g+v̈_g) → REST else keep sliding.
       Also re-check the rocking condition each step: if |ü_g|/(g+v̈_g) > tan α → SLIDE-ROCK.
       Accumulate |Δx| into slide_path and (x) into slide_net.

4.  If mode == ROCK:
       θ̈ = −p² [ (1+v̈_g/g) sin(α sgn θ − θ) + (ü_g/g) cos(α sgn θ − θ) ]
       integrate (RK4).
       (a) If |θ| ≥ α AND θ̇ · sgn(θ) > 0  →  mode = OVERTURNED. STOP.
       (b) If θ crosses 0 (bisect):
              apply impact:  θ̇ ← r · θ̇ ;  pivot flips ;  count impact
              if |θ̇| < ε_stop (e.g. 1e-3 rad/s): mode = REST
       (c) Check slip at pivot: required tangential force
              needs  |F_t| ≤ μ_s |F_n| ;  if violated → SLIDE-ROCK

5.  Record: max|θ|/α (the "tip ratio"), n_impacts, slide_net, slide_path, mode history.
```

**Outputs to expose to the app:**

| Output | Meaning |
|---|---|
| `outcome ∈ {STAYS, SLIDES, ROCKS, OVERTURNS}` | primary result |
| `tip_ratio = max|θ| / α` | 0 = never lifted; 1.0 = overturned. **0.4 is a useful "close call" line.** |
| `slide_net` (m) | net displacement — compare to distance-to-shelf-edge / distance-to-bed |
| `slide_path` (m) | total path length — proxy for scuffing/energy |
| `n_impacts` | proxy for damage to the object and to the floor |
| `t_overturn` (s) | when in the record it fell — early = worse (people still in bed) |
| `E_impact = m g h_cm` (J) | energy delivered on landing (see §7) |

**Numerical warnings.**
- The rocking ODE is stiff near impact. Use **event detection with bisection**, never a fixed grid.
- Never let `|θ|` exceed `α` without checking `θ̇` sign — a block can reach θ = α with θ̇ < 0 and
  fall *back*. That is exactly the near-miss case and the physics engine will get it wrong if you
  don't.
- **Run an ensemble.** Because of §4.5.4(2), a single deterministic run is not meaningful.
  Run **N = 20–50** realisations (different synthetic phase seeds, ±10 % on μ, ±5 % on `h_cm`, ±3 %
  on `b`) and report `P(overturn)`. That probability is what feeds the hazard score (§7).

## 4.8 Centre-of-mass height, aspect ratio, and shelves

### 4.8.1 Sensitivity to h_cm

`Δv_min ≈ 1.155 · b √(g/h_cm)` — but `a_rock = g·b/h_cm`. So:

- Raising the CoM by 20 % (loading the *top* shelves of a bookcase) **lowers the rocking threshold
  by 17 %** and lowers `Δv_min` by ~9 %.
- **Loading a bookcase from the bottom up is a real, free mitigation** and FEMA E-74 says so.
  Quantify it in the app: heavy items on the bottom shelf move `h_cm` from ~0.55 H to ~0.40 H,
  raising `a_rock` by ~37 %.

### 4.8.2 Aspect ratio sweep (b/h) — the headline table

Overturn thresholds for a floor-standing object of total height `H = 2h`:

| h/b (slenderness) | tan α | a_rock (g) | α (°) | Housner r | Verdict at MMI VII (0.25 g floor) |
|---|---|---|---|---|---|
| 1.0 (cube) | 1.00 | 1.00 | 45.0 | 0.25 | Safe — will slide first |
| 1.5 | 0.667 | 0.667 | 33.7 | 0.54 | Safe |
| 2.0 | 0.500 | 0.500 | 26.6 | 0.70 | Safe from rocking |
| 2.5 | 0.400 | 0.400 | 21.8 | 0.79 | Marginal |
| 3.0 | 0.333 | 0.333 | 18.4 | 0.85 | Rocks at strong MMI VII |
| 4.0 | 0.250 | 0.250 | 14.0 | 0.91 | **Rocks at MMI VII** |
| 5.0 | 0.200 | 0.200 | 11.3 | 0.94 | Rocks; overturns at MMI VIII |
| 6.0 | 0.167 | 0.167 | 9.5 | 0.96 | **Rocks at MMI VI, overturns at VII–VIII** |
| 8.0 | 0.125 | 0.125 | 7.1 | 0.977 | Overturns readily |
| 10.0 | 0.100 | 0.100 | 5.7 | 0.985 | Overturns at MMI VI–VII |

**Rule of thumb to surface in the UI:** anything with **height > 3× depth** and not anchored is a
candidate hazard; **height > 5× depth** is a serious one. FEMA E-74 uses essentially this rule for
"tall, narrow furniture."

### 4.8.3 Objects on shelves vs on the floor

Three differences, all important:

1. **Input motion is amplified.** The shelf is a flexible cantilever/plate. Measured shelf
   amplification (Chaudhuri & Hutchinson 2005, 2006; shake-table tests of laboratory equipment on
   shelving) is typically **1.5–3.0×** the floor motion, and the furniture unit itself may amplify
   1.5–2× on top of that. **[Ledge model]**:
   ```
   a_shelf = a_floor · A_furn · A_shelf
   A_furn  = 1.0 (rigid, anchored)  |  1.3 (unanchored, squat)  |  1.8 (tall unanchored bookcase, at its top)
   A_shelf = 1.0 + 1.2 · (z_shelf / H_furniture)         # 1.0 at floor level → 2.2 at top shelf
   ```
   So an object on the **top shelf of a tall unanchored bookcase can see ~3–4× the floor PGA.**
2. **The failure mode is different.** Floor objects overturn *in place*. Shelf objects **slide off
   and fall**. The criterion is `slide_net > edge_distance`, and the consequence is
   `E = m·g·(z_shelf + person_height_offset)`.
3. **The consequence is worse per kilogram.** A 3 kg vase falling from 1.8 m delivers 53 J to a
   head — comparable to the 49–50 J of an EN 397 / EN 812 industrial helmet impact test. A 3 kg
   vase sitting on the floor delivers nothing.

**Shelf-object model:** treat it as a block with its own `b, h_cm, μ` on a base excitation of
`a_shelf(t)`, run the same solver, and add the `edge_distance` check.

### 4.8.4 Wall-mounted vs free-standing

Wall-mounted objects (TVs, mirrors, pictures, cabinets) do not rock — they fail by **fastener
pull-out or hook disengagement**. Model as:
```
F_demand = m · a_component   (a_component from §3.1, with a_p = 1.0 for rigid mounts)
F_capacity:
  drywall anchor (toggle, 1/8")     ≈  0.20–0.35 kN in shear   → holds ~20–35 kg static
  drywall screw into stud (#8, 2.5")≈  0.9–1.4 kN withdrawal
  lag screw 1/4" × 3" into stud     ≈  2.7–4.0 kN
  single open picture hook          ≈  fails at ANY out-of-plane swing — the classic MMI V failure
Ratio = F_demand / F_capacity ;  > 1.0 → falls
```
The dominant real-world failure is **not** anchor strength — it is **hook geometry**: a picture on
an open hook walks off with a few millimetres of swing. FEMA E-74 recommends **closed hooks /
two-point mounting / earthquake-rated hangers** precisely for this.

## 4.9 Validation plan for the 3D physics engine

| Test | Analytic expectation | Tolerance |
|---|---|---|
| Static tilt: rotate floor slowly | block tips at exactly `atan(b/h)` | ±0.5° |
| Static friction: tilt floor slowly | block slips at exactly `atan(μ_s)` | ±0.5° |
| Free rocking release from θ₀ = 0.5α | period `T = (4/p)·cosh⁻¹[1/(1−0.5)] = (4/p)·1.3170` | ±3 % |
| Free rocking decay | successive amplitude ratio = `r²` in energy → amplitude ratio ≈ derived from `r` | ±5 % |
| Constant-acceleration ramp | onset of uplift at `a = g tan α` | ±2 % |
| Rectangular pulse sliding | closed form of §4.3 | ±2 % |
| El Centro NS ×1.0, bookshelf (b=0.15, h=1.0, μ=0.5) | rocks, tip_ratio < 1, `n_impacts` in 4–12 | qualitative + tip_ratio ±0.15 |
| El Centro NS ×2.0, same block | overturns | must match |
| Size effect: double all dimensions | overturning PGA increases ~1.4–2× | must be monotone increasing |
| Energy check, free rocking, r = 1 | total energy conserved | drift < 0.5 % over 20 s |

**Failure mode to watch for:** most game physics engines (PhysX, Havok, Bullet) use a
box-vs-plane contact with 4 point contacts, penalty/soft constraints and a fixed 60 Hz step. They
tend to **over-damp rocking** (spurious energy loss ≈ extra restitution) and **under-predict
overturning**. Run at ≥ 240 Hz substeps, set restitution to 0, use high solver-iteration counts, and
calibrate the engine's effective `r` against the free-rocking decay test above.

---
---

# 5. Friction coefficients

Sources:
- **[M]** *Marks' Standard Handbook for Mechanical Engineers*, 12th ed., Table 3.2.1 (Friction).
- **[ET]** The Engineering ToolBox, "Friction and Friction Coefficients" (compilation of [M],
  Rabinowicz, and Bowden & Tabor), https://www.engineeringtoolbox.com/friction-coefficients-d_778.html
- **[CH]** Chaudhuri, S.R. & Hutchinson, T.C. (2005), *Characterizing frictional behavior for use
  in predicting the seismic response of unattached equipment*, **Soil Dynamics and Earthquake
  Engineering 25(7–10), 591–604** — directly measured for seismic sliding of building contents.
- **[LGS]** Lopez Garcia, D. & Soong, T.T. (2003), *Sliding fragility of block-type non-structural
  components*, **EESD 32(1), 111–145**.
- **[BT]** Bowden, F.P. & Tabor, D., *The Friction and Lubrication of Solids*.

| Contact pair | μ_static | μ_kinetic | μ_design (use this) | Source / note |
|---|---|---|---|---|
| Wood on wood (dry, clean) | 0.25 – 0.50 | 0.20 – 0.40 | **0.35** | [M][ET] |
| Wood on wood (waxed / polished) | 0.15 – 0.25 | 0.10 – 0.20 | **0.20** | [ET] |
| Wood (furniture foot) on **carpet** | 0.55 – 0.90 | 0.50 – 0.80 | **0.70** | pile interlock; [CH] measured 0.6–0.9 on commercial loop carpet |
| Wood on **ceramic tile** (glazed) | 0.30 – 0.45 | 0.25 – 0.40 | **0.35** | [CH] |
| Wood on **vinyl / laminate / LVT** | 0.28 – 0.42 | 0.25 – 0.35 | **0.33** | [CH][ET] |
| Wood on **polished concrete** | 0.35 – 0.55 | 0.30 – 0.45 | **0.42** | [M] |
| Rubber feet on **hardwood** | 0.70 – 1.10 | 0.60 – 0.95 | **0.85** | rubber–dry wood [ET] |
| Rubber feet on **ceramic tile** (dry) | 0.65 – 1.00 | 0.55 – 0.85 | **0.75** | [ET] |
| Rubber feet on **tile (wet)** | 0.30 – 0.50 | 0.25 – 0.45 | **0.35** | wet tile is a real risk case |
| Rubber on concrete (dry) | 0.60 – 0.90 | 0.55 – 0.80 | **0.75** | [ET] |
| Felt pads on hardwood | 0.15 – 0.30 | 0.12 – 0.25 | **0.22** | ⚠️ felt glides are an *anti-mitigation* |
| PTFE / nylon glides on laminate | 0.10 – 0.20 | 0.08 – 0.16 | **0.14** | ⚠️ worst case |
| Plastic (HDPE/PP) on laminate | 0.20 – 0.35 | 0.18 – 0.30 | **0.28** | [ET] |
| Plastic (ABS appliance foot) on vinyl | 0.25 – 0.40 | 0.22 – 0.35 | **0.32** | [CH] |
| Glass on wood | 0.20 – 0.35 | 0.18 – 0.30 | **0.28** | [ET] |
| Glass on glass (dry) | 0.90 – 1.00 | 0.40 | **0.90** | [M] |
| Glass on ceramic tile | 0.30 – 0.50 | 0.25 – 0.40 | **0.38** | |
| Metal (steel) on ceramic tile | 0.30 – 0.50 | 0.25 – 0.42 | **0.40** | [CH] measured 0.35–0.45 |
| Steel on steel (dry, clean) | 0.74 | 0.57 | **0.65** | [M] classic value |
| Steel appliance foot on vinyl | 0.30 – 0.45 | 0.25 – 0.38 | **0.35** | [LGS] |
| Aluminium on wood | 0.25 – 0.40 | 0.22 – 0.33 | **0.30** | [ET] |
| Ceramic on granite / stone countertop | 0.35 – 0.60 | 0.30 – 0.50 | **0.45** | [ET] |
| Ceramic on glass shelf | 0.30 – 0.50 | 0.25 – 0.40 | **0.38** | |
| Cardboard / paper on wood shelf | 0.30 – 0.50 | 0.25 – 0.40 | **0.38** | books on shelves |
| Silicone / TPE anti-slip mat | 0.90 – 1.5 | 0.85 – 1.3 | **1.10** | mitigation product |
| **Museum putty / wax** (Quakehold, Museum Wax) | effectively bonded | — | model as **μ_eff ≈ 2–5**, i.e. holds up to ~2–5 g for objects < 5 kg | manufacturer test data; FEMA E-74 §6.4.7 |

**Modelling guidance.**
- Use `μ_k ≈ 0.85 μ_s` when only one value is known.
- Friction **drops with sliding velocity** for polymers and rises for rubber; ignoring this is fine
  below ~1 m/s.
- Apply a **±25 % lognormal uncertainty** on μ in the ensemble runs. Friction is the single largest
  source of variance in the slide/rock branch (§4.2), because the branch condition
  `μ_s ≶ tan α` is a hard switch.
- **Vertical acceleration modulates friction**: `F_f = μ (g + v̈_g) m`. During strong shaking with
  V/H = 0.6, the instantaneous friction capacity swings ±60 %, so sliding starts earlier than the
  `μ_s g` estimate. Include `v̈_g` in the solver.

---
---

# 6. Object masses, densities, centres of mass

Purpose: RoomPlan gives you a **bounding box** and a **category label**. From those you must
estimate mass. Use `m = ρ_eff × V_bbox`, clamped to the plausible mass range, and refine with the
category-specific rules.

Sources: manufacturer specification sheets (IKEA, Samsung, LG, Whirlpool, Herman Miller product
data), ASHRAE Handbook equipment weights, and FEMA E-74 Chapter 6 contents examples. Values are
**typical residential**, mid-range products, and should be treated as ±30 %.

| Object | Typical bbox W×D×H (m) | V (m³) | Mass (kg) | **ρ_eff (kg/m³)** | h_cm / H | Typical footing → friction pair | μ_design | h/b (slenderness) |
|---|---|---|---|---|---|---|---|---|
| **Bookshelf, tall, empty** (5–6 shelf) | 0.80×0.30×1.90 | 0.456 | 32 | **70** | 0.50 | wood/plastic glide on floor | 0.33 | 6.3 |
| **Bookshelf, tall, loaded** | 0.80×0.30×1.90 | 0.456 | 140 | **307** | 0.52 | as above | 0.33 | 6.3 |
| **Bookshelf, short, loaded** (3 shelf) | 0.80×0.30×0.90 | 0.216 | 60 | **278** | 0.50 | | 0.33 | 3.0 |
| **Wardrobe / armoire, loaded** | 1.00×0.60×2.10 | 1.260 | 130 | **103** | 0.50 | wood on floor | 0.35 | 3.5 |
| **Dresser, 6-drawer, loaded** | 1.40×0.50×0.85 | 0.595 | 95 | **160** | 0.48 | wood on floor | 0.35 | 1.7 |
| **Nightstand** | 0.45×0.40×0.60 | 0.108 | 18 | **167** | 0.48 | wood on floor | 0.35 | 1.5 |
| **Chest of drawers, tall (highboy)** | 0.90×0.45×1.40 | 0.567 | 75 | **132** | 0.48 | | 0.35 | 3.1 |
| **Desk** | 1.40×0.70×0.75 | 0.735 | 38 | **52** | 0.62 | wood/metal on floor | 0.35 | 1.1 |
| **Dining table (6-seat)** | 1.80×0.90×0.75 | 1.215 | 45 | **37** | 0.62 | wood on floor | 0.35 | 0.8 |
| **Coffee table** | 1.10×0.60×0.45 | 0.297 | 22 | **74** | 0.55 | | 0.35 | 0.8 |
| **Dining chair (wood)** | 0.45×0.50×0.90 | 0.203 | 7 | **35** | 0.45 | wood on floor | 0.35 | 4.0 |
| **Office chair (5-star base)** | 0.65×0.65×1.15 | 0.486 | 16 | **33** | 0.35 | castors — **treat as μ ≈ 0.02, free-rolling** | 0.02 | 3.5 |
| **Sofa, 3-seat** | 2.10×0.90×0.85 | 1.607 | 75 | **47** | 0.42 | wood/plastic on floor | 0.35 | 1.9 |
| **Armchair** | 0.95×0.90×0.95 | 0.812 | 35 | **43** | 0.42 | | 0.35 | 2.0 |
| **Bed, queen, w/ mattress** | 2.05×1.55×0.60 | 1.907 | 85 | **45** | 0.50 | wood on floor | 0.35 | 0.8 |
| **TV 32", on stand** | 0.73×0.20×0.50 | 0.073 | 5.0 | **68** | 0.55 | plastic on wood | 0.28 | 5.0 |
| **TV 43", on stand** | 0.97×0.22×0.62 | 0.132 | 8.0 | **61** | 0.55 | | 0.28 | 5.6 |
| **TV 55", on stand** | 1.23×0.25×0.78 | 0.240 | 16.0 | **67** | 0.55 | | 0.28 | 6.2 |
| **TV 65", on stand** | 1.45×0.30×0.90 | 0.392 | 23.0 | **59** | 0.55 | | 0.28 | 6.0 |
| **TV 75", on stand** | 1.68×0.35×1.02 | 0.600 | 34.0 | **57** | 0.55 | | 0.28 | 5.8 |
| **TV 85", on stand** | 1.90×0.38×1.15 | 0.830 | 48.0 | **58** | 0.55 | | 0.28 | 6.1 |
| **TV, wall-mounted (any)** | as above, D≈0.07 | — | same as above | — | 0.50 | **anchor check, not block model** | — | n/a |
| **Computer monitor 27"** | 0.62×0.20×0.50 | 0.062 | 6.0 | **97** | 0.50 | plastic on wood desk | 0.28 | 5.0 |
| **Refrigerator, top-freezer 18 cf** | 0.76×0.72×1.72 | 0.941 | 105 | **112** | 0.45 | plastic/steel foot on vinyl | 0.32 | 4.5 (about depth) / 4.5 |
| **Refrigerator, French-door 26 cf** | 0.91×0.78×1.78 | 1.263 | 150 | **119** | 0.45 | | 0.32 | 4.6 |
| **Dishwasher** (built-in) | 0.60×0.60×0.85 | 0.306 | 45 | **147** | 0.45 | usually screwed to counter | 0.32 | 2.8 |
| **Range / stove, freestanding electric** | 0.76×0.66×0.92 | 0.461 | 70 | **152** | 0.45 | steel foot on vinyl | 0.35 | 2.8 |
| **Range, gas** | 0.76×0.66×0.92 | 0.461 | 90 | **195** | 0.45 | | 0.35 | 2.8 |
| **Microwave (countertop)** | 0.50×0.40×0.30 | 0.060 | 15 | **250** | 0.45 | plastic on stone counter | 0.30 | 1.5 |
| **Washing machine, front-load** | 0.68×0.66×0.85 | 0.381 | 85 | **223** | 0.45 | rubber foot on vinyl/tile | 0.55 | 2.6 |
| **Clothes dryer** | 0.68×0.68×0.95 | 0.439 | 40 | **91** | 0.45 | | 0.45 | 2.8 |
| **Water heater, 40 gal, empty** | Ø0.46 × 1.42 | 0.236 | 55 | **233** | 0.50 | steel on concrete | 0.45 | 6.2 (about Ø) |
| **Water heater, 40 gal, FULL** | Ø0.46 × 1.42 | 0.236 | **206** | **873** | 0.50 | **anchor: 2 straps required** | 0.45 | 6.2 |
| **Water heater, 50 gal, FULL** | Ø0.56 × 1.50 | 0.369 | **250** | **677** | 0.50 | | 0.45 | 5.4 |
| **Kitchen cabinet, upper, loaded** | 0.90×0.35×0.75 | 0.236 | 45 | **191** | 0.50 | **wall-anchored** | — | n/a |
| **Filing cabinet, 4-drawer, loaded** | 0.46×0.72×1.32 | 0.437 | 115 | **263** | 0.48 | steel on floor | 0.40 | 5.7 (about width) |
| **China cabinet / hutch, loaded** | 1.10×0.45×2.00 | 0.990 | 130 | **131** | 0.55 | wood on floor | 0.35 | 4.4 |
| **Piano, upright** | 1.50×0.62×1.25 | 1.163 | 250 | **215** | 0.45 | castors — **μ ≈ 0.05** | 0.05 | 2.0 |
| **Aquarium, 200 L + stand** | 1.20×0.45×1.30 | 0.702 | 250 | **356** | 0.55 | wood on floor | 0.35 | 2.9 |
| **Floor lamp** | 0.35×0.35×1.65 | 0.202 | 7 | **35** | **0.28** (weighted base) | metal/felt on floor | 0.25 | 9.4 (but low CoM) |
| **Table lamp** | 0.30×0.30×0.55 | 0.050 | 2.5 | **50** | 0.35 | felt on wood | 0.22 | 3.7 |
| **Mirror, wall, 1.0 × 0.7 m** | 1.00×0.03×0.70 | 0.021 | 12 | **571** | 0.50 | **wall-anchor check** | — | n/a |
| **Mirror, full-length leaning** | 0.60×0.05×1.70 | 0.051 | 15 | **294** | 0.50 | leaning — **special case, see below** | 0.30 | 34 |
| **Framed picture, 0.6 × 0.8 m** | 0.60×0.04×0.80 | 0.019 | 4 | **208** | 0.50 | **hook check** | — | n/a |
| **Vase, ceramic, medium** | 0.15×0.15×0.35 | 0.008 | 2.5 | **317** | 0.42 | ceramic on wood shelf | 0.38 | 2.3 |
| **Vase, glass, tall** | 0.12×0.12×0.45 | 0.006 | 1.8 | **278** | 0.40 | glass on wood | 0.28 | 3.75 |
| **Plant pot, large (soil, wet)** | Ø0.40 × 0.45 | 0.057 | 35 | **619** | 0.42 | ceramic on floor | 0.45 | 1.1 |
| **Plant pot, small** | Ø0.20 × 0.22 | 0.007 | 4 | **579** | 0.42 | | 0.45 | 1.1 |
| **Storage bin, plastic, full** | 0.60×0.40×0.35 | 0.084 | 18 | **214** | 0.45 | plastic on shelf/floor | 0.28 | 0.9 |
| **Storage bin on top of wardrobe** | 0.60×0.40×0.35 | 0.084 | 18 | **214** | 0.45 | **falls from 2.1 m** | 0.28 | 0.9 |
| **Books (as loose contents)** | per shelf 0.80×0.28×0.28 | 0.063 | 32 | **510** | — | paper on wood | 0.38 | — |
| **Trunk / chest, loaded** | 0.90×0.45×0.50 | 0.203 | 40 | **197** | 0.48 | wood on floor | 0.35 | 1.1 |

### 6.1 Density priors for the RoomPlan estimator

When RoomPlan gives a category but you have no better information, use these **effective density
priors** (kg/m³ of *bounding box volume*, not material volume):

| Class | ρ_eff prior | Range | Notes |
|---|---|---|---|
| Upholstered (sofa, armchair, bed, mattress) | 45 | 35–60 | mostly air and foam |
| Open frame (table, desk, chair, shelving-empty) | 40 | 30–70 | |
| Case goods, empty (wardrobe, dresser, cabinet) | 100 | 70–140 | particleboard 650 kg/m³ but mostly hollow |
| Case goods, loaded | 200 | 130–320 | |
| Books / dense contents fill | 510 | 400–650 | |
| White goods (appliances) | 140 | 90–250 | |
| Small appliances (microwave, kettle) | 250 | 180–350 | |
| Displays / electronics | 65 | 50–110 | thin panels in a big box |
| Ceramics / glassware | 300 | 200–450 | thin-walled hollow |
| Solid stone / concrete objects | 2400 | 2200–2700 | |
| Glass (solid, e.g. mirror plate) | 2500 | — | material density |
| Soil, potted, moist | 1400 | 1200–1600 | |
| Water | 1000 | — | for tanks, aquaria, water heaters |
| Wood, solid hardwood | 700 | 600–900 | |
| Particleboard / MDF | 680 | 600–780 | |
| Steel | 7850 | — | |

**Mass estimator:**
```
m_est = clamp( ρ_prior(category) × V_bbox ,  m_min(category) , m_max(category) )
```
Then apply a **loading multiplier** if the user says the object is full/loaded:
`× 1.0 (empty) / 2.0 (half) / 3.5 (full)` for case goods and shelving.

### 6.2 Centre-of-mass placement

```
h_cm = f_cm × H       (values in the table above; default 0.50)
```
Adjust:
- `+0.05` if the object is described as top-heavy (TV on top of a dresser, boxes on top of a
  wardrobe) — or better, **model the stacked object as a separate block on a moving base**.
- `−0.10` for weighted-base items (floor lamps, standing fans, coat racks).
- `−0.08` if the user reports "heavy items on bottom shelves."
- For an object with something on top of mass `m₂` at height `H`, the combined CoM is
  `h_cm' = (m₁ h_cm + m₂ H) / (m₁ + m₂)`, and `b` stays the same → aspect ratio worsens fast.
  A 16 kg TV on top of a 95 kg dresser (H = 0.85 m, h_cm = 0.41 m) moves the CoM to
  `(95·0.41 + 16·0.95)/111 = 0.488 m` → `h/b` goes 1.64 → 1.95. Worth flagging in the app.

### 6.3 Special case: leaning mirrors and leaning boards

A full-length mirror leaned against a wall is **not** a block — it is a two-point-supported plank
with an unstable equilibrium. It fails whenever the base slides out (`a > μ_s g` with a low
effective μ on hard floor) or the top separates from the wall. Treat as:
```
slides out and falls if:  a_floor > μ_s · g · (something ≈ 0.6 for the geometry)
```
**Always score leaning mirrors as at least High.** They are a documented injury source
(large glass area, falls at head height, common in bedrooms).

---
---

# 7. Hazard scoring

## 7.1 What FEMA E-74 actually does

FEMA E-74, *Reducing the Risks of Nonstructural Earthquake Damage — A Practical Guide* (FEMA, 2012;
prepared by ATC).
Landing page: https://www.fema.gov/emergency-managers/risk-management/earthquake/training/fema-e-74
Full text by section: https://femae74.atcouncil.org/

E-74's method, in outline:
1. **Inventory** nonstructural components by category (architectural / MEP / **furniture, fixtures
   & equipment / contents**).
2. For each, rate three consequence dimensions — **Life Safety**, **Property Loss**, **Functional
   Loss** — **qualitatively as High / Moderate / Low** (E-74 Chapter 6 gives a rating per component
   type in each item's data sheet).
3. Cross with **seismic demand** (site seismicity + height in building).
4. Recommend a specific mitigation detail (E-74 Chapter 6 gives non-engineered "prescriptive"
   details and engineered details separately).

E-74's ratings are deliberately *qualitative*. For Ledge we need a number, so below is a rubric that
(a) preserves E-74's three dimensions, (b) grounds the likelihood term in the physics of §4, and
(c) grounds the injury term in published impact-energy thresholds.

## 7.2 The Ledge rubric

```
RISK = 100 × L^0.7 × C            clipped to [0, 100]
```
where **L ∈ [0,1]** is the *likelihood of failure* and **C ∈ [0,1]** is the *consequence*. The 0.7
exponent keeps low-probability/high-consequence items (a 250 kg piano; a full water heater) from
scoring near zero — this matches how practitioners actually triage.

### 7.2.1 Likelihood L — from the physics, not from a table

Run the §4.7 solver as an ensemble (N ≥ 20 seeds) at the user-selected shaking level, on the object's
floor-amplified motion (§3). Then:

```
P_OT   = fraction of realisations reaching OVERTURNED
P_FALL = fraction with slide_net > edge_distance          (shelf / counter objects)
P_ANCH = 1 if F_demand/F_capacity > 1 else demand/capacity (wall-mounted objects)
P_SLIDE= fraction with slide_net > 0.15 m                  (walking appliances, egress blocking)

L = max(P_OT, P_FALL, P_ANCH, 0.5 · P_SLIDE)
```

If the solver is unavailable (fast path / preview), use the **screening likelihood**:

```
margin_a = a_floor / (g tan α)          # acceleration margin
margin_v = PGV_floor / (1.6 · Δv_min)   # velocity margin (k = 1.6 from §4.5.3)
L_screen = clamp( min(margin_a, margin_v)^1.5 − 0.15 , 0 , 1 )
```
Calibrate the exponent and offset against the solver on ~500 synthetic object/record pairs.

### 7.2.2 Consequence C — weighted factors

```
C = clamp( Σ w_i · f_i , 0 , 1 )      with Σ w_i = 1.00
```

| # | Factor `f_i` | Weight `w_i` | Scoring rule (0 → 1) |
|---|---|---|---|
| 1 | **Impact energy on a person** | **0.28** | `E = m·g·Δh`, where `Δh = h_cm` for overturning (CoM drop), `= z_shelf` for a falling object. Map: `f = clamp(log10(E/5) / log10(500/5), 0, 1)` → E = 5 J → 0.0; 25 J → 0.35; **50 J → 0.50** (industrial helmet test limit, EN 397 = 49 J, EN 812 = 50 J); 150 J → 0.74; ≥ 500 J → 1.0 |
| 2 | **Occupant exposure zone** | **0.22** | Is a bed / crib / sofa / desk chair / high-chair centroid within the **strike radius** = object height H (plus 0.3 m margin) of the object footprint? `1.0` if a **bed or crib** is in the strike zone (person is prone, asleep, cannot react); `0.8` sofa/armchair/desk; `0.5` a walking path/room centre; `0.15` a corner nobody occupies. Multiply by 1.0 for bedrooms, 0.85 elsewhere. |
| 3 | **Fall height above floor** | **0.14** | `f = clamp(z_top / 2.0, 0, 1)`. An object whose top is at 2 m+ scores 1.0. Head strike zone is 1.4–1.9 m — apply `×1.15` (capped at 1.0) if `z_object ∈ [1.3, 2.0]` m. |
| 4 | **Egress blockage** | **0.12** | `1.0` if the toppled footprint intersects a doorway swing or reduces a corridor below **0.815 m** (32 in — IBC 1010.1.1 clear door width) ; `0.6` if it reduces the *only* path out of a room; `0.3` if it blocks a secondary path; `0` otherwise. Compute the toppled footprint as a rectangle of depth `H` extending from the tipping edge. |
| 5 | **Glass / breakage / laceration** | **0.10** | `1.0` unlaminated glass ≥ 0.5 m² at ≥ 1.0 m height (mirrors, glass cabinet doors, aquaria); `0.7` glass 0.1–0.5 m²; `0.4` ceramic/porcelain; `0.15` framed picture with glass; `0` non-brittle. |
| 6 | **Mass** (crush/pin risk independent of energy) | **0.08** | `f = clamp(log10(m/5) / log10(250/5), 0, 1)` → 5 kg → 0; 25 kg → 0.41; 75 kg → 0.69; ≥ 250 kg → 1.0 |
| 7 | **Secondary hazard** | **0.06** | `1.0` gas appliance or gas-fired water heater (**rupture of the flexible connector → fire**, historically the single largest post-earthquake loss driver — 1994 Northridge: >50 % of post-quake residential fires from water heaters); `0.9` fuel/chemical container; `0.7` live electrical (lamp, heater); `0.6` water (aquarium, water heater — flood); `0` inert. |

**Modifiers applied after the weighted sum:**

| Modifier | Effect |
|---|---|
| Object is **already anchored** (user marks it) | `L ← L × 0.10` (anchorage reduces but does not eliminate risk; ASCE anchorage is designed for ~R_p ductility) |
| Object is on **castors, unlocked** | `L ← min(1.0, L × 1.6)` and factor 4 (egress) `× 1.5` |
| Room is a **bedroom** and occupied at night | `C ← min(1.0, C × 1.10)` |
| Object is a **means-of-egress obstruction only** with tiny mass (< 3 kg) | `C ← C × 0.6` |
| **Child-occupied room** (crib, toddler bed detected) | `C ← min(1.0, C × 1.20)` — anthropometry: shorter, less able to react; CPSC furniture-tipover fatalities are overwhelmingly children |

### 7.2.3 Bands

| Score | Band | Colour | Meaning / action |
|---|---|---|---|
| **0 – 24** | **Low** | green | No action needed. Note it and move on. |
| **25 – 49** | **Moderate** | yellow | Cheap mitigation recommended (putty, latches, rearrangement). |
| **50 – 74** | **High** | orange | Anchor it. This object is likely to fail and likely to hurt someone or block egress. |
| **75 – 100** | **Severe** | red | Anchor it before you sleep in this room again. Life-safety item. |

### 7.2.4 Worked examples (assume MMI VIII floor motion, PFA = 0.55 g, PGV = 45 cm/s, bedroom)

**(a) Tall loaded bookcase (140 kg, 0.80×0.30×1.90, b=0.15, h_cm=0.99) next to a bed.**
- `tan α = 0.152` → `a_rock = 0.152 g`. `margin_a = 0.55/0.152 = 3.6`.
- `Δv_min = 1.155 × 0.15 × √(9.81/0.99) = 0.545 m/s`... using exact formula, `α = 8.6°`,
  `Δv_min = (1/cos α)√(8·9.81·1.0011·(1−cos α)/3) = 0.176 m/s` → `margin_v = 0.45/(1.6·0.176) = 1.60`.
- `L_screen = min(3.6, 1.60)^1.5 − 0.15 = 2.02 − 0.15` → clipped to **1.0**.
- C: E = 140·9.81·0.99 = **1360 J** → f₁ = 1.0 (×0.28 = 0.280); bed in strike zone f₂ = 1.0 (0.220);
  z_top = 1.9 → f₃ = 0.95 (0.133); blocks the bedroom door f₄ = 1.0 (0.120); no glass f₅ = 0 (0);
  m=140 → f₆ = 0.85 (0.068); inert f₇ = 0 (0). **C = 0.821**, ×1.10 bedroom = 0.903.
- **RISK = 100 × 1.0^0.7 × 0.903 = 90 → SEVERE.** ✅ correct — this is the archetypal killer.

**(b) 55" TV (16 kg) on a low credenza, 0.6 m off the floor, living room, sofa 2 m away.**
- Block: b = 0.125, h_cm = 0.43, tan α = 0.29 → `a_rock = 0.29 g`, `margin_a = 1.90`.
- `Δv_min ≈ 0.286 m/s` → `margin_v = 0.45/(1.6·0.286) = 0.98`.
- `L_screen = min(1.90, 0.98)^1.5 − 0.15 = 0.970 − 0.15 = 0.82`.
- C: falls 0.6+0.43 = 1.03 m → E = 16·9.81·1.03 = **162 J** → f₁ = 0.75 (0.210);
  sofa at 2 m > strike radius 0.8 m → f₂ = 0.5×0.85 = 0.425 (0.094);
  z_top = 1.4 → f₃ = 0.70×1.15 = 0.805 (0.113); no egress block f₄ = 0;
  glass panel 0.85 m² but laminated-ish → f₅ = 0.7 (0.070); m = 16 → f₆ = 0.30 (0.024);
  live electrical f₇ = 0.7 (0.042). **C = 0.553**.
- **RISK = 100 × 0.82^0.7 × 0.553 = 47 → MODERATE (top of band).** Reasonable.

**(c) Unstrapped 50-gal water heater (250 kg full) in a garage.**
- b = 0.28, h_cm = 0.75, tan α = 0.373 → `a_rock = 0.373 g`, `margin_a = 1.47`.
- `Δv_min = 0.480 m/s` → `margin_v = 0.45/(1.6·0.480) = 0.586`.
- `L_screen = 0.586^1.5 − 0.15 = 0.449 − 0.15 = 0.30`.
- C: E = 250·9.81·0.75 = **1839 J** → f₁ = 1.0 (0.280); nobody there f₂ = 0.15×0.85 = 0.128 (0.028);
  z_top 1.5 → f₃ = 0.75 (0.105); blocks garage egress f₄ = 0.6 (0.072); no glass 0;
  m = 250 → f₆ = 1.0 (0.080); **gas + water f₇ = 1.0 (0.060)**. **C = 0.625**.
- **RISK = 100 × 0.30^0.7 × 0.625 = 27 → MODERATE.**
  ⚠️ **Override rule:** a gas water heater without straps must be forced to **High minimum** —
  California Health & Safety Code §19211 legally *requires* strapping, and the fire consequence is
  not captured by an in-room injury model. Add a hard floor: `score = max(score, 55)` for
  unstrapped water heaters and unstrapped gas ranges.

### 7.2.5 Calibration and honesty

- Publish the rubric weights in-app. Users should be able to see *why* something scored 90.
- Report **band**, not a false-precision number, as the headline. Show the number as secondary.
- State the residual uncertainty: μ is ±25 %, mass is ±30 %, `Δv_min` uncertainty ~±20 %,
  and the overturning boundary is genuinely non-monotonic (§4.5.4). A "Low" is not a guarantee.

## 7.3 FEMA E-74 mitigations by object type

Straight from FEMA E-74 Chapter 6 (Furniture, Fixtures, Equipment and Contents) plus the companion
FEMA 528 / *Earthquake Home Hazard Hunt* material. Give these as the app's advice.

| Object | Primary mitigation | Detail / spec | E-74 reference |
|---|---|---|---|
| **Tall bookcase / shelving unit** | Anchor top to wall studs | 2 × steel **L-brackets** or angle clips, 1/4" × 2.5" lag screws into studs at 400 mm (16") o.c.; or **flexible nylon furniture straps** (top corners). Add **shelf lips / restraining bars / bungee cords** to keep contents in. Load heavy items on bottom shelves. | §6.4.1 |
| **Wardrobe / armoire / china hutch** | Anchor to studs, top two corners | Same brackets; add **positive-latch catches** on doors so contents don't spill | §6.4.1, §6.4.3 |
| **Dresser / chest of drawers** | **Anti-tip kit** (strap or bracket) to studs | Required by ASTM F2057 for clothing storage units; drawer stops/latches | §6.4.1 |
| **Freestanding range / stove** | **Anti-tip bracket** at rear foot | Required by ANSI Z21.1 / UL 858. Plus **flexible gas connector** (CSST or corrugated) — never rigid pipe | §6.5 |
| **Refrigerator** | **Appliance strap** around body to studs; lock castors | Two straps, top and bottom third | §6.4.2 |
| **Water heater** | **Two straps** (upper and lower third), plus flexible connectors | **24-gauge × 3/4" plumber's tape, ≥ 2 wraps, or a proprietary EQ strapping kit**, anchored with 1/4"×3" lags into studs; keep ≥ 100 mm from controls; **flexible water & gas connectors mandatory**. Legally required in CA (H&SC §19211) and by IRC P2801.8 in seismic D. | §6.5.1 |
| **Washer / dryer** | Strap to wall or floor; lock castors | Nylon strap + lag anchors | §6.4.2 |
| **TV, on furniture** | **Strap or VESA-to-furniture tether**; better: wall-mount | Two nylon straps rated ≥ 2× TV weight, screwed to VESA holes and into the furniture back or wall stud | §6.4.5 |
| **TV, wall-mounted** | Full-motion mounts need **lag screws into studs**, not drywall anchors | Verify mount rating ≥ 4× TV weight; add a safety tether | §6.4.5 |
| **Computers / monitors / A-V** | Velcro or nylon strap to desk; **cable slack** so equipment can move without tearing connections | | §6.4.6 |
| **Shelf contents (vases, ceramics, electronics)** | **Museum putty / museum wax / quake gel** under the base; shelf lips; closed-front cabinets | Putty holds objects up to ~4–5 kg at 1–2 g. Rated for the small stuff only. | §6.4.7 |
| **Kitchen/bath cabinet doors** | **Positive latches** (child-safety push latch, magnetic touch latch, or barrel bolt) | Ordinary magnetic catches release under shaking | §6.4.3 |
| **Upper cabinets** | Anchor cabinet back to studs (screws, not nails) | | §6.4.1 |
| **Mirrors, framed art** | **Closed hooks** or **two-point** mounting with wire + screw eyes into studs; **security/earthquake hangers**; safety film on large mirrors | Never a single open hook | §6.4.4 |
| **Leaning full-length mirror** | Anchor to wall or remove from bedroom | | §6.4.4 |
| **Aquarium** | Strap tank + stand to studs; move away from beds and electronics | | §6.4 |
| **Piano / heavy castored furniture** | **Lock or remove castors**; install cups/chocks; strap to wall | | §6.4 |
| **Floor lamps, tall plants** | Relocate away from beds/paths; weighted base; tether to a wall | | §6.4 |
| **Hanging light fixtures / chandeliers** | Safety cable to structure above; closed hooks | | §6.3 |
| **Suspended ceilings** | Compression posts + splay wires (out of scope for residential) | | §6.3.1 |
| **Anything above a bed** | **Move it.** No shelf, picture, mirror, or TV above a bed or crib. | This is the single highest-value piece of advice E-74 and every state hazard-hunt guide gives. | §6.4 |

### 7.3.1 Anchorage design force (if you want to size the hardware)

Use ASCE 7-16 Eq. 13.3-1 with `a_p = 1.0`, `R_p = 1.5` (non-ductile anchor into wood), `I_p = 1.0`:

```
F_p = 0.4 · 1.0 · S_DS · W_p · (1 + 2z/h) / 1.5
```
S_DS = 1.0, ground floor (`z/h = 0`): `F_p = 0.267 W_p`. Second floor of a 2-storey
(`z/h = 0.5`): `F_p = 0.533 W_p`. Bound by `F_p ≥ 0.3 S_DS I_p W_p = 0.30 W_p`.

So a **140 kg loaded bookcase on the second floor** needs an anchorage capable of
`0.533 × 140 × 9.81 = 732 N` in tension/shear, split over 2 brackets = **366 N each**. A single
1/4" × 2.5" lag screw into a stud has ~2.7 kN withdrawal capacity — comfortably adequate.
A **drywall toggle** (0.2–0.35 kN) is **not**. Say so in the app.

---
---

# 8. Implementation checklist

1. `gmice.ts` — Worden 2012 forward/inverse (§1.3) + Wald 1999 as a cross-check. Unit tests at the
   MMI 5 / 8 checkpoints in §1.3.
2. `gmpe.ts` — Joyner–Boore 1981 (§1.5) + NEHRP site factors.
3. `synth.ts` — Clough–Penzien PSD + Jennings envelope + iFFT realisation + Butterworth + PGA
   scaling (§2.2). Seeded and reproducible.
4. `floor.ts` — `(1 + 2z/h)` and ASCE 7-22 `H_f`; `T_a = C_t h^x` (§3).
5. `block.ts` — the Ishiyama state machine + Housner ODE with event-detected impacts (§4.7).
   **This is the ground truth.** Ship the §4.9 test suite with it.
6. `materials.ts` — friction table (§5) with lognormal sampling.
7. `objects.ts` — mass/density/CoM priors (§6), plus the RoomPlan category → prior mapping.
8. `risk.ts` — the rubric (§7.2) with the weights exposed, plus the override rules.
9. `advice.ts` — E-74 mitigation strings (§7.3), keyed by object category.

## 8.1 Complete reference list

- Housner, G.W. (1963). *The behavior of inverted pendulum structures during earthquakes.* BSSA 53(2), 403–417.
- Ishiyama, Y. (1982). *Motions of rigid bodies and criteria for overturning by earthquake excitations.* EESD 10(5), 635–650. doi:10.1002/eqe.4290100502
- Yim, C.-S., Chopra, A.K., Penzien, J. (1980). *Rocking response of rigid blocks to earthquakes.* EESD 8(6), 565–587.
- Aslam, M., Godden, W.G., Scalise, D.T. (1980). *Earthquake rocking response of rigid blocks.* ASCE J. Struct. Div. 106(ST2), 377–392.
- Makris, N. & Roussos, Y. (2000). *Rocking response of rigid blocks under near-source ground motions.* Géotechnique 50(3), 243–262.
- Zhang, J. & Makris, N. (2001). *Rocking response of free-standing blocks under cycloidal pulses.* ASCE J. Eng. Mech. 127(5), 473–482.
- Makris, N. & Konstantinidis, D. (2003). *The rocking spectrum and the limitations of practical design methodologies.* EESD 32(2), 265–289.
- Charalampakis, A.E. et al. (2022). *New insights on rocking of rigid blocks: analytical solutions and exact energy-based overturning criteria.* EESD 51(8). doi:10.1002/eqe.3649
- Newmark, N.M. (1965). *Effects of earthquakes on dams and embankments.* Géotechnique 15(2), 139–160.
- Shao, Y. & Tung, C.C. (1999). *Seismic response of unanchored bodies.* Earthquake Spectra 15(3).
- Chaudhuri, S.R. & Hutchinson, T.C. (2005). *Characterizing frictional behavior for use in predicting the seismic response of unattached equipment.* SDEE 25(7–10), 591–604.
- Lopez Garcia, D. & Soong, T.T. (2003). *Sliding fragility of block-type non-structural components.* EESD 32(1), 111–145.
- Wald, D.J. et al. (1999). *Relationships between PGA, PGV and MMI in California.* Earthquake Spectra 15(3), 557–564.
- Worden, C.B. et al. (2012). *Probabilistic relationships between ground-motion parameters and MMI in California.* BSSA 102(1), 204–221. doi:10.1785/0120110156
- Joyner, W.B. & Boore, D.M. (1981). *Peak horizontal acceleration and velocity from strong-motion records…* BSSA 71(6), 2011–2038.
- Boore, D.M., Stewart, J.P., Seyhan, E., Atkinson, G.M. (2014). *NGA-West2 equations for predicting PGA, PGV and 5%-damped PSA.* Earthquake Spectra 30(3), 1057–1085.
- Jennings, P.C., Housner, G.W., Tsai, N.C. (1968). *Simulated earthquake motions.* EERL, Caltech.
- Clough, R.W. & Penzien, J. *Dynamics of Structures*, 2nd ed., McGraw-Hill.
- Der Kiureghian, A. & Neuenhofer, A. (1992). *Response spectrum method for multi-support seismic excitations.* EESD 21(8), 713–740.
- Shinozuka, M. & Deodatis, G. (1991). *Simulation of stochastic processes by spectral representation.* Appl. Mech. Rev. 44(4), 191–204.
- Mavroeidis, G.P. & Papageorgiou, A.S. (2003). *A mathematical representation of near-fault ground motions.* BSSA 93(3), 1099–1131.
- Bommer, J.J., Stafford, P.J., Alarcón, J.E. (2009). *Empirical equations for the prediction of the significant, bracketed and RMS duration of strong ground motion.* BSSA 99(6), 3217–3233.
- Kempton, J.J. & Stewart, J.P. (2006). *Prediction equations for significant duration…* Earthquake Spectra 22(4), 985–1013.
- FEMA E-74 (2012). *Reducing the Risks of Nonstructural Earthquake Damage — A Practical Guide.* FEMA/ATC. https://www.fema.gov/emergency-managers/risk-management/earthquake/training/fema-e-74
- ASCE/SEI 7-16 and 7-22, *Minimum Design Loads and Associated Criteria for Buildings and Other Structures*, Chapter 13 (Seismic Design Requirements for Nonstructural Components) and §12.8.2.1.
- USGS ShakeMap Technical Manual. https://ghsc.code-pages.usgs.gov/esi/shakemap/manual4_0/
- USGS shakelib GMICE source. https://github.com/usgs/shakemap/blob/main/shakelib/gmice/wgrw12.py
