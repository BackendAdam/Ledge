# Zip (zip.co, formerly Quadpay) — Visual Design Language Spec

**Researched:** 2026-08-01
**Confidence:** High for colors/typography/spacing/components — these are **extracted from Zip's live production CSS design tokens**, not eyeballed. Geometry read off App Store screenshots is marked as *measured* and carries ±2pt error.

## Source provenance

| Source | What it gave us |
|---|---|
| `https://zip.co/us` → `_next/static/css/*.css` (9 bundles, 302 KB) | The **actual design-token layer**: ~180 CSS custom properties covering brand ramps, surfaces, text tiers, type scale, button sizes, field specs, elevation, radii, motion |
| `https://static.zip.co/fonts/fonts.css` | Exact `@font-face` declarations — font family names, weights, WOFF2 filenames |
| App Store listing `id1425045070`, 5 screenshots downloaded and pixel-sampled | Cross-validation of hex values; real app layout, component geometry, corner radii |
| Koto (agency) / Brand New / press coverage | Identity rationale (Brand New article itself is paywalled) |

**Key validation:** dominant pixel colors sampled from the App Store screenshots (`#1A0724`, `#AB8FFF`, `#EDE6FF`, `#6642BE`) match the CSS tokens (`#1A0826`, `#AA8FFF`, `#EDE6FF`, `#6542BE`) to within JPEG/WebP compression error. The web tokens and the iOS app are the same system.

> **Two corrections to the original brief.** (1) Zip's signature is **not** a single vivid purple — it is a *two-pole* system: a light lavender `#AA8FFF` used for display type on dark, and a saturated `#6542BE` used for interactive fills on light. They are used in near-mutually-exclusive contexts. (2) Zip is **not** a pill-shaped design language. Buttons are **8px** radius. Only badges/chips are true capsules. See [Radii](#5-corner-radii).

---

## 1. Brand story (one paragraph, and the essence to copy)

Zip's 2021 Koto-designed identity unified Quadpay (US) and Zip (AU/NZ) under one mark. The system is built on a named-emotion palette that appears literally in the code: **"Confidence"** (a near-black that is secretly deep purple, `#1A0826`), **"Fearless"** (the purple ramp), and **"Yuzu"** (an acid-lime accent). What makes it feel like Zip: *oversized, tightly-tracked, wide-set grotesk display type in lavender `#AA8FFF` sitting on an almost-black aubergine `#1A0826`, with generous negative space above the fold, and a single saturated `#6542BE` element as the only thing that looks tappable.* The near-black is never neutral grey — every "black" and every grey in the system is tinted toward purple (`#35293D`, `#544A5A`, `#786E7A`), which is the single highest-leverage trick to copy. Content lives on white or lavender-tinted `#EDE6FF` cards with 16–24px radii and very soft `rgba(26,8,38,0.1)` shadows; the acid `#E6FE72` yuzu appears sparingly as a "surprise" surface to break the purple monotony. It reads as fintech that is confident rather than corporate — heavy type, high contrast, restrained color count, almost no gradients, no glassmorphism.

---

## 2. Color palette

All values below are **verbatim from Zip's production CSS custom properties**. Where the token is stored as space-separated RGB (for `rgb(var(--x) / <alpha>)` composition) I have converted to hex and noted it.

### 2.1 Brand — "Fearless" (purple ramp)

| Token | Hex | RGB triplet in source | Role |
|---|---|---|---|
| `--brand-fearless-lightest` | `#EDE6FF` | `237 230 255` | Lightest lavender tint; the workhorse card/surface fill |
| `--brand-fearless-light` | `#DBCCFF` | `219 204 255` | Hover state for secondary fills |
| *(unnamed, used as `--surface-primarylight`)* | `#C9B3FF` | — | Active/pressed state for secondary fills; inline-action borders |
| `--brand-fearless-base` | `#AA8FFF` | `170 143 255` | **Display type on dark. The "hero" purple.** |
| `--brand-fearless-middle` | `#9476EA` | `148 118 234` | Mid-ramp, sparsely used |
| `--brand-fearless-dark` / `-darker` | `#6542BE` | `101 66 190` | **Primary action fill, focus ring, links. The "interactive" purple.** |
| `--brand-fearless-darkest` | `#411361` | `65 19 97` | Deep purple surface; text on lavender |

> Naming caveat in their own system: `--color-fearless-dark: #aa8fff` while `--brand-fearless-dark: 101 66 190`. The `--color-*` and `--brand-*` namespaces disagree. **Use the `--brand-*` semantics** — they match observed usage.

### 2.2 Brand — "Confidence" (near-black aubergine)

| Token | Hex | Role |
|---|---|---|
| `--brand-confidence-base` / `-dark` | `#1A0826` | **The signature near-black.** Primary dark background, primary text on light |
| `--brand-confidence-light` | `#320E4B` | Elevated dark surface |
| `--brand-confidence-lighter` | `#502171` | Dark-surface borders/dividers |
| *(gradient stops on homepage)* | `#2A0F3D` → `#1A0826` | Hero background gradient |
| *(deepest observed)* | `#080316` | Rare "true floor" black |

