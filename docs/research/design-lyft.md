# Lyft — Visual Design Language Spec

**Researched:** 2026-08-01
**Primary sources (measured, not guessed):**

| Source | What it gave |
|---|---|
| `https://cdn.lyft.com/coreui/base.css` (Lyft **Core UI** token stylesheet, live) | Full color token set (light + dark), elevation ramp, complete type ramp |
| `https://cdn.lyft.com/static/coreui/RebelSansText-VF.woff2` / `RebelSansDisplay-VF.woff2` | Typeface identity + real font metrics (inspected with fontTools) |
| `https://cdn.lyft.com/lyftcomfe/_next/static/chunks/pages/_app-*.js` | Motion tokens (durations + easing curves), verbatim |
| design.lyft.com, Koto case study, Brand New, brand guideline PDFs | Rebrand context, naming, rationale |

**Provenance legend used throughout:**
- ✅ **TOKEN** — pulled verbatim from Lyft's shipped Core UI stylesheet/JS. Trust these exactly.
- 🟡 **OBSERVED** — measured/derived from the shipped iOS app, App Store screenshots and Mobbin captures. Accurate to ±2pt.
- ⚪ **INFERRED** — reconstructed to be consistent with the tokens. Use as a sane default, not gospel.

Design system name: **LPL (Lyft Product Language)**, whose current code-level implementation ships under the namespace **Core UI** (`--core-ui-*`). ~98% adoption across Lyft's rider, driver and internal apps; iOS / Android / Web parity.

---

## 1. Color

### 1.1 The single most important correction

The famous **Lyft Pink `#FF00BF`** is a *brand* color, not a UI color. It exists in the token set exactly once, as `--core-ui-color-lyftPink` ✅, and it is identical in light and dark mode. It fails 4.5:1 contrast as a button background with white text, and Lyft's own design-system writing (Linzi Berry, *Color within Constraints*) calls this out explicitly.

In actual product UI:

| Role | Light | Dark | Token ✅ |
|---|---|---|---|
| Interactive surface (primary button fill) | `#820076` | `#F0A0FF` | `surface-interactive` |
| Interactive text / link | `#AC2A9E` | `#E792F6` | `text-interactive` |
| Interactive icon | `#AC2A9E` | `#E792F6` | `icon-interactive` |
| Interactive stroke | `#820076` | `#F0A0FF` | `stroke-interactive` |
| Selected surface | `#820076` | `#F0A0FF` | `surface-selected` |
| **Highlight** (badges, "Lyft-ness" accents) | `#CF0090` | `#FF8DD4` | `*-highlight` |
| Brand-only neon pink | `#FF00BF` | `#FF00BF` | `lyftPink` |

So: **magenta-purple `#820076` does the work; `#FF00BF` does the marketing.** Getting this right is the difference between "looks like Lyft" and "looks like a Lyft knock-off."

### 1.2 Brand core ✅ TOKEN

| Name | Hex | Notes |
|---|---|---|
| Lyft Pink | `#FF00BF` | PMS 813 Neon U/C. Logo, hero moments, brand marks only. |
| Black Cherry / Midnight | `#1D0C17` | The true "black". Warm, plum-tinted. Never use `#000`. |
| Off-white | `#F1F0EC` | Warm paper. Secondary background. |
| Brand Orange | `#FF5312` | 2025 rebrand secondary. |
| Brand Lime | `#C1D58B` | 2025 rebrand secondary. |
| Brand Interactive | `#820076` | Product primary action. |
| Always Black / Always White | `#000` / `#FFF` | Mode-invariant. |

Rebrand pastel + vibrant sets ✅ (used for illustration blocks, category tiles, mode chips):

```
pastel:  pink #FFDBF0  purple #F6DDFE  indigo #E7E2FF  blue #D9E6FF
         green #C5EED2  yellow #FFE1B0  orange #FFDFC4  red #FFDDE2  gray #E7E5E5
vibrant: red #FF5D66  orange #FB8C0E  yellow #F7B201  green #6EC590
         blue #6C9FFA  indigo #5725CF  purple #A092FD  gray #746A6E
```

Brand gradient ✅: `lyft-pink-gradient` runs `#D7F8F3` (teal5) → `#F2EFFF` (indigo5).

### 1.3 Grey ramp ✅ TOKEN — the signature

Lyft's greys are **warm and plum-tinted**, biased toward Black Cherry. This is the quietest but most identity-defining part of the palette. Never substitute neutral/blue greys.

| Step | Light | Dark |
|---|---|---|
| gray0 | `#FFFFFF` | `#100F0F` |
| gray5 | `#F6F5F5` | `#1E181B` |
| gray8 | `#F1F0F0` | `#2C2528` |
| gray10 | `#E7E5E5` | `#4C4347` |
| gray15 | `#DAD8D8` | `#6B6164` |
| gray20 | `#CFCBCC` | `#857A7F` |
| gray30 | `#B9B2B4` | `#968C90` |
| gray40 | `#A1989B` | `#9F979A` |
| gray50 | `#91888B` | `#AAA6A8` |
| gray60 | `#746A6E` | `#BAB5B7` |
| gray70 | `#594E53` | `#C6C2C3` |
| gray80 | `#473A40` | `#D4D1D2` |
| gray90 | `#31222A` | `#E2E0E1` |
| gray100 | `#1D0C17` | `#EFEDEE` |

Note the ramp **inverts** in dark mode (0 = surface, 100 = text, in both modes). Dark-mode "white" is `#EFEDEE`, dark-mode "black" is `#100F0F`. Ramps are numbered on 10s (plus 5/8/15 half-steps) so new tints can be inserted later — a deliberate Lyft convention.

### 1.4 Pink ramp ✅ TOKEN