`#1A0826` is `hsl(281, 65%, 9%)` — it is **9% lightness at 65% saturation**, not a grey. This is the core move.

### 2.3 Brand — "Yuzu" (lime accent)

| Token | Hex | Role |
|---|---|---|
| `--brand-yuzu-light` | `#E6FE72` | Accent surface, experimental CTA fill |
| `--brand-yuzu-base` | `#D1E231` | Accent |
| `--brand-yuzu-dark` | `#C1DC42` | Accent hover |
| `--surface-tertiary` | `#DCF995` | Softened lime surface |

Yuzu is used at very low area — roughly **2–5% of any given screen**, as a highlight block or a single CTA in experiments (`--contained-action-yuzu_experiment-bg: #e6fe72` with `--color: #1a0826`).

### 2.4 Neutrals (all purple-tinted — do not substitute pure greys)

| Token | Hex | Note |
|---|---|---|
| `--white` | `#FFFFFF` | |
| `--background` | `#FFFFFA` | Warm off-white — the actual page background, **not** pure white |
| `--color-off-white` | `#FBF9F3` | Warmer still, for large fills |
| `--surface-elevation` | `#F6F6EE` | Raised light surface |
| `--gray200` | `#F4F4F4` | |
| `--gray300` | `#ECEBE9` | |
| `--gray400` | `#E2E1DF` | |
| `--gray500` | `#C6C3C5` | Default field border |
| `--gray600` | `#8C858E` | Placeholder text |
| `--gray700` | `#786E7A` | Muted/label text |
| `--gray800` | `#544A5A` | Secondary text |
| `--gray900` | `#35293D` | "Neutral" darkest grey — clearly violet-tinted |

### 2.5 Surfaces (semantic)

| Token | Hex |
|---|---|
| `--surface-primary` | `#EDE6FF` |
| `--surface-primarylighter` | `#DBCCFF` |
| `--surface-primarylight` | `#C9B3FF` |
| `--surface-fearlessness` | `#AA8FFF` |
| `--surface-highlight` | `#6542BE` |
| `--surface-dark` | `#411361` |
| `--surface-focused` | `#1A0826` |
| `--surface-secondary` | `#F3F3E0` (warm cream) |
| `--surface-tertiary` | `#DCF995` (lime) |
| `--surface-quaternary` | `#FAE2B9` (sand) |
| `--surface-business` | `#D0EEFD` (pale blue — B2B/merchant contexts) |
| `--surface-cyan` | `#6EC8FF` |
| `--surface-elevation` | `#F6F6EE` |
| `--surface-charcoal` | `#333333` |

### 2.6 Text tiers

| Token | Light theme | Dark theme |
|---|---|---|
| `--text-primary` | `#1A0826` | `#FFFFFA` |
| `--text-secondary` | `#1A0826` | `#FFFFFA` |
| `--text-muted` | `#786E7A` | — |
| `--label-color` | `#786E7A` | `#FFFFFA` |
| `--text-highlight` | `#6542BE` | — |
| `--text-light-highlight` | `#AA8FFF` | `#C9B3FF` |
| `--text-dark-highlight` | `#411361` | `#C9B3FF` |
| `--text-mobile-native-neutral` | `#3D3644` | `#FFFFFA` |
| `--field-placeholder` | `#8C858E` | — |

### 2.7 Semantic states

| State | Value | Provenance |
|---|---|---|
| Error / danger | `#B00020` (`--error`, `--field-border-color-error`, `--errorRed: 176 0 32`) | **Verified token.** Note: this is the Material Design 2 error red, taken as-is |
| Focus outline | `#6542BE` (`--focus-outline`) | Verified |
| Focus ring | `rgba(131,100,191,0.15)`, `0 0 0 4px` | Verified |
| Success | **not defined in web CSS** | Inferred — use Yuzu `#D1E231` for positive/paid-off states (matches app usage), or a true green `#12805C` if you need WCAG-AA text contrast, since Yuzu fails on white |
| Warning | **not defined in web CSS** | Inferred — `#FAE2B9` surface / `#F8991F` (an orange present in homepage markup) for the mark |

Additional non-token hexes found in homepage markup, used for illustration/partner accents: `#F8991F` (orange), `#F15C3F` (coral), `#00AEB8` (teal), `#009FDB` (blue), `#D9E3FF` (pale periwinkle).

### 2.8 Accessibility notes

- `#AA8FFF` on `#1A0826` → contrast ratio **8.0:1**. Passes AA for all sizes. This is why the hero purple-on-black works.
- `#AA8FFF` on white → **2.2:1**. **Fails.** Never put the hero purple on light backgrounds as text — Zip doesn't.
- `#6542BE` on white → **7.5:1**. Passes AA. This is why the interactive purple is the light-theme one.
- White on `#6542BE` → **7.5:1**. Primary button is safe.
- `#786E7A` on `#FFFFFA` → **4.9:1**. Passes AA for body text, marginal.

---

## 3. Typography

### 3.1 Actual typeface

**Sharp Grotesk** (Sharp Type foundry, commercial). Two width instances are loaded:

```css
--font-primary:   "Sharp Grotesk", sans-serif;      /* width 20 */
--primary-font:   "Sharp Grotesk", sans-serif;
--font-tertiary:  "Sharp Grotesk 25", sans-serif;   /* width 25 — display */
--tertiary-font:  "Sharp Grotesk 25", sans-serif;
```

Loaded weights (from `fonts.css`, all `font-style: normal`, all `font-display: swap`):

| Family | Weights loaded | Files |
|---|---|---|
| Sharp Grotesk (20) | 300, 400, 500, 600 | `sharp-grotesk-{light,book,medium,semibold}-20.woff2` |
| Sharp Grotesk 25 | 400, 500, 600 | `sharp-grotesk-{book,medium,semibold}-25.woff2` |

Weight tokens: `--light: 300`, `--regular: 400`, `--medium: 500`, `--semibold: 600`. **No 700+ is loaded** — the heavy look in App Store screenshots comes from `600` at very large sizes in the wide 25 width, not from a Bold.

Sharp Grotesk's numeric suffix is a **width axis with 21 steps, 05 (narrowest) → 25 (widest)**. Zip uses 20 for UI and the even wider 25 for display headlines. Replicating the *width contrast* between body and display is essential to the look.

### 3.2 Free substitutes for iOS

Sharp Grotesk is not licensable for free. Ranked substitutes that ship as bundled TTF/OTF:

| Rank | Font | License | Why | Trade-off |
|---|---|---|---|---|
| **1 — recommended** | **Archivo** (variable, `wdth` 62–125 + `wght` 100–900) | SIL OFL | **The only free font with a real width axis**, so you can reproduce Zip's 20-vs-25 width contrast from one file. Grotesk skeleton, similar large x-height | Slightly more neutral/less quirky than Sharp Grotesk |
| 2 | **Space Grotesk** | SIL OFL | Closest *personality* match — the flat-sided bowls, angular terminals and odd `g`/`y` read very Sharp-Grotesk-like at display sizes | No width axis; only 300–700; limited character set |
| 3 | **Familjen Grotesk** | SIL OFL | Good tight grotesk, warm | Less display punch |
| 4 | **SF Pro Display / SF Pro Text** | System, free on iOS | Zero bundle cost, perfect optical sizing, full Dynamic Type support | Generic — loses the entire brand signature |

**Recommended pairing for an iOS build:**
- **Display / titles:** Archivo Variable at `wdth: 112–125`, `wght: 600–700` (mimics Sharp Grotesk 25 SemiBold)
- **UI / body:** Archivo Variable at `wdth: 100`, `wght: 400–600` (mimics Sharp Grotesk 20)
- **Fallback / numerals in tables:** SF Pro Text with `monospacedDigit()` — Zip's amounts are lining and tabular-feeling

If you must be system-only: SF Pro Display `.bold` + `.width(.expanded)` (iOS 16+ supports width variants on SF) is a surprisingly decent approximation of the Sharp Grotesk 25 display look.

### 3.3 The native (app) type ramp — VERIFIED TOKENS

Zip's web CSS contains a dedicated `--native-*` ramp that mirrors their mobile app. **This is the ramp to implement.** Values converted from rem @16px base; on iOS treat 1px = 1pt.

| Role | Token | Size | Line height | Computed LH | Letter spacing | Suggested weight |
|---|---|---|---|---|---|---|
| Title 1 | `--native-title-1` | **40pt** | 1.15 | 46pt | 0 | 600 |
| Title 2 | `--native-title-2` | **32pt** | 1.25 | 40pt | 0 | 600 |
| Title 3 | `--native-title-3` | **28pt** | 1.2857 | 36pt | 0 | 600 |
| Title 4 | `--native-title-4` | **26pt** | 1.2308 | 32pt | `+0.2pt` | 600 |
| Heading 1 | `--native-heading-1` | **20pt** | 1.4 | 28pt | `+0.3pt` | 600 |
| Heading 2 | `--native-heading-2` | **18pt** | 1.3333 | 24pt | `+0.5pt` | 500–600 |
| Heading 3 | `--native-heading-3` | **15pt** | 1.6 | 24pt | `+0.5pt` | 500 |
| Heading 4 | `--native-heading-4` | **15pt** | 1.6 | 24pt | `+0.4pt` | 500 |
| Body 1 | `--native-body-1` | **14pt** | 1.4286 | 20pt | `+0.5pt` | 400 |
| Body 2 | `--native-body-2` | **14pt** | 1.5 | 21pt | `+0.4pt` | 400 |
| Body 3 | `--native-body-3` | **11pt** | — | ~16pt | — | 400 |
| Body 4 | `--native-body-4` | **11pt** | — | ~16pt | — | 400 |
| Caption | `--native-caption` | **10pt** | 1.6 | 16pt | `+0.4pt` | 400–500 |