| Step | Light | Dark |
|---|---|---|
| pink0 | `#FFF2FA` | `#3B0024` |
| pink5 | `#FFEBF7` | `#58003A` |
| pink10 | `#FFDBF0` | `#87085E` |
| pink15 | `#FFCAEA` | `#B42482` |
| pink20 | `#FFABDE` | `#D938A3` |
| pink30 | `#FF7FCF` | `#EB4BB5` |
| pink40 | `#F759BD` | `#F75DC1` |
| pink50 | `#EB2CAB` | `#FE78CD` |
| pink60 | `#CF0090` | `#FF8DD4` |
| pink70/80 | `#9E006D` | `#FFA2DE` |
| pink90 | `#6F004A` | `#FFBDE8` |
| pink100 | `#46002B` | `#FFCEEE` |

Purple ramp (the actual interactive ramp) ✅: `0 #FBF3FF · 5 #FAECFE · 10 #F6DDFE · 15 #F1CDFB · 20 #ECB1F7 · 30 #E589F0 · 40 #E264E7 · 50 #D145CD · 60 #AC2A9E · 70/80 #820076 · 90 #6A0061 · 100 #42003B`

### 1.5 Full hue set ✅ TOKEN (light-mode, step 40 / 60 shown; every ramp has 0,5,10,15,20,30,40,50,60,70,80,90,100)

| Ramp | 10 | 20 | 40 | 60 | 70/80 | 100 |
|---|---|---|---|---|---|---|
| red | `#FFDEDD` | `#FFAFAE` | `#FF5D66` | `#C81534` | `#9B0023` | `#4C000C` |
| rose | `#FFDDE2` | `#FFB0BF` | `#FF5B8C` | `#C60B5A` | `#9F0045` | `#48001C` |
| sunset | `#FFDED9` | `#FFAB9E` | `#FC5C4C` | `#C5261D` | `#9C0205` | `#4C0003` |
| orange | `#FFDED5` | `#FFA489` | `#FF5312` | `#C13800` | `#922800` | `#470F00` |
| amber | `#FFDFC4` | `#FFA957` | `#EB7F00` | `#AA5801` | `#803F00` | `#3F1A00` |
| yellow | `#FFE1B0` | `#FFC249` | `#DB9600` | `#976300` | `#734900` | `#382000` |
| citron | `#F3E6A0` | `#DFCE73` | `#AE9F4A` | `#7A6E24` | `#5D5212` | `#2C2601` |
| lime | `#DAEDAB` | `#C1D58B` | `#90A35E` | `#627435` | `#49581F` | `#1F2A02` |
| green | `#C8EFC7` | `#8EDD8D` | `#58AE5A` | `#2C7B30` | `#155E1F` | `#002C08` |
| mint | `#C5EED2` | `#8FDBAA` | `#54AD78` | `#197849` | `#015E36` | `#002C16` |
| teal | `#BFF0E9` | `#89D9CE` | `#4AAB9F` | `#13766C` | `#005B53` | `#002824` |
| cyan | `#CCE9FF` | `#94D2FD` | `#4CA7DD` | `#1572A1` | `#00567D` | `#00263A` |
| blue | `#D9E6FF` | `#B0CCFE` | `#6C9FFA` | `#276AD0` | `#184DA4` | `#032057` |
| indigo | `#E7E2FF` | `#CCC4FF` | `#A092FD` | `#734AF7` | `#5725CF` | `#250668` |
| purple | `#F6DDFE` | `#ECB1F7` | `#E264E7` | `#AC2A9E` | `#820076` | `#42003B` |
| pink | `#FFDBF0` | `#FFABDE` | `#F759BD` | `#CF0090` | `#9E006D` | `#46002B` |
| brown | `#E9E5DA` | `#DCC9B4` | `#B9987B` | `#84674C` | `#654B34` | `#362201` |

### 1.6 Semantic tokens ✅ TOKEN — build against these, not raw ramps

**Text**
| Token | Light | Dark |
|---|---|---|
| text-primary | `#1D0C17` | `#EFEDEE` |
| text-secondary | `#1D0C17` @ 70% (`b3`) | `#EFEDEE` @ 75% (`bf`) |
| text-tertiary | `#1D0C17` @ 60% (`99`) | `#EFEDEE` @ 65% (`a6`) |
| text-placeholder | `#1D0C17` @ 60% | `#EFEDEE` @ 65% |
| text-primary-inverse | `#FFFFFF` | `#100F0F` |
| text-interactive | `#AC2A9E` | `#E792F6` |
| text-highlight | `#CF0090` | `#FF8DD4` |
| text-positive | `#197849` | `#5ECA8F` |
| text-negative | `#C81534` | `#FF999A` |

Secondary/tertiary text are **alpha over the primary ink**, not separate greys. Replicate that — it's why Lyft text sits so cleanly on tinted cards.

**Surface / background**
| Token | Light | Dark |
|---|---|---|
| background-primary | `#FFFFFF` | `#100F0F` |
| background-secondary | `#F1F0EC` (warm off-white) | `#2B2825` |
| background-neutral | `#F1F0F0` | `#2C2528` |
| background-scrim | `#1D0C17` @ 30% (`4d`) | `#100F0F` @ 60% (`99`) |
| surface-primary | `#FFFFFF` | `#100F0F` |
| surface-secondary | `#362201` @ 7% (`12`) | `#D0BEAD` @ 14% (`24`) |
| surface-tertiary | `#362201` @ 16% (`29`) | `#D0BEAD` @ 21% (`36`) |
| surface-neutral | `#31222A` @ 7% | `#C6C2C3` @ 14% |
| surface-primary-inverse | `#473A40` | `#D4D1D2` |
| surface-interactive / selected | `#820076` | `#F0A0FF` |
| surface-positive | `#197849` | `#5ECA8F` |
| surface-negative | `#C81534` | `#FF999A` |

Note `surface-secondary` is a **brown-tinted alpha** (`#362201`), not grey. Lyft's "grey chips" are warm-transparent so they work over the map.

**Stroke**
| Token | Light | Dark |
|---|---|---|
| stroke-primary | `#1D0C17` | `#EFEDEE` |
| stroke-secondary | `#1D0C17` @ 45% (`73`) | `#EFEDEE` @ 45% |
| stroke-tertiary (hairlines/dividers) | `#362201` @ 16% (`29`) | `#D0BEAD` @ 21% (`36`) |
| stroke-interactive | `#820076` | `#F0A0FF` |
| stroke-negative | `#C81534` | `#FF999A` |

**Interaction states** ✅ (overlay colors, applied on top of the base fill)
| State | On light surfaces | On dark/saturated surfaces |
|---|---|---|
| hover | `#1D0C17` @ 6% (`0f`) | `#FFFFFF` @ 14% (`24`) |
| pressed | `#1D0C17` @ 10% (`1a`) | `#FFFFFF` @ 22% (`38`) |
| hover (deep steps 60–70) | `#1D0C17` @ 18% (`2e`) | — |
| pressed (deep steps 60–70) | `#1D0C17` @ 28% (`47`) | — |
| disabled | `#FFFFFF` @ 62% (`9e`) veil over the component | same |

Disabled is implemented as a **62% white veil**, not a grey swap — worth copying.

**Data-viz categorical** ✅ (in order): `#734AF7 · #FF5B8C · #419743 · #308DC2 · #9F0045 · #00405E` (+20 extended).

---

## 2. Typography

### 2.1 The typeface

**Rebel Sans** — custom, drawn by **NaN** (type foundry) with **Koto** (brand agency) for Lyft's 2025 rebrand. It replaced the previous custom face, *Lyft Pro* (Mostardesign/MotYFo). Shipped as two optical sizes, both variable:

| Family | File | upem | Axes | Weights | Metrics |
|---|---|---|---|---|---|
| **Rebel Sans Text** | `RebelSansText-VF.woff2` | 2048 | `wght` 400–700, `slnt` 0–10, **`GRAD` −15…+15** | Regular/Medium/Semibold/Bold (+italics, + Min/Max grade variants) | cap `0.700` em, x-height `0.543` em, asc `+1.050`, desc `−0.350`, `H` adv `0.788` em |
| **Rebel Sans Display** | `RebelSansDisplay-VF.woff2` | 4000 | `wght` 400–800 | Regular → ExtraBold | cap `0.700` em, x-height `0.544` em, asc `+0.860`, desc `−0.160`, `H` adv `0.667` em |