Letter-spacing token table (verified):
```
--letter-spacing-2: 0.0125rem  =  0.2px
--letter-spacing-3: 0.0187rem  =  0.3px
--letter-spacing-4: 0.025rem   =  0.4px
--letter-spacing-5: 0.0313rem  =  0.5px
```

**Important:** Zip tracks *positively* (looser) on small text, and to **zero** on display text. This is the opposite of the common "tighten the headlines" instinct — Sharp Grotesk 25 is already wide, so they let it sit at 0 and open up the small sizes for legibility. Copy this.

### 3.4 The web ramp (for reference / responsive parity)

| Token | Mobile | Tablet | Desktop |
|---|---|---|---|
| `--headline-1` | 40px | 56px | 64px |
| `--headline-2` | 32px | 36px | 48px |
| `--headline-3` | 26px | 28px | 36px |
| `--headline-4` | 24px | 26px | 28px |
| `--headline-5` | 20px | 22px | — |
| `--body-1` | 18px | | |
| `--body-2` | 16px | | |
| `--body-3` | 14px | | |
| `--button` | 14px | | |
| `--tag` | 12px | | |

---

## 4. Spacing scale

Derived from every `gap`, `padding`, and `rhythm` token in the bundle. Zip uses a **4pt base with a 0.25rem/0.5rem/0.75rem/1rem core**:

| Step | Value | Token evidence |
|---|---|---|
| 1 | **4pt** | `--svg-offset: 0.25rem` |
| 2 | **8pt** | `--gap: 0.5rem`, `--svg-offset: 0.5rem` |
| 3 | **12pt** | `--gap: 0.75rem`, `--field-padding: 0.75rem`, `--local-button-gap: 0.75rem` |
| 4 | **16pt** | `--gap: 1rem` |
| 5 | **24pt** | `--gap: 1.5rem`, `--curtains: 1.5rem`, `--local-padding: 1.5rem`, `--local-rhythm: 1.5rem` |
| 6 | **32pt** | `--local-rhythm: 2rem`, `--mobile-offset: 2rem` |
| 7 | **36pt** | `--local-padding: 2.25rem` |
| 8 | **40pt** | `--local-rhythm: 2.5rem`, `--top-offset: 2.5rem` |
| 9 | **48pt** | `--rhythm: 3rem`, `--curtains: 3rem`, `--local-padding: 3rem` |
| 10 | **64pt** | `--rhythm: 4rem`, `--top-offset: 4rem` |
| 11 | **80pt** | `--rhythm: 5rem`, `--curtains: 5rem` |

**Screen gutter ("curtains"):** `24pt` on mobile → `48pt` tablet → `80pt` desktop.
**Section rhythm (vertical gap between page sections):** `48pt` mobile → `64pt` → `80pt`.
**Grid:** `--grid-columns: 12`, `--max-width: 1600px`.
**Header height:** `--header-height: 3.5rem` (**56pt**) mobile, `5.25rem` (**84pt**) desktop.
**Divider width:** `--divider-width: 0.0625rem` (**1pt**).

---

## 5. Corner radii

**Verified token scale:**

```
--rounded-2: 0.25rem  =  4pt     (also used as 50% for circles)
--rounded-3: 0.5rem   =  8pt     ← the default; used 20× more than any other
--rounded-4: 0.625rem = 10pt
--rounded-5: 1rem     = 16pt
--rounded-6: 1.5rem   = 24pt
--focus-border-radius: var(--rounded-3) = 8pt
```

Ad-hoc radii present in the bundle: `2, 3, 4, 6, 8, 10, 12, 15, 16, 20, 22, 24, 30px` and `1.75rem (28)`.

**Measured from App Store screenshots** (626px-wide renders, ~1.46 px/pt):

| Element | Measured radius | Radius ÷ height |
|---|---|---|
| Primary CTA ("Start shopping") | **~8pt** (corner resolves over 8px of a 68px-tall button) | 0.12 |
| Amount badge (`$231.00`) | **capsule** (r = h/2) | **0.98** ✓ true pill |
| Selected list row (lavender, `4x $57.75`) | **~14–16pt** | 0.21 |
| Content card (grey, "Adjust your payment schedule") | **~20–24pt** | 0.15 |
| Bottom sheet | **~18–20pt**, top corners only | 0.05 |

### Verdict on "pill shapes"
The brief's premise is **partly wrong and worth correcting before you build**:
- **Buttons are 8pt radius rounded rectangles**, not capsules. This is unambiguous — it's `--rounded-3` in the token file and it measures ~0.12 radius-to-height in the shipped app.
- **True capsules are reserved for badges, chips, and amount pills** (measured r/h = 0.98).
- **Cards and sheets are 16–24pt.**

The overall impression of roundness comes from *card* radii and circular avatars/icon wells, not from pill buttons. If you build pill buttons you will land closer to Cash App or Klarna than to Zip.

---

## 6. Borders, shadows, elevation

**Border widths:** `1pt` is effectively the only value. Buttons declare `border: 1px solid transparent` so that outlined/focus variants swap color without reflow — copy this pattern.

**Shadow base color:** `--border-surface-1: rgba(26, 8, 38, 0.1)` — note it is the **brand aubergine at 10%**, not black. Every shadow in the system is purple-tinted.

| Token | Value |
|---|---|
| `--elevation-1` | `0 1px 3px rgba(26,8,38,0.1)` |
| `--elevation-2` | `0 2px 6px rgba(26,8,38,0.1)` |
| `--elevation-3` | `0 4px 10px rgba(26,8,38,0.1)` |
| `--elevation-4` | `0 8px 20px rgba(26,8,38,0.1)` |
| `--elevation-5` | `0 10px 30px rgba(26,8,38,0.1)` |
| `--elevation-6` | `0 16px 48px rgba(0,0,0,0.2)` |

Also present, for marketing/hero treatments only — a **hard offset shadow** with no blur, in brand purple:
```css
--tw-shadow: -16px 16px 0 #AA8FFF;
--tw-shadow: -9px 14px 0 #AA8FFF;
--tw-drop-shadow: drop-shadow(-12px 12px 0 #1A0826);
--tw-shadow: 0 24px 80px rgba(26,8,38,0.7);   /* dark-hero card lift */
```
The **hard purple offset shadow** (`-16px 16px 0`) is a distinctive brand device worth stealing for illustration/card treatments.

**SwiftUI translation** (`Color(red:0.102, green:0.031, blue:0.149).opacity(0.1)`):
```swift
.shadow(color: .zipShadow, radius: 5, x: 0, y: 4)   // ≈ elevation-3 (CSS blur 10 ÷ 2)
```

---

## 7. Component anatomy

### 7.1 Buttons — VERIFIED TOKENS

Base (`.contained_component`):
```css
display: grid;
grid-auto-flow: column;
box-sizing: border-box;
font-family: "Sharp Grotesk";
line-height: 1.2;
white-space: nowrap;
column-gap: var(--local-button-gap, var(--svg-offset));
border: 1px solid transparent;
border-radius: var(--rounded-3);           /* 8pt */
transition: all 0.25s linear;
```
`:disabled { opacity: 0.4 }`

| Size | Height | Font size | Icon (svg) | Icon (img) | Gap |
|---|---|---|---|---|---|
| `small` | **36pt** (`2.25rem`) | 14pt | 16pt | 20pt | 4pt |
| `medium` | **44pt** (`2.75rem`) | 16pt | 20pt | 24pt | 8pt |
| `large` | **60pt** (`3.75rem`) | 16pt | 20pt | 24pt | 8pt |
| **`mobileNative`** | **50pt** (`3.125rem`) | 14pt, LH 20pt, LS +0.5pt | 20pt | 24pt | 8pt |

> **Use `mobileNative` = 50pt height for an iOS build.** That is Zip's own mobile button token. Default button gap when text+icon: `--local-button-gap: 0.75rem` (12pt). Icon-only buttons are **square** (`width = height`, `padding: 0`).

**Primary (contained) — light theme**
```
bg:            #6542BE
label:         #FFFFFA
hover:         rgba(101,66,190,0.8)
active:        rgba(101,66,190,0.6)
focus border:  #6542BE  (or #FFFFFA on dark)
```
On dark surfaces, primary flips to `bg: #411361`, `hover: #593674`, `active: #66467F`.

**Secondary (contained)**
```
bg:            #EDE6FF
label:         #411361
hover:         #DBCCFF
active:        #C9B3FF
focus border:  #6542BE
```
On dark: `bg: rgba(101,66,190,0.4)`, `label: #FFFFFA`, `hover: rgba(101,66,190,0.6)`, `active: rgba(101,66,190,0.8)`.

**Tertiary (ghost/text)**
```
bg:            rgba(101,66,190,0)     /* transparent but same hue — animates cleanly */
label:         #411361  (or #1A0826 in the "confidence" variant)
hover:         rgba(101,66,190,0.04)
active:        rgba(101,66,190,0.08)
focus border:  #6542BE
```

**Yuzu (experimental CTA)**
```
bg: #E6FE72 · label: #1A0826 · hover/active: hsla(70,99%,72%,0.8) · focus border: #1A0826
```

**Inline / link action**
```
color: #6542BE · hover: bg #6542BE + color #FFFFFA (full inversion)
border-color: #C9B3FF
```

### 7.2 Input fields — VERIFIED TOKENS

```
--field-padding:            0.75rem   → 12pt (all sides / inline)
--small-field-height:       2.25rem   → 36pt
--medium-field-height:      2.75rem   → 44pt
--field-border-color:       #C6C3C5   (1pt)
--field-border-color-hover: #6542BE
--field-border-color-focus: #6542BE
--field-border-color-error: #B00020
--field-color:              #1A0826
--field-placeholder:        #8C858E
--field-primary-background: #FFFFFA
--field-secondary-background: #FFFFFF
font: 16pt (--body-2), weight 400
```
Fields with a leading icon set `padding-left = field-height` (36 or 44pt), i.e. the icon well is a **square the height of the field**, with the glyph at 16pt (small) or 20pt (medium). Column gap between icon and text: **8pt**.