Character of the design:
- Cap height exactly **0.70 em** and x-height **0.544 em** in *both* opticals → x/cap ratio **0.777**, a tall, open, humanist-grotesque proportion.
- **Text is wide** (`H` = 0.788 em — wider than Inter's 0.722, wider than SF Pro Text); **Display is narrow** (`H` = 0.667 em). The rebrand's look comes from that contrast: airy body copy under tight, punchy display headlines.
- Display has a much tighter vertical box (asc 0.86 / desc 0.16 vs 1.05 / 0.35), which is why Lyft's big headlines can run at ~1.02 line-height without collision.
- `GRAD` (grade) axis on Text lets Lyft thicken strokes optically in dark mode without changing metrics. Ligatures are **disabled** in product (`font-feature-settings: "liga" 0`).

### 2.2 Free substitutes

Rebel Sans is proprietary and not licensable. Ranked substitutes:

| Slot | Best free/bundled substitute | Why | Correction needed |
|---|---|---|---|
| **Text (primary)** | **SF Pro / `.SFUI` (iOS system font)** — free, zero bundle cost | cap 0.70 em matches exactly; identical optical-size split (SF Text/SF Display mirrors Rebel Text/Display); Dynamic Type & full localization for free | Track **+0.5%** (~`+0.005em`) at ≤17pt to approximate Rebel's wider set width. Use `SF Pro Rounded` **nowhere** — Rebel is not rounded. |
| **Text (bundled open font, cross-platform)** | **Inter** (variable, OFL) | closest x-height (0.546 em) and a near-identical humanist-grotesque skeleton | Inter's caps are taller (0.727 vs 0.700) and it is narrower — set Inter at **~0.97× the pt size** vs a cap-matched Rebel spec, and add `letter-spacing: +0.008em` for body sizes. Enable `cv05`/`cv11` (single-storey-ish `l`, straight `y`) for a closer texture. |
| **Display / headlines** | **Instrument Sans** (variable, OFL) | narrow, flat-sided grotesque with the same tight vertical metrics; closest to Rebel Sans Display's proportions | `letter-spacing: −0.015em` at ≥28pt. |
| **Display alt** | **Archivo** (variable, OFL) or **Hanken Grotesk** | wider fallbacks if Instrument Sans feels too cold | Archivo needs `−0.02em` at display sizes. |
| **Avoid** | Poppins, Montserrat, Nunito, Circular clones | geometric/rounded — reads as Uber-era or generic startup, not Lyft | — |

Pragmatic recommendation for an iOS build: **SF Pro for Text roles + Instrument Sans bundled for Display roles.** You get Dynamic Type where it matters and brand character where it's visible.

### 2.3 The complete type ramp ✅ TOKEN

Verbatim from Core UI. Two columns: **compact** (phone / default) and **regular** (≥ tablet-width breakpoint).

| Token | Family | Weight | Compact size / line-height | Regular size / line-height | Use |
|---|---|---|---|---|---|
| `display-w1` | Display | 600 | **48 / 49** | 80 / 82 | Hero numerals, marketing takeovers, big price |
| `display-w2` | Display | 600 | **36 / 45** | 48 / 49 | Secondary hero |
| `headline-w1` | Text | 600 | **28 / 37** | 36 / 45 | Screen title (rare in-app) |
| `headline-w2` | Text | 600 | **24 / 30** | 26 / 32 | Sheet title, "Choose a ride" |
| `headline-w3` | Text | 600 | **20 / 26** | 22 / 28 | Section header, modal title |
| `title-w1` | Text | 500 | **17 / 24** | 18 / 25 | Primary list-row title, ride-type name |
| `title-w2` | Text | 500 | **15 / 21** | 16 / 22 | Compact row title, button label |
| `title-w3` | Text | 500 | **13 / 18** | 14 / 20 | Dense row title, tab label |
| `subtitle-w1` | Text | 400 | **17 / 24** | 18 / 25 | Row subtitle |
| `subtitle-w2` | Text | 400 | **15 / 21** | 16 / 22 | Row subtitle, ETA line |
| `subtitle-w3` | Text | 400 | **13 / 18** | 14 / 20 | Metadata, "3 min away" |
| `body-w1` | Text | 400 | **17 / 24** | 18 / 25 | Paragraph copy |
| `body-w2` ⚪ | Text | 400 | 15 / 21 | 16 / 22 | (pattern-completed; not in the web bundle) |
| `body-w3` | Text | 400 | **13 / 18** | 14 / 20 | Fine print |
| `label-w1` | Text | 400 | **15 / 21** | — | Form label |
| `label-w1-heavy` | Text | 500 | **15 / 21** | — | Emphasized label |
| `label-w2` | Text | 400 | **13 / 18** | — | Small label |
| `label-w2-heavy` | Text | 500 | **13 / 18** | — | Small emphasized label |
| `value-w1` / `-heavy` | Text | 400 / 500 | **15 / 21** | — | Right-aligned value (price) |
| `value-w2` / `-heavy` | Text | 400 / 500 | **13 / 18** | — | Small value |
| `code-w1` | Courier | 400 | **15 / 21** | — | Codes / receipts |

**Structural rules to internalize:**
1. Only **four weights** in product: 400 (subtitle/body/label/value), 500 (title/label-heavy), 600 (headline/display), 700 (brand only). There is no 300 and effectively no 800 in UI.
2. There are only **three sizes** in the workhorse range: **17, 15, 13**. Everything above is headline/display. This is the ramp's whole discipline.
3. `title` and `subtitle` at the same `wN` are **the same size** and differ only by weight (500 vs 400). That's how Lyft rows get hierarchy without size noise.
4. Line-heights are ~1.40× at text sizes, ~1.30× at headline, ~1.02–1.25× at display.
5. Letter-spacing is **0 everywhere** in the shipped tokens. No tracked-out caps, no uppercase micro-labels. If you substitute a font, tracking corrections above are yours to add — the design itself has none.

---

## 3. Spacing

Not exposed as tokens in the public bundle. The following is 🟡 **OBSERVED** from the app and consistent with everything measured.

**Base unit: 4pt. Primary rhythm: 8pt.**

| Token ⚪ | pt | Use |
|---|---|---|
| `space-0` | 0 | — |
| `space-1` | 2 | icon nudges, badge insets |
| `space-2` | 4 | title↔subtitle gap inside a row |
| `space-3` | 8 | icon↔label, chip inner gap |
| `space-4` | 12 | card inner padding (compact), row vertical padding |
| `space-5` | **16** | **default screen gutter, card padding, list-row leading inset** |
| `space-6` | 20 | sheet horizontal padding on large sheets |
| `space-7` | **24** | section spacing, sheet top padding below grabber |
| `space-8` | 32 | major section break |
| `space-9` | 40 | empty-state / above-CTA breathing room |
| `space-10` | 48 | hero blocks |
| `space-11` | 64 | marketing sections |

Layout constants 🟡:
- **Screen gutter: 16pt** left/right (24pt on marketing/onboarding screens).
- **List-row content inset: 16pt leading, 16pt trailing.** Divider inset: 16pt leading, 0 trailing (or full-bleed with no divider at all — Lyft prefers whitespace + tinted cards over rules).
- **Vertical gap between stacked cards in the ride list: 8pt** (or 0 with internal dividers, depending on surface treatment).
- Safe-area bottom + **16pt** below the primary CTA.

---

## 4. Corner radii

🟡 OBSERVED. Post-2025-rebrand Lyft is markedly rounder than pre-2024.

| Token ⚪ | pt | Applied to |
|---|---|---|
| `radius-xs` | 4 | tags, tiny badges, progress bar caps |
| `radius-sm` | 8 | inline images, small thumbnails, inputs (compact) |
| `radius-md` | **12** | cards, ride-option rows, map overlay chips |
| `radius-lg` | **16** | large cards, promo tiles, input fields |
| `radius-xl` | **20–24** | **bottom sheet top corners (24)**, modal (20) |
| `radius-2xl` | 28–32 | full-screen cards, illustration containers |
| `radius-full` | 999 | **all buttons, all chips, avatars, FAB/map buttons, toggles** |

**The single most identifying rule: primary and secondary buttons are full pills (`radius = height/2`), not rounded rectangles.** Same for segmented selectors, filter chips, and the circular map controls. Cards are 12–16pt; sheets are 24pt top-only.

---

## 5. Elevation & shadows ✅ TOKEN

Verbatim from Core UI. Two-layer shadows: a 1px ambient hairline plus a directional key shadow.

**Light mode**
| Level | box-shadow |
|---|---|
| 1 | `0 0 1px 0 rgba(0,0,0,.12), 0 1px 1px 1px rgba(0,0,0,.08)` |
| 2 | `0 0 1px 0 rgba(0,0,0,.12), 0 2px 3px 0 rgba(0,0,0,.16)` |
| 3 | `0 0 1px 0 rgba(0,0,0,.12), 0 2px 4px 0 rgba(0,0,0,.16)` |
| 4 | `0 0 1px 0 rgba(0,0,0,.12), 0 3px 6px 0 rgba(0,0,0,.16)` |
| 5 | `0 0 1px 0 rgba(0,0,0,.12), 0 4px 8px 0 rgba(0,0,0,.16)` |
| 6 | `0 0 1px 0 rgba(0,0,0,.12), 0 6px 10px 0 rgba(0,0,0,.16)` |
| 7 | `0 0 1px 0 rgba(0,0,0,.12), 0 12px 14px 0 rgba(0,0,0,.16)` |
| 8 | `0 6px 18px 0 rgba(0,0,0,.12), 0 14px 20px 0 rgba(0,0,0,.16)` |
| **panel** | `0 0 1px 0 rgba(0,0,0,.12), 0 0 14px 0 rgba(0,0,0,.16)` — **omnidirectional; this is the bottom-sheet shadow** |

**Dark mode** — same geometry, alpha raised to `.56` ambient / `.48` key (`0 0 1px 0 rgba(0,0,0,.56), 0 Npx Mpx 0 rgba(0,0,0,.48)`), **plus** an additive white overlay on the surface itself so raised things read lighter:

| Level | Dark surface overlay (over `#100F0F`) |
|---|---|
| 1 | `#EFEDEE` @ 5% |
| 2 | @ 7.1% |
| 3 | @ 7.8% |
| 4 | @ 9.0% |
| 5 | @ 11.0% |
| 6 | @ 12.2% |
| 7 | @ 14.1% |
| 8 / panel | @ 15.0% |

**Mapping (🟡):** L1 dividers-as-cards · L2 list cards · L3 chips over map · L4 map floating buttons · L5 sticky CTA bar · L6 toasts · L7 dialogs · L8 full modal · **panel = bottom sheet**.

---

## 6. Component anatomy

All heights/insets 🟡 OBSERVED, colors and type ✅ TOKEN.

### 6.1 Buttons

Shape: **pill, `cornerRadius = height / 2`.** No shadow on in-flow buttons; L5 only on a sticky bottom bar container.

| Variant | Height | H padding | Fill | Label | Border |
|---|---|---|---|---|---|
| **Primary, large** (the "Confirm" CTA) | **56** | 24 (full-width in practice) | `#820076` L / `#F0A0FF` D | `title-w1` 17/24 **500**, `#FFF` L / `#100F0F` D | none |
| Primary, medium | **48** | 20 | same | `title-w2` 15/21 500 | none |
| Primary, small | **36** | 16 | same | `title-w3` 13/18 500 | none |
| **Inverse/neutral primary** (used on map, and as the classic dark Lyft CTA) | 56 | 24 | `#1D0C17` L / `#EFEDEE` D | `#FFF` / `#100F0F` | none |
| **Secondary (outline)** | 56 / 48 | 24 / 20 | transparent | `#820076` / `#F0A0FF` | **1.5pt** `stroke-interactive` |
| **Tertiary / text** | 44 | 12 | transparent | `text-interactive` `#AC2A9E` | none |
| **Neutral fill** | 48 | 20 | `surface-secondary` (`#362201` @7%) | `text-primary` | none |
| **Destructive** | 56 | 24 | `#C81534` | `#FFF` | none |
| **Icon-only, circular** (map controls) | **48 × 48** | — | `#FFF` L / `#100F0F` D, elevation L4 | icon 24pt `icon-primary` | none |

States: hover = overlay `#1D0C17` @ 6% (light surfaces) / `#FFF` @ 14% (saturated fills); pressed = 10% / 22%; disabled = 62% white veil over the whole button; **pressed also scales to 0.97 over 100ms (`durations.quick`)** with the `change` curve 🟡.
Minimum tap target 44 × 44.

### 6.2 Cards

- Radius **12–16**, fill `surface-primary` (`#FFF` / `#100F0F`), elevation **L2**, or — very Lyft — **no shadow and a `surface-secondary` tinted fill** (`#362201` @ 7%) when the card sits on white.
- Inner padding **16** all round; **12** for dense variants.
- Card title `title-w1` 17/500, body `subtitle-w2` 15/400 `text-secondary`, gap **4** between them.
- Selected state: **1.5pt** `stroke-primary` (`#1D0C17`) border — Lyft selects with **ink, not color**, on ride cards. Reserve `stroke-interactive` for form controls.

### 6.3 List rows

| Property | Value |
|---|---|
| Height | **56** single-line · **72** two-line · **88** with a 56pt thumbnail |
| Horizontal inset | 16 leading / 16 trailing |
| Leading icon | 24 × 24, `icon-primary`, **16** gap to text |
| Leading avatar/thumb | 40 (rows) or 56 (rich rows), radius `full` / 12 |
| Title | `title-w1` 17/24/500 `text-primary` |
| Subtitle | `subtitle-w3` 13/18/400 `text-tertiary` (`#1D0C17` @ 60%) |
| Title↔subtitle gap | 2–4 |
| Trailing value | `value-w1-heavy` 15/21/500, right aligned |
| Chevron | 16 × 16, `icon-tertiary` |
| Divider | 1px `stroke-tertiary` `#362201` @ 16%, inset 16 leading — or omitted |
| Pressed | full-row `#1D0C17` @ 10% wash |

### 6.4 Bottom sheet — the iconic component

This is the app's central object. Lyft's own design-system writing notes they chose **platform parity over cross-platform parity** for sheets: it should feel native, not identical.

**Container**
- Width: full bleed, edge to edge.
- Top corners **24pt**, bottom corners **0**.
- Fill `surface-primary` (`#FFF` / `#100F0F`).
- Shadow: the `panel` elevation — `0 0 1px 0 rgba(0,0,0,.12), 0 0 14px 0 rgba(0,0,0,.16)`. **Omnidirectional glow, not a drop shadow.** This is a specific, copyable detail: the sheet appears to float off the map in all directions rather than casting downward.
- Behind it, when expanded to full: scrim `background-scrim` = `#1D0C17` @ 30% (light) / `#100F0F` @ 60% (dark), fading in over 300ms.

**Anatomy, top to bottom**
1. **Grabber** — 36 × 4pt pill, radius 2, `#1D0C17` @ 20%, centered, **8pt** from the sheet top. Some peek states omit it.
2. **Header block** — 24pt top padding below grabber, 16pt side gutters. Title `headline-w3` 20/26/600 ("Choose a ride"), optional right-aligned trailing action in `text-interactive`.
3. **Optional segmented/pill selector** — see 6.7. 16pt below header.
4. **Content region** — the scrollable body. Scroll only engages at the top detent; below that, drag moves the sheet.
5. **Footer / CTA dock** — pinned, non-scrolling. 16pt top padding, 16pt sides, 16pt + safe-area bottom. Contains the 56pt primary pill, full width. A **1px `stroke-tertiary` top hairline appears only once content scrolls under it** 🟡.

**Detents** 🟡 (fractions of screen height)
| Detent | Height | Contents |
|---|---|---|
| Collapsed / peek | ~120–180pt | Destination search bar or single-line status + CTA |
| Medium (default for ride select) | **~55–62%** | 2–3 ride options visible + CTA docked |
| Large / full | ~92% (top inset ~44pt, map still visible) | Full scroll list |

Rubber-band resistance past the max detent; velocity-based snapping between detents; drag-down from collapsed dismisses where dismissal is legal.

**The "Select your ride" list — the signature screen**
Each ride option is a 88pt row (or a 12pt-radius card in the tinted-card treatment):

```
┌──────────────────────────────────────────────────────────────┐
│  [ vehicle art ]   Lyft                          $18.42      │  ← title-w1 17/500 · value-w1-heavy 15/500
│    56×40, left     4 min away · 3:47pm arrival    (strike-   │  ← subtitle-w3 13/18/400 text-tertiary
│    16pt gutter     [Faster ▸] chip                 through   │
│                                                    original) │
└──────────────────────────────────────────────────────────────┘
```
- Vehicle illustration: ~56 × 40pt, left aligned at the 16pt gutter, **16pt** gap to the text block.
- Line 1: mode name (`title-w1`) left, **price** (`value-w1-heavy` 15/500) right, baseline-aligned.
- Line 2: ETA + arrival time, `subtitle-w3` `text-tertiary`. Optional badge chip inline: 20pt tall pill, `pastel-*` fill, `label-w2-heavy` 13/500 in the matching `*70` ink.
- Discounted price: original in `text-tertiary` with strikethrough, new price in `text-positive` `#197849`.
- **Selected row:** 1.5pt `#1D0C17` border (card treatment) or a `surface-secondary` wash (row treatment) + the row scales 1.0 → 1.01 over 200ms 🟡. Not a pink fill.
- Row separator: 1px `stroke-tertiary` inset 16 leading, or omitted between cards.
- Extra rows collapse behind a "See all rides" tertiary button.

### 6.5 Map overlays

- Map fills the screen behind the sheet; sheet occludes the bottom 40–60%.
- **Floating circular buttons**: 48 × 48, radius full, `#FFF` / `#100F0F`, elevation L4, 24pt glyph. Positioned 16pt from the leading/trailing edge and 16pt above the sheet's top edge; they **translate with the sheet** as it moves.
- **Top-left back/close**: 48pt circle, same treatment, 16pt from safe-area top.
- **Route polyline**: 5–6pt, `#1D0C17` (ink) for the active route with a 8pt `#FFF` @ 80% casing 🟡; alternates in `gray30` `#B9B2B4`.
- **Pickup pin**: circular, `#FF00BF` ring — one of the very few places raw Lyft Pink appears in-product. Dropoff pin: `#1D0C17` square-ish marker.
- **Car glyphs**: dark ink silhouettes with a small pink accent, rotated to heading, animated between GPS updates with a 300ms `change` curve.
- **ETA/status pill over map**: 32pt tall, radius full, `#FFF` fill, elevation L3, `label-w2-heavy` 13/500, 12pt H padding.
- Map style: desaturated, warm-grey base; roads `#FFFFFF`, land `#F1F0EC` (brand off-white), water `#D9E6FF` (pastel blue), parks `#DAEDAB` (lime10) 🟡 — the map is tinted to match the brand neutrals rather than using stock styling.

### 6.6 Top bars

- Height **56** (content) + safe area. No shadow at rest; **1px `stroke-tertiary` bottom hairline appears on scroll**.
- Fill `background-primary`; over the map, no bar at all — just floating 48pt circular controls.
- Title `title-w1` 17/24/500 centered (or `headline-w3` 20/600 left-aligned for large-title screens).
- Leading/trailing icons 24 × 24 in a 44pt tap target, 16pt from edge.
- Large-title variant: `headline-w1` 28/37/600, left aligned, 16pt gutter, 8pt above and 16pt below, collapsing to the 17pt centered title on scroll.

### 6.7 Segmented selector / chips

**Segmented control (pill-in-pill)**
- Track: height **40**, radius full, fill `surface-secondary` (`#362201` @ 7%), 3pt internal padding.
- Thumb: height 34, radius full, fill `#FFF` (light) / `gray10 #4C4347` (dark), elevation L1.
- Labels: `title-w3` 13/18/500. Selected `text-primary`; unselected `text-tertiary`.
- Thumb slides 250ms with the `change` curve `cubic-bezier(.45,0,.15,1)`; label colors crossfade 200ms.

**Filter / mode chips (scrolling row)**
- Height **36**, radius full, H padding 16 (12 with a leading 16pt icon), gap **8** between chips.
- Unselected: 1px `stroke-tertiary` border, transparent fill, `title-w3` 13/500 `text-primary`.
- Selected: fill `#1D0C17`, label `#FFF` (ink-selection again), or `pastel-pink #FFDBF0` fill + `#9E006D` label for the softer variant.

### 6.8 Toggles, checkboxes, radios, inputs

| Control | Spec |
|---|---|
| **Switch** | Track 51 × 31, radius full. Off `gray20 #CFCBCC`; on `surface-interactive #820076`. Thumb 27pt white circle, elevation L1, 2pt inset, travel 20pt over **200ms** with the `change` curve. |
| **Checkbox** | 24 × 24, radius **6**. Unchecked: 1.5pt `stroke-secondary`. Checked: fill `#820076`, 2pt white check, check draws over 200ms. |
| **Radio** | 24 × 24 circle, 1.5pt `stroke-secondary`; selected = 1.5pt `#820076` ring + 12pt `#820076` dot, dot scales 0→1 over 200ms `enter`. |
| **Text field** | Height **56**, radius **12**, fill `surface-secondary` or 1.5pt `stroke-tertiary` border. Label `label-w2` 13/400 `text-tertiary` floats to the top inset; value `body-w1` 17/400. Focus: border → 1.5pt `stroke-interactive` `#820076`. Error: `stroke-negative #C81534` + `label-w2` message in `text-negative`. |
| **Search field (map)** | Height 56, radius **full** (pill) when floating over the map, elevation L4, leading 24pt icon, 16pt inset. |
| **Stepper / quantity** | 40pt circular −/+ buttons, `surface-secondary` fill, value `title-w1` 17/500 between them, 16pt gaps. |

### 6.9 Badges, toasts, progress

- **Badge (count):** 20pt min height, radius full, 6pt H padding, `#CF0090` (highlight) or `#C81534` fill, `label-w2-heavy` 13/500 white.
- **Status pill:** 24pt, radius full, `pastel-*` fill + `*70` ink (e.g. `#C5EED2` on `#015E36` for "Arrived").
- **Toast:** radius 12, `surface-primary-inverse` `#473A40` fill, `#FFF` text `subtitle-w2` 15/400, elevation L6, 16pt padding, 16pt from edges, in 300ms `enter` / out 250ms `exit`.
- **Progress bar:** 4pt tall, radius 2, track `gray10 #E7E5E5`, fill `#1D0C17` or `#820076`, animates with `change` curve.
- **Skeleton loading:** `surface-secondary` blocks with a 1200ms shimmer sweeping left→right.

---

## 7. Layout patterns

### 7.1 Map + bottom sheet (the whole app)
Every core rider screen is one persistent composition: **full-bleed map (z0) → floating circular controls (z1) → scrim on expand (z2) → bottom sheet (z3)**. Screens don't push/pop; the *sheet content* swaps and the sheet *resizes*. The map re-centers and re-zooms to fit the relevant geometry as the sheet changes detent — the camera's bottom padding equals the sheet height so the route is always framed in the visible map area. Copying this one behavior gets you most of the way to "feels like Lyft."

### 7.2 The canonical flow
1. **Home** — map + collapsed sheet (~180pt): pill search field "Where to?", shortcut rows (Home/Work), recent destinations.
2. **Destination entry** — sheet expands to full, becomes a search list; map dims.
3. **Select your ride** — sheet at medium detent, `headline-w3` title, optional segmented selector, scrollable ride-option list, docked 56pt CTA showing mode + price ("Select Lyft · $18.42").
4. **Confirm** — sheet shrinks to ~35%: pickup row, payment row, promo row, each a 56pt list row with chevron; CTA "Confirm Lyft".
5. **Matching** — sheet ~25%: animated indeterminate state, driver-search copy, cancel as tertiary text.
6. **En route** — sheet ~30%: driver avatar 56pt circle + name `title-w1`, vehicle + plate `subtitle-w3`, big **ETA in `display-w2` 36/45/600**, action chip row (Contact / Share / Safety) as 36pt icon-and-label pills, then a scroll for details.
7. **Arriving / In ride** — status pill over map, progress along route, sheet at collapsed detent.
8. **Rating** — sheet expands to ~70%: 5 tap targets, tip chips (pill, 36pt, preset amounts), 56pt "Submit".

### 7.3 Progress / ETA states
- The primary status is always **one large number with a small label under it** — `display-w2` or `headline-w1` for the minutes, `subtitle-w3` `text-tertiary` for "min away". Numbers animate by rolling digits, not crossfading.
- Indeterminate waiting uses a **pulsing map halo** (expanding circle, `#FF00BF` @ 15% → 0, 1800ms loop) plus a skeleton in the sheet — never a spinner in the sheet header.
- State changes announce with a sheet content **crossfade + 8pt upward slide** (300ms `enter`), while the sheet frame resizes simultaneously.

### 7.4 Confirmation / modal
- Dialogs: radius **20**, 24pt padding, elevation L8, centered, max width 340pt. Title `headline-w3` 20/600, body `body-w2` 15/400 `text-secondary`, buttons stacked full-width 48pt with 8pt gap — **primary on top, tertiary below** (not side-by-side).
- Destructive confirmations use `#C81534` fill on the primary.

---

## 8. Motion ✅ TOKEN

Verbatim from Lyft's shipped bundle:

```js
durations: { quick: 100, short: 200, shortExit: 200, medium: 300,
             mediumExit: 250, long: 350, longExit: 300 }   // ms
curves:    { enter:  cubic-bezier(0, 0, 0.15, 1),
             exit:   cubic-bezier(0.45, 0, 1, 1),
             change: cubic-bezier(0.45, 0, 0.15, 1) }
```

**How to read this — the actual design idea:**
- **`enter` starts instantly (`0,0`) and decelerates hard into place (`0.15,1`).** Entering content has zero lead-in latency. It's a decelerate curve, close to Material's but sharper.
- **`exit` accelerates away (`0.45,0` → `1,1`)**, no settle. Things leave faster than they arrive perceptually.
- **`change` is the symmetric ease** for anything already on screen that moves or resizes — sheet detent changes, thumb slides, layout reflow.
- **Exits are shorter than enters at every scale** (medium 300 in / 250 out; long 350 in / 300 out). Deliberate asymmetry: arrivals feel considered, dismissals feel snappy.

**Applied mapping** 🟡:

| Interaction | Duration | Curve |
|---|---|---|
| Button press scale (1.0 → 0.97) | 100 `quick` | `change` |
| Button release | 200 `short` | `change` |
| Toggle / segmented thumb | 200–250 | `change` |
| Chip select, checkbox check | 200 `short` | `enter` |
| Sheet detent change (drag release snap) | **300 `medium`** | `change` |
| Sheet present from off-screen | **350 `long`** | `enter` |
| Sheet dismiss off-screen | **300 `longExit`** | `exit` |
| Scrim fade in / out | 300 / 250 | `enter` / `exit` |
| Sheet content swap (crossfade + 8pt rise) | 300 / 250 | `enter` / `exit` |
| Toast in / out | 300 / 250 | `enter` / `exit` |
| Map camera re-frame | 350–500 | `change` |
| Ride-list row expand | 300 | `change` |

**Sheet drag physics** 🟡: while the finger is down the sheet is 1:1 with the touch (no easing at all). On release, snap to the nearest detent weighted by velocity — project the gesture 250ms forward and pick the detent nearest the projected offset. Beyond the max detent, apply rubber-band resistance `d' = d × 0.55`. Never animate a drag-tracked sheet with a duration curve; only the release snap uses `change`/300ms. Reduce-motion: replace all translations with 200ms opacity crossfades and disable the map pulse.

---

## 9. What makes it feel "Lyft"

Lyft feels like Lyft because it is **warm ink on warm white with one loud pink used almost nowhere.** The whole neutral system is pulled toward Black Cherry `#1D0C17` and off-white `#F1F0EC`, so every grey is faintly plum or clay — the app never reads cold or blue the way most map apps do, and secondary text is transparency over that ink rather than a separate grey, which keeps the palette feeling like one material. On top of that warm base sit **pills**: buttons, chips, segmented thumbs, map controls and avatars are all fully rounded, while cards and the sheet stay at a soft 12–24, so the interface has a friendly, buttony silhouette without being bubbly. Type is disciplined to an unusual degree — three working sizes (17/15/13), four weights, zero letter-spacing, and hierarchy built almost entirely from 500-vs-400 at the *same* size — which lets the ride list stay dense and calm while the ETA or price gets to be enormous in the display face. Selection is expressed with **ink, not color** (a 1.5pt `#1D0C17` border on the chosen ride), reserving the magenta family for actions and the neon `#FF00BF` for the logo and the pickup pin, so the pink stays precious. And structurally, the app is one screen forever: a warm desaturated map with a single softly-glowing sheet (`panel` elevation — an omnidirectional halo, not a drop shadow) that resizes between detents at 300ms on a symmetric ease, tracking your finger 1:1, with the map camera re-framing itself around whatever the sheet leaves visible. Confident, warm, quietly rounded, one bold pink held in reserve.

---

## Appendix — copy-paste token starter (Swift)

```swift
enum LyftColor {
    // Brand
    static let lyftPink        = #colorLiteral(hex: 0xFF00BF)
    static let blackCherry     = #colorLiteral(hex: 0x1D0C17)
    static let offWhite        = #colorLiteral(hex: 0xF1F0EC)
    // Semantic — light
    static let textPrimary     = UIColor(hex: 0x1D0C17)
    static let textSecondary   = UIColor(hex: 0x1D0C17, alpha: 0.70)
    static let textTertiary    = UIColor(hex: 0x1D0C17, alpha: 0.60)
    static let textInteractive = UIColor(hex: 0xAC2A9E)
    static let textHighlight   = UIColor(hex: 0xCF0090)
    static let surfaceInteractive = UIColor(hex: 0x820076)
    static let surfacePrimary  = UIColor.white
    static let surfaceSecondary = UIColor(hex: 0x362201, alpha: 0.07)
    static let strokeTertiary  = UIColor(hex: 0x362201, alpha: 0.16)
    static let scrim           = UIColor(hex: 0x1D0C17, alpha: 0.30)
    static let positive        = UIColor(hex: 0x197849)
    static let negative        = UIColor(hex: 0xC81534)
}

enum LyftMotion {
    static let quick = 0.10, short = 0.20, medium = 0.30, long = 0.35
    static let mediumExit = 0.25, longExit = 0.30
    static let enter  = CAMediaTimingFunction(controlPoints: 0,    0, 0.15, 1)
    static let exit   = CAMediaTimingFunction(controlPoints: 0.45, 0, 1,    1)
    static let change = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.15, 1)
}

enum LyftType { // substitute: SF Pro for Text, Instrument Sans for Display
    static let displayW1  = (size: 48.0, lh: 49.0, weight: UIFont.Weight.semibold)
    static let displayW2  = (size: 36.0, lh: 45.0, weight: UIFont.Weight.semibold)
    static let headlineW2 = (size: 24.0, lh: 30.0, weight: UIFont.Weight.semibold)
    static let headlineW3 = (size: 20.0, lh: 26.0, weight: UIFont.Weight.semibold)
    static let titleW1    = (size: 17.0, lh: 24.0, weight: UIFont.Weight.medium)
    static let titleW2    = (size: 15.0, lh: 21.0, weight: UIFont.Weight.medium)
    static let titleW3    = (size: 13.0, lh: 18.0, weight: UIFont.Weight.medium)
    static let subtitleW1 = (size: 17.0, lh: 24.0, weight: UIFont.Weight.regular)
    static let subtitleW2 = (size: 15.0, lh: 21.0, weight: UIFont.Weight.regular)
    static let subtitleW3 = (size: 13.0, lh: 18.0, weight: UIFont.Weight.regular)
}
```

## Sources

- [Lyft Core UI token stylesheet (live)](https://cdn.lyft.com/coreui/base.css)
- [Rebel Sans Text VF](https://cdn.lyft.com/static/coreui/RebelSansText-VF.woff2) · [Rebel Sans Display VF](https://cdn.lyft.com/static/coreui/RebelSansDisplay-VF.woff2)
- [Re-approaching Color — Kevyn Arnott, Lyft Design+](https://design.lyft.com/re-approaching-color-9e604ba22c88)
- [Color within Constraints — Linzi Berry](https://medium.com/tap-to-dismiss/color-within-constraints-d6f777a3b72d)
- [Typography Foundations — Namika Varma-Chang, Lyft Design+](https://design.lyft.com/typography-foundations-building-with-a-learners-mindset-4ac287c78af2)
- [Building a Design System Library — Jeremy Dizon](https://design.lyft.com/building-a-design-system-library-3a1f0d09088f)
- [A system built on parity — DesignSystems.com on LPL](https://www.designsystems.com/a-system-built-on-parity-how-to-treat-all-of-your-users-equally/)
- [Lyft's Product Language — Marcos Iglesias](https://www.marcosiglesias.com/projects/lyft-lpl/)
- [Koto — Lyft 2025 rebrand](https://koto.com/projects/lyft)
- [Brand New — New Logo and Identity for Lyft by Koto](https://www.underconsideration.com/brandnew/archives/new_logo_and_identity_for_lyft_by_koto.php)
- [Fast Company — Lyft's new logo](https://www.fastcompany.com/91373576/lyft-new-logo-can-you-spot-the-difference)
- [US Brand Colors — Lyft](https://usbrandcolors.com/lyft-colors/)
- [Lyft API Brand Guidelines (PDF)](https://s3.amazonaws.com/lyft-common/publicapi/production/swaggers/Lyft-API-Guidelines-Feb2016.pdf)