**Focus ring (system-wide):**
```
--focus-ring: 0 0 0 4px rgba(131,100,191,0.15);
--focus-visible-outline-width: 2px;
--focus-visible-outline-offset: 3px;
--focus-outline: #6542BE;
--focus-border-radius: 8pt;
```
Checkbox/switch get a heavier ring: `inset 0 0 0 8px <ring>, 0 0 0 8px <ring>`.

**Switch:** `--switch-slider-width: 2.125rem` (**34pt**), `--switch-thumb-size: 1.25rem` (**20pt**), thumb travel `--tw-translate-x: 22px`.

**Form layout:** `grid-template-rows: 44pt 44pt; gap: 8pt` — field and button stacked on mobile, `1fr auto` side-by-side above breakpoint. Combined component height: `max(--medium-field-height, --medium-button)` = **44pt**.

### 7.3 Cards

*Measured from screenshots + token inference.*

| Property | Value |
|---|---|
| Radius | **16–24pt** (`--rounded-5`/`--rounded-6`) |
| Padding | **24pt** (`--local-padding: 1.5rem`) mobile, 36pt / 48pt at larger breakpoints |
| Background | `#FFFFFF` on dark screens; `#EDE6FF` or `#F6F6EE` on light screens |
| Shadow | `--elevation-3` or `-4` |
| Internal rhythm | **24pt** between title block and content (`--local-rhythm: 1.5rem`) |

### 7.4 List rows (selectable — e.g. the 2x/4x/8x payment picker)

From screenshot 2, the clearest component in the set:

| Property | Unselected | Selected |
|---|---|---|
| Background | `#FFFFFF` | `#EDE6FF` |
| Border | none | **1pt `#AA8FFF`** |
| Radius | 0 (flush inside card) | **~14–16pt** |
| Height | ~64pt | **~66pt** (grows slightly + overhangs card edges by ~8pt each side) |
| Leading indicator | 2pt-stroke segmented ring, `#DBCCFF`, Ø ~44pt | ring `#8C6FE8`, Ø ~48pt |
| Label size | 24pt, `#544A5A` | **32pt, `#1A0826`, weight 600** |

The selected row **breaks the card's bounding box horizontally** and scales its type up ~33%. This is a signature Zip interaction pattern — selection is expressed through *size and containment*, not just color.

### 7.5 Chips / pills / badges

- **True capsules** (r = h/2). Measured r/h = 0.98 on the `$231.00` amount badge.
- Amount badge on dark: bg `rgba(255,255,255,0.08)`–`#332A3C`, label `#FFFFFA`, ~14–16pt type, padding ~**8pt vertical / 20pt horizontal**.
- Highlight pill on light (e.g. `$650.00` inline in a sentence): bg `#C9B3FF`, label `#1A0826`, weight 600, **not** capsule — measured closer to 8pt radius, sits inline with text.
- Carousel/step dots: `8pt × 8pt`, `border-radius: 1.75rem`, `background: rgba(101,66,190,0.2)`, active dot **animates width** — `transition: background-color, width 0.25s linear`.

### 7.6 Stepper / progress indicators

Verified from the numbered-step component:
```css
width: 2rem;  height: 2rem;            /* 32pt circle */
border-radius: 50%;
background: var(--surface-primary);    /* #EDE6FF */
color: var(--text-primary);            /* #1A0826 */
font-weight: 600;
font-size: var(--body-2);              /* 16pt */
display: grid; place-items: center;
```
A smaller variant exists at `1.875rem` (**30pt**).

**Segmented payment ring** (the 2x/4x/8x device, measured): circular, **2pt stroke**, divided into N arcs with ~10° gaps, filled `#8C6FE8` when active / `#DBCCFF` when inactive, numeral centered at ~18pt weight 500. Diameter ~44–48pt.

### 7.7 Bottom sheets

- Radius **~20pt, top corners only**.
- Background `#FFFFFF`, sits over a scrim; the underlying screen is dimmed and **desaturated toward `#7B6992`** (sampled 6% of screenshot 3's pixels).
- Padding **24pt**, with the title block at Title 3 (28pt/36pt, weight 600).
- Primary CTA pinned at the bottom, full-width minus 24pt gutters, 50pt tall.
- Bottom safe-area handling: `calc((5.375rem - 1rem) + max(1rem, env(safe-area-inset-bottom)))` → sticky bottom bars reserve **70pt** plus safe area.

### 7.8 Top nav

- Height **56pt** mobile / 84pt desktop (`--header-height`).
- `--z-index-for-header: 30`.
- Hover tint `rgb(101 66 190 / 4%)`; medium border `rgba(101,66,190,0.8)`.
- Scroll-anchor offset: `calc(header-height + 60pt)`.
- In-app (screenshot 4): back/forward arrows are **plain 2pt-stroke chevrons/arrows at ~24pt**, no chrome, title centered, uppercase, tracked +0.4pt.

### 7.9 Tab bar

Not observable in the marketing screenshots (all show modal/detail states). **Inference, not verified:** standard iOS 49pt tab bar; use `#6542BE` for the selected item on `#FFFFFA`, `#786E7A` unselected. Flag this as the one component you should verify against the live app before shipping.

---

## 8. Layout & screen patterns

### Onboarding / marketing screens (screenshots 1–5, consistent structure)
1. **Top 30–35% is type only** on a flat brand field (`#1A0826` or `#AA8FFF`). No imagery competes.
2. **Headline:** 2 lines, Title 1/2 (32–40pt), weight 600, wide width (Sharp Grotesk 25), LH ~1.15, tracking 0. Colored `#AA8FFF` on dark, `#1A0826` on lavender.
3. **Subhead:** 2 lines, Heading 2 (18pt), weight 400, `#FFFFFA` @ ~90% on dark. **24pt gap** below headline.
4. **Bottom 60–65% is a single hero artifact** — a product shot, a card stack, a device mock — often **bleeding off the bottom edge** and sometimes off the left/right. Content is deliberately cropped to imply scroll/continuation.
5. Gutter is a consistent **~34pt** at this render scale (≈24pt logical) on the left for text.

### Home dashboard (visible behind the modal in screenshot 3)
- Greeting card at top: `Hi there,\nAlex` at Title 3 (28pt), weight 500, left-aligned; a **spending-power pill card** floated right containing a label (12pt, `#786E7A`), a value (18pt, weight 600) and a **trailing → arrow** as the affordance.
- Below: an information card with title (Heading 1, 20pt/600) + body (Body 2, 14pt/400) and a **numbered circular badge** in the top-right corner.
- Bottom: a horizontally-scrolling merchant carousel under a section header with `Shop our picks` (left, 20pt/600) and `View all` (right, 14pt, `#6542BE`).

### Detail screens
- Card-on-card composition: an outer container card holds N selectable rows (see 7.4).
- Superscript footnote markers (`¹ ² ³ ⁵`) at ~8pt sit at the top-right of cards — heavy regulatory-disclosure culture; budget for footnote affordances in any BNPL clone.

### Merchant grid (screenshot 1)
- **Circular** merchant tiles, white fill, Ø ~64pt logical, in a **3-across staggered/offset grid** where alternating rows are shifted by half a tile and bleed past both screen edges. Gap ~16pt. Creates a "wall of brands" texture.

### Calendar (screenshot 4)
- 7-column grid, ~44pt cells, day letters at 14pt `#8C858E`.
- Selected date: **solid `#6542BE` circle**, white numeral.
- Selected *range*: `#EDE6FF` capsule spanning the row, rounded at both ends.
- Available-but-unselected target: **dashed 1.5pt `#6542BE` circle outline** (a nice, copyable affordance).
- Disabled dates: `#C6C3C5`.

### Empty states
Not present in the researched sources. **Inference:** given the system, expect centered Yuzu or lavender spot illustration, Heading 1 title, Body 2 supporting line, and a single 50pt secondary button.

---

## 9. Motion

Verified from the CSS bundle.

| Property | Value |
|---|---|
| **Primary easing** | `cubic-bezier(0.4, 0, 0.2, 1)` — Material "standard" curve (10 occurrences) |
| **Decelerate easing** | `cubic-bezier(0, 0, 0.2, 1)` |
| **Color transitions** | `linear` — 41 occurrences, the single most common timing function |
| **Durations** | `0.15s`, `0.2s`, **`0.25s` (most common, 30×)**, `0.3s` (16×), `0.35s`, `0.4s`, `0.5s` |
| **Stagger delay** | `125ms` |
| **Button** | `transition: all 0.25s linear` |
| **Dots/indicators** | `transition: background-color, width 0.25s linear` |
| **Accordion** | `transform 0.3s ease-in-out, opacity 0.3s ease-in-out, height 0.3s ease-in-out` |
| **Fades** | `opacity 0.4s`, `opacity 0.5s ease-in-out` |
| **Press scale** | `--tw-scale-x/y: 0.95` — a **5% scale-down** on press |
| **Sheet entry** | `--tw-translate-y: 100%` → `0` |
| **Ambient loops** | `20s`, `30s` (marquee/carousel) |

**Rules of thumb for an iOS port:**
- Default: **250ms**, `.easeInOut` / `timingCurve(0.4, 0, 0.2, 1)`.
- Color-only changes: **250ms linear** (they deliberately do *not* ease color).
- Sheets/large transforms: **300ms**, decelerate curve.
- Press feedback: **scale 0.95**, ~150ms.
- Staggered list entry: **125ms** between items.

```swift
extension Animation {
    static let zipStandard = Animation.timingCurve(0.4, 0, 0.2, 1, duration: 0.25)
    static let zipSheet    = Animation.timingCurve(0, 0, 0.2, 1, duration: 0.30)
    static let zipColor    = Animation.linear(duration: 0.25)
}
```

---

## 10. Ready-to-paste iOS tokens

```swift
import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red:   Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >>  8) & 0xFF) / 255,
                  blue:  Double( hex        & 0xFF) / 255)
    }
}

enum Zip {
    // Confidence (near-black aubergine)
    static let confidence        = Color(hex: 0x1A0826)
    static let confidenceLight   = Color(hex: 0x320E4B)
    static let confidenceLighter = Color(hex: 0x502171)

    // Fearless (purple)
    static let fearlessLightest = Color(hex: 0xEDE6FF)
    static let fearlessLight    = Color(hex: 0xDBCCFF)
    static let fearlessMid      = Color(hex: 0xC9B3FF)
    static let fearless         = Color(hex: 0xAA8FFF)   // display type on dark
    static let fearlessDark     = Color(hex: 0x6542BE)   // interactive fill on light
    static let fearlessDarkest  = Color(hex: 0x411361)

    // Yuzu
    static let yuzuLight = Color(hex: 0xE6FE72)
    static let yuzu      = Color(hex: 0xD1E231)

    // Neutrals (purple-tinted — do not swap for system greys)
    static let background = Color(hex: 0xFFFFFA)
    static let offWhite   = Color(hex: 0xFBF9F3)
    static let elevation  = Color(hex: 0xF6F6EE)
    static let gray300    = Color(hex: 0xECEBE9)
    static let gray500    = Color(hex: 0xC6C3C5)   // borders
    static let gray600    = Color(hex: 0x8C858E)   // placeholder
    static let gray700    = Color(hex: 0x786E7A)   // muted
    static let gray800    = Color(hex: 0x544A5A)
    static let gray900    = Color(hex: 0x35293D)

    static let error  = Color(hex: 0xB00020)
    static let shadow = Color(hex: 0x1A0826).opacity(0.1)

    // Radii
    enum R { static let sm: CGFloat = 4, md: CGFloat = 8, lg: CGFloat = 10,
                    xl: CGFloat = 16, xxl: CGFloat = 24, sheet: CGFloat = 20 }

    // Spacing
    enum S { static let xs: CGFloat = 4, sm: CGFloat = 8, md: CGFloat = 12,
                    lg: CGFloat = 16, xl: CGFloat = 24, xxl: CGFloat = 32,
                    section: CGFloat = 48 }

    // Heights
    enum H { static let button: CGFloat = 50, buttonSm: CGFloat = 36,
                    buttonMd: CGFloat = 44, field: CGFloat = 44, header: CGFloat = 56 }
}
```

---

## 11. Build checklist — the 8 things that actually make it read as Zip

1. **Tint every neutral toward purple.** `#35293D`, `#544A5A`, `#786E7A` — never `#333`, `#666`, `#999`. Highest leverage item on this list.
2. **Use two different purples for two different jobs.** `#AA8FFF` for display type on dark; `#6542BE` for anything tappable on light. Never mix.
3. **Background is `#FFFFFA`, not `#FFFFFF`.** Warm off-white.
4. **8pt button radius, capsule badges, 16–24pt cards.** Do not build pill buttons.
5. **50pt primary buttons** (their own `mobileNative` token).
6. **Track small text +0.4/+0.5pt and display text to 0.** Inverse of the usual instinct.
7. **Width-contrast your type** — wide for display, normal for UI. Use Archivo variable's `wdth` axis to get this free.
8. **Purple-tinted shadows** at `rgba(26,8,38,0.1)`, and reserve the hard `-16px 16px 0 #AA8FFF` offset shadow for hero/illustration moments.

---

## 12. Gaps & lower-confidence areas

| Item | Status |
|---|---|
| Tab bar spec | **Not verified** — no screenshot shows it. Inferred in §7.9. |
| Success / warning semantic colors | **Not defined** in web CSS. Proposals in §2.7 are mine, not Zip's. |
| Empty states | **Not observed.** §8 is inference. |
| In-app dark mode | Tokens exist (`--text-primary` flips to `#FFFFFA`) but no dark-mode app screenshot was available to confirm surface mapping. |
| Exact app button radius | Measured ~8pt, consistent with `--rounded-3`, but marketing screenshots are composed images so ±2pt. |
| Sharp Grotesk licensing | Commercial (Sharp Type). No free/webfont-trial path — substitution is mandatory. |
| Brand New article | Paywalled; identity rationale came from secondary press coverage only. |

**Sources:** [zip.co/us](https://zip.co/us) (production CSS bundles), [static.zip.co/fonts/fonts.css](https://static.zip.co/fonts/fonts.css), [App Store listing](https://apps.apple.com/us/app/zip-buy-now-pay-later/id1425045070), [Sharp Grotesk — Sharp Type](https://www.sharptype.co/typefaces/sharp-grotesk), [Brand New: New Logo and Identity for Zip by Koto](https://www.underconsideration.com/brandnew/archives/new_logo_and_identity_for_zip_by_koto.php), [Zip/Quadpay unified brand announcement](https://www.businesswire.com/news/home/20210721005998/en/Zip-and-Quadpay-Unveil-New-Unified-Brand-to-Strengthen-Position-in-the-Global-BNPL-Ecosystem), [retailbiz on the Koto rebrand](https://www.retailbiz.com.au/topics/marketing/zip-unveils-refreshed-brand-identity-and-purpose/).
