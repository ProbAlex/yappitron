---
name: Yappitron
colors:
  canvas: "#F7F6F2"
  surface: "#FFFFFF"
  surface-raised: "#EFEDE6"
  text: "#123330"
  text-muted: "#55655F"
  accent: "#0B6B68"
  bubble-mine-start: "#0B5F66"
  bubble-mine-end: "#1E4D7E"
  glow: "#13877F"
  danger: "#B42318"
dark:
  canvas: "#0B1016"
  surface: "#121922"
  surface-raised: "#1B2430"
  text: "#E6EDF3"
  text-muted: "#9BA9B8"
  accent: "#63D3C6"
  bubble-mine-start: "#137079"
  bubble-mine-end: "#22478A"
  glow: "#5EE6D6"
  danger: "#FF8A80"
---

# Design System: Yappitron

The source of truth for how Yappitron looks. Tokens live in `app/lib/src/ui/theme/`:
`tokens.dart` (colours, motion, elevation), `palettes.dart` (the six accent palettes),
`spacing.dart` (spacing, radii, layout), `typography.dart`, `theme.dart` (the theme builder),
and the shared widgets in the same folder. When this document and the code disagree, fix the
code or update this file in the same change. The contrast numbers in section 2 are checked by
`app/test/theme_palette_test.dart`.

## 0. What changed from V2

V3 reverses four V2 rules on purpose:

| V2 rule | V3 rule |
|:---|:---|
| Flat only. Shadows on sheets and dialogs only. | Layered. Frosted bars over content, soft elevation on menus, sheets and the send button. |
| No springs. Nothing bounces. | Springs for press, sheets and new bubbles. Reduced motion turns them off. |
| No looping animation. | Loops are allowed for live things only, and never when reduce-motion is on (section 6). |
| System font only. | One bundled typeface, Figtree, served from our own server. |

The palette also moved. V2 had one teal. V3 has six accent palettes, and the default is a richer
teal-to-blue called Tidepool. The rest of the V2 principles still hold: readable first, one accent,
same look on every device, plain copy, and respect for the person's settings.

## 1. Visual Theme & Atmosphere

Yappitron is a messenger where words appear as they are typed. The look follows from that. One rule
carries the whole system: **anything live glows, anything at rest is calm.**

A typing preview, the speaking ring in a call, the recording waveform, a send button with something
to send, and a new unread dot all get a soft glow in the accent colour. Everything else is quiet:
hairline dividers, soft surfaces in layers, plenty of air. Motion has a job: it confirms a tap,
carries a new bubble in, or shows that something is live.

The dark ink is blue-black, not pure black, which keeps dark mode from looking like a hole.
Light mode is warm off-white with deep teal ink, like good paper. Density is balanced: about six to
eight chat rows on a phone without feeling cramped.

**The signature: the ghost bubble.** While someone types in preview mode, their words sit in a
translucent bubble with a glowing caret. New letters ease in. When the message is sent, the ghost
settles into the real bubble. In indicator mode it is three glowing dots. In off mode nothing shows.

Principles:

1. **Readable first.** Every text pair meets WCAG AA (4.5:1). Large text and icons and decorative
   glow meet 3:1. Section 2 lists the measured ratios.
2. **One accent per palette.** The accent marks action, focus, your own messages and live things.
   Nothing is coloured for decoration.
3. **Layered, not loud.** Structure comes from tone, hairlines and soft shadows. A frosted bar
   keeps the content under it in view.
4. **Same look everywhere.** Phone, tablet, web and desktop share tokens. Layout changes, not styles.
5. **Plain copy.** Labels say what happens. Strings live in `app/lib/src/ui/strings/`.
6. **Respect the settings.** Reduced motion, reduced transparency (high contrast), larger text and
   the accent choice must not break a screen.

Rejected from generic premium-UI advice: perpetual micro-motion
on resting screens, centred-hero bans, asymmetric layouts for their own sake, and mono numerals for
every number. Yappitron's screens are plain lists and conversations. Looping motion belongs to live
things only, and the layouts stay conventional so people find things quickly.

## 2. Colour

Every colour is a `YapColors` token. Use `context.yap.<token>`, never a hex literal in a screen.
Neutrals are shared by every palette of a brightness. A palette changes only the accent family:
accent, accent soft, the two bubble ends, the on-bubble text and the glow.

### Surfaces (shared by all palettes)

| Token | Light | Dark | Role |
|:---|:---|:---|:---|
| `canvas` | `#F7F6F2` | `#0B1016` | Page ground behind lists and screens |
| `surface` | `#FFFFFF` | `#121922` | Cards, sheets, dialogs, bars |
| `surfaceRaised` | `#EFEDE6` | `#1B2430` | Bubbles from others, input fills, chips |
| `border` | `#7D8580` | `#6A798C` | Control edges: input outlines, switch tracks (3:1) |
| `divider` | `#E3E0D8` | `#222D3A` | Hairlines between rows (decorative) |
| `scrim` | `#000000` at 40% | `#000000` at 60% | Modal barrier |

### Text

| Token | Light | Dark | Role |
|:---|:---|:---|:---|
| `text` | `#123330` | `#E6EDF3` | Body, titles, message text. Light mode ink is deep teal. |
| `textMuted` | `#55655F` | `#9BA9B8` | Timestamps, helper text, secondary labels |

### Accent (tidepool, the default)

| Token | Light | Dark | Role |
|:---|:---|:---|:---|
| `accent` | `#0B6B68` | `#63D3C6` | Text links, primary buttons, focus, selected nav |
| `onAccent` | `#FFFFFF` | `#00302B` | Text and icons on `accent` |
| `accentSoft` | `#CDEFEA` | `#0E4A47` | Nav indicator, selected chip, highlighted row |
| `onAccentSoft` | `#053B38` | `#C5F2EC` | Text on `accentSoft` |
| `bubbleMine` | `#0B5F66` | `#137079` | Own bubble, gradient start (top left) |
| `bubbleMineEnd` | `#1E4D7E` | `#22478A` | Own bubble, gradient end (bottom right) |
| `onBubbleMine` | `#FFFFFF` | `#F2FBF9` | Text on own bubbles, both ends |
| `glow` | `#13877F` | `#5EE6D6` | Live glow, caret, typing dots, speaking ring. Decorative. |

Own bubbles and the send button use the gradient from `bubbleMine` to `bubbleMineEnd`. It is a
short, slightly desaturated teal-to-blue sweep, never a rainbow, and it covers only small surfaces.
Large surfaces are flat.

### Palettes

Six palettes, chosen in Settings, Appearance, stored as `AppSettings.accent` (the string id in
brackets). Unknown ids fall back to Tidepool. Each row gives the accent, the bubble ends and the glow
in light and dark. All of them pass the checks in section 2, Contrast.

| Palette (id) | Light accent | Light bubble | Light glow | Dark accent | Dark bubble | Dark glow |
|:---|:---|:---|:---|:---|:---|:---|
| Tidepool (`tidepool`, default) | `#0B6B68` | `#0B5F66` to `#1E4D7E` | `#13877F` | `#63D3C6` | `#137079` to `#22478A` | `#5EE6D6` |
| Dusk (`dusk`) | `#4A3FB0` | `#3B3AA0` to `#5A36A0` | `#7A6CE0` | `#A9A6FF` | `#3A3A8C` to `#553A8C` | `#9C98FF` |
| Citrus (`citrus`) | `#A23E1F` | `#A8412A` to `#8A5A00` | `#B8641A` | `#FFB38A` | `#8E3A22` to `#74500C` | `#FFB84D` |
| Rose (`rose`) | `#A3224A` | `#A8284F` to `#9A2D5E` | `#D9557F` | `#FF9DB4` | `#7E1F3D` to `#8A2350` | `#FF8FAB` |
| Forest (`forest`) | `#1E6B38` | `#1F6B3A` to `#1B5E5A` | `#1F8A4E` | `#7FD9A0` | `#1D5A34` to `#1B4F55` | `#6EE8A0` |
| Graphite (`graphite`) | `#3A4550` | `#3A4550` to `#2A323B` | `#6F8294` | `#C9D3DC` | `#3A4652` to `#2B3440` | `#B9C6D3` |

Dusk and Citrus are the two that lean away from teal. Dusk is indigo to violet, which is not the
default. Citrus is coral to amber and reads warm. Rose is a deep crimson-rose and is not a default
either. The default colours (Tidepool) are teal to blue. Purple and pink appear only as choices the
person makes, never by default.

### Status

| Token | Light | Dark | On |
|:---|:---|:---|:---|
| `success` | `#1F7A3D` | `#7BD69A` | `onSuccess` `#FFFFFF` / `#0B2414` |
| `warning` | `#8A5A00` | `#F5C36B` | `onWarning` `#FFFFFF` / `#2A1D00` |
| `danger` | `#B42318` | `#FF8A80` | `onDanger` `#FFFFFF` / `#3A0A06` |

Status colours mark things like a failed send ("Not sent. Tap to try again."). Never use colour
alone: pair it with an icon and a word.

### Group members

Ten colours per brightness. Each username maps to one slot with `memberColorFor(colors, name)`,
using FNV-1a over the UTF-8 bytes (`fnv1a32`). The mapping is the same on every device. Do not use
`String.hashCode`. These colours do not change with the palette, so a person keeps their colour.
Avatars use a two-stop gradient from the member colour to a deeper shade, and the initial is black or
white, whichever keeps the better contrast at both ends (`onGradientFor`).

The light set is `#9A3412 #855A00 #4D6B12 #1E7A3C #00717F #1D4ED8 #4338CA #7E22CE #A21CAF #BE123C`.
The dark set is `#FDA772 #E8C25A #A6D36E #6FD08C #5ED3E4 #7DB4FF #A9A6FF #CFA2FF #F28BD8 #FF94A6`.

### Contrast (measured from the token values)

WCAG 2.x relative luminance contrast ratios, computed from the values above. Tidepool is shown in
full. Other palettes are checked by the same test for every pair, in both brightnesses.

| Pair | Light | Dark | Needs |
|:---|:---|:---|:---|
| text on canvas | 12.59 | 16.16 | 4.5 |
| text on surface | 13.62 | 14.96 | 4.5 |
| text on surface raised | 11.63 | 13.25 | 4.5 |
| text muted on canvas | 5.69 | 7.97 | 4.5 |
| text muted on surface | 6.15 | 7.38 | 4.5 |
| text muted on surface raised | 5.25 | 6.53 | 4.5 |
| border on canvas, surface, raised (lowest) | 3.24 | 3.52 | 3 |
| accent on canvas and surface (lowest, Tidepool) | 5.40 | 8.69 | 4.5 |
| on accent (Tidepool) | 6.33 | 8.00 | 4.5 |
| on accent soft (Tidepool) | 10.14 | 8.27 | 4.5 |
| own bubble text, gradient start (Tidepool) | 7.39 | 5.51 | 4.5 |
| own bubble text, gradient end (Tidepool) | 8.68 | 8.54 | 4.5 |
| glow on canvas and surface (lowest, Tidepool) | 4.05 | 11.59 | 3 |
| success, warning, danger on surface | 5.37, 5.93, 6.57 | 10.04, 10.86, 7.74 | 4.5 |

Across all six palettes the lowest value for each row is:

| Check (lowest of six palettes) | Light | Dark |
|:---|:---|:---|
| accent on canvas and surface | 5.40 (Tidepool) | 7.14 (Dusk) |
| on accent | 6.33 (Tidepool) | 7.55 (Dusk) |
| own bubble text, both gradient ends | 5.93 (Citrus) | 5.51 (Tidepool) |
| glow on canvas and surface | 3.50 (Rose) | 7.03 (Dusk) |

The glow in light mode is the weakest colour, and it is decorative: it is never a text colour and it
always sits beside a label or icon.

## 3. Typography

### Typeface

**Figtree** (SIL Open Font License 1.1, `app/assets/fonts/Figtree-OFL.txt`). A geometric,
friendly sans with open counters that stays clear at 14 px. It is bundled as four static
instances, Regular 400, Medium 500, SemiBold 600 and Bold 700, each subset to Latin and
Latin Extended. The four files total about 113 KB. They are registered in `pubspec.yaml` under the
family `Figtree`, so the web build never asks a third party for a font. Other scripts (emoji, CJK,
Arabic, Thai) fall back to the mirrored Noto fonts that `scripts/fetch-web-fonts.sh` copies into
the web root.

Recovery keys, link codes and device ids use the bundled monospace `YapMono` (Liberation Mono,
also SIL OFL) or the platform monospace through `yapMonoStyle`, with tabular figures.

Why static instances and not the variable font: Flutter's weight handling is exact on each
platform only when each weight is a file of its own. The variable file would also need
`fontVariations` on every style, and Material components set only `fontWeight`.

### Scale

Logical pixels. Body never goes below 14.

| Role | Size / line height | Weight | Tracking | Token |
|:---|:---|:---|:---|:---|
| Display large | 34 / 1.10 | Bold 700 | -1.0 | `displayLarge` |
| Display | 30 / 1.12 | Bold 700 | -0.8 | `displayMedium` |
| Display small | 26 / 1.15 | Bold 700 | -0.6 | `displaySmall` |
| Headline | 24 / 1.20 and 22 / 1.22 | Bold 700 | -0.5 and -0.4 | `headlineMedium`, `headlineSmall` |
| Title (app bar, dialogs) | 19 / 1.25 | SemiBold 600 | -0.3 | `titleLarge` |
| Title medium and small | 16 and 14 | SemiBold 600 | -0.1 and 0 | `titleMedium`, `titleSmall` |
| Body | 16 / 1.42 and 15 / 1.42 | Regular 400 | -0.1 and -0.05 | `bodyLarge`, `bodyMedium` |
| Secondary body | 14 / 1.40 | Regular 400, muted | 0 | `bodySmall` |
| Label | 15 / 1.20 (button), 14 / 1.20 (chip), 12 / 1.20 | SemiBold, Medium | 0 to 0.2 | `labelLarge`, `labelMedium`, `labelSmall` |

Titles are larger and tighter than in V2. Chat list and settings titles use display sizes with
tight tracking.

### Rules

- Hierarchy comes from size, weight and colour, with no capitals or decoration.
- Body text runs at 1.4 leading. Lines are no longer than about 65 characters on wide screens.
- Numbers in lists (unread counts, times) use tabular figures.
- Support text at 200% system text size: no clipping, rows grow.

## 4. Spacing, Radii and Layout

### Spacing

A 4 dp base. Use the `YapSpace` names, not raw numbers in new code.

| Token | dp | Use |
|:---|:---|:---|
| `xxs` | 2 | Gap inside a bubble run |
| `xs` | 4 | Icon to text |
| `sm` | 8 | Tight rows |
| `md` | 12 | Gap between bubble runs, row padding |
| `lg` | 16 | Phone side gutter, card padding |
| `xl` | 24 | Section spacing, dialog padding |
| `xxl` / `xxxl` | 32 / 48 | Empty states, large separation |
| `tapTarget` | 48 | Smallest touch and click target |

Phone gutter is 16 dp. Wide layouts use 24 dp.

### Radii

| Token | dp | Use |
|:---|:---|:---|
| `xs` | 6 | Bubble tails and tight corners inside a run |
| `sm` | 10 | Small controls |
| `md` | 16 | Inputs, cards, menus, snackbars |
| `lg` | 22 | Dialog corners on phones |
| `bubble` | 22 | Chat bubbles, the round side |
| `sheet` | 28 | Top corners of bottom sheets and panels |
| `pill` | 999 | Chips, the composer, buttons |

Bubbles use the `BubbleCluster` rules (section 5). Corners are circular arcs, not superellipse
(continuous) curves. Flutter's continuous corners are not used because the platforms disagree on
how they look at small sizes.

### Layout

- Max content width 640 dp for settings and forms, 760 dp for the chat column (`YapLayout`).
- The chat list pane is 360 dp on tablet and desktop.
- Breakpoint for a centred panel instead of a sheet: 600 dp (`YapSheet.wideBreakpoint`).
- Lists are plain rows. No three-equal-card rows, no decorative grids.

## 5. Components

### Elevation and glass

Surfaces are flat by default. Three things lift, each with one soft layered shadow from
`YapElevation.layered(brightness)`: menus, sheets and the floating send button. In light mode the
shadow is a 10% ink tint, in dark mode a 45% black tint.

`GlassBar` is the frosted bar used at the top of a scrolling screen and for the composer. It blurs
the content behind it (`BackdropFilter`, sigma 18) over a `surface` tint at 78% opacity, with a
hairline underneath. It falls back to a solid `surface` when `GlassBar.blurEnabled` is false or when
`MediaQuery.highContrastOf` is true. Flutter has no reduce-transparency flag, so high contrast is
the signal used. The fallback is the same colour at full strength, so the layout does not change.

### Bubbles

- **Own bubbles** sit on the right, on the bubble gradient, with `onBubbleMine` text.
- **Others'** bubbles sit on the left, flat on `bubbleTheirs` (`surfaceRaised`).
- **Runs.** `BubbleCluster.positionFor` gives single, first, middle or last. On the sender's
  side, the corner next to the run is tight (6 dp) and the outer corners are round (22 dp). A
  single or last bubble has its tight bottom corner as the tail. A first bubble keeps a round top.
- **Gaps.** A new run starts with 12 dp above. Inside a run the gap is 2 dp.

### Ghost bubble (the typing preview)

`GhostBubble` shows what someone is typing.

- A translucent bubble: `accent` at 10% fill, 32% edge, the same radius rules as a normal bubble.
- Text in `text` colour. When the text grows, each new letter eases in over 180 ms, each a little
  after the one before (`letter` motion token). Text that shrinks appears at once.
- A caret: 2 dp wide, in `glow`, with a soft glow. It blinks slowly while motion is allowed and stays
  solid when it is not.
- The live glow around the bubble is `LiveGlow`, so it breathes only while the preview is active.
- When sent, the real bubble replaces the ghost. Nothing else animates.

`GhostDots` is the indicator mode: three dots that take turns to rise and glow. With reduced motion
the dots stay at one level.

### Live glow

`LiveGlow(active:)` wraps anything live. While `active` and motion is allowed, its shadow breathes
between two strengths over `breath` (1.6 s per half cycle, reversing). With reduced motion it stays
at mid strength and does not move. When `active` is false it draws nothing. Live glow is used for:
the typing preview, the speaking ring (`YapAvatar(live: true)`) and the send button when
`GlowSendButton(active: true)`. The recording waveform and the unread dot use the same glow when
they are built; they are not in this change.

### Avatars

`YapAvatar` is a round monogram. Its gradient runs from the member colour (top left) to a deeper
shade (bottom right). Sizes: 28, 40 (default), 56 and 72 dp. `live: true` adds a 2 dp `glow` ring
that breathes. Initials are black or white, whichever has the higher minimum contrast across both
gradient ends. The test in `theme_palette_test.dart` checks every member colour.

### Glowing send button

`GlowSendButton` is 48 dp (the touch target), with a 40 dp disc. With nothing to send it is a
`surfaceRaised` disc with a muted icon. When `active` it fills with the bubble gradient, shows
`onBubbleMine` on the icon, and glows. It presses in to 86% on a spring and returns on release.
Taps call `Haptics.impact()`. The mic-to-send morph is a later task and is not in this change.

### Bottom sheets and dialogs (`YapSheet`)

`YapSheet.show` opens a modal bottom sheet on phones (below 600 dp) and a centred panel, 520 dp wide
with `sheet` corners, on wide screens. Phones show the drag handle from the theme. The content rises
on a spring (`springLively`), a 24 dp lift with a fade. Reduced motion jumps to the end. The keyboard
inset is respected on phones.

### Skeleton

`YapSkeleton` and `YapSkeletonRow` hold the place of content while it loads. They are blocks in
`surfaceRaised` with a highlight that crosses them. With reduced motion they are still blocks. The
sweep is the one loop that is not a live thing: it shows that the app is waiting, so it follows the
same rule as live motion and stops under reduced motion.

### Empty states (`YapEmptyState`)

A small drawn scene (`YapScene.chats`, `quiet` or `secure`, drawn with `CustomPaint` in the palette
colours), a title, one sentence of body copy, and at most one action. An icon still works for
existing screens. Copy is plain and specific: say what will appear here and how to start.

### Haptics (`Haptics`)

`Haptics.tick()` (long-press start), `Haptics.select()` (a choice) and `Haptics.impact()` (a send).
On native apps they call `HapticFeedback`. On the web they call `navigator.vibrate` where the browser
has it, which covers Android Chrome and Firefox. iPhone web has no such API, so there the calls do
nothing. `Haptics.enabled` mirrors `AppSettings.haptics` and is set from the app shell. Tests use the
platform channel mock.

### Buttons

- **Primary:** pill, `accent` fill, `onAccent` text, 48 dp tall, SemiBold 15.
- **Secondary:** pill, outline in `border`, `accent` text.
- **Text:** pill, `accent` text, 48 dp minimum.
- **Pressed:** the same fill with a 1 dp downward offset, no outer glow.

### Inputs

- Filled `surfaceRaised`, 16 dp corners, and a 40% `border` outline at rest so the field keeps an edge.
- Focus: 2 dp `accent` outline. Error: 1 dp `danger`, with the message below.
- Label above or as placeholder. No floating labels.

### Chips, switches, lists

- Chips are pills on `surfaceRaised`. Selected chips use `accentSoft`.
- Switches use `accent` when on and `textMuted` when off, with a `border` outline when off.
- List rows are at least 56 dp tall, with 16 dp side padding and a `divider` between rows.

## 6. Motion and haptics

### Durations and curves

| Token | Value | Use |
|:---|:---|:---|
| `fast` | 120 ms | Press, hover, icon swaps |
| `medium` | 200 ms | Route and panel changes |
| `slow` | 320 ms | Large reveals |
| `letter` | 180 ms | A new letter in a ghost bubble |
| `breath` | 1600 ms | Half cycle of a live glow or the caret |
| `shimmer` | 1400 ms | One lap of a skeleton highlight |

Curves: `enter` is ease-out cubic, `exit` ease-in cubic, `standard` ease-in-out cubic. Springs:
`springSoft` (stiffness 420, damping ratio 0.86) for presses, `springLively` (stiffness 340, ratio
0.78) for sheets and new bubbles. Both are `SpringDescription` values, driven through
`YapMotion.spring(context, controller, target)`.

### Reduced motion

`YapMotion.reduced(context)` is true when the app's reduce-motion setting is on, or the platform
asks for reduced motion. The app shell folds the setting into `MediaQuery.disableAnimations`, so
every widget checks one value. `YapMotion.duration` returns zero, `YapMotion.spring` jumps to the
target, and every loop stops. Live glows stay at a steady level.

### Rules

- Animate `transform` and `opacity` where possible. Shadows change only inside `LiveGlow`.
- No looping animation on a screen at rest. Loops are for live things (section 5) and loading.
- Tests use `pump(duration)` rather than `pumpAndSettle` for live widgets, because loops never settle.

## 7. Elevation and depth (reference)

| Level | Used for | Shadow |
|:---|:---|:---|
| Flat | Cards, rows, bars at rest | none, hairline `divider` |
| Glass | Top bar and composer over content | blurred backdrop, 78% `surface` |
| Raised | Menus, the floating send button | `YapElevation.layered` |
| Overlay | Sheets, dialogs, snackbars | `YapElevation.layered` plus the scrim |

## 8. Accessibility

- **Contrast.** Section 2 lists the ratios. `theme_palette_test.dart` asserts them for all six
  palettes in both brightnesses: 4.5:1 for text, own-bubble text at both gradient ends, and
  status pairs; 3:1 for controls, decorative glow and large icons.
- **Colour is never alone.** Status has an icon and a word. Selected chips and tabs have a shape
  change as well as colour.
- **Reduced motion.** Section 6. Setting it in the app or the platform turns off springs, loops and
  the letter ease. Live glows stay as steady light.
- **Reduced transparency.** `GlassBar` falls back to solid when `highContrast` is on. The test
  `theme_widgets_test.dart` checks it.
- **Text size.** The app's text scale multiplies the system scale. Layouts must work at 200%.
- **Touch targets.** 48 dp minimum for every tappable control.
- **Semantics.** `YapAvatar` reads the name. `GhostBubble` reads the text as its label. `GhostDots`
  reads "Typing". The caret and the dots are excluded from semantics.
- **Screen readers.** The ghost bubble does not announce each letter. Announcements happen when the
  message is sent.

## 9. Copy

Plain, human sentences. Short. No "seamless", "robust", "leverage", "unleash" or "elevate". No
triads for effect. Use the humanizer skill on new copy. Labels say what happens: "Send" sends,
"Not sent. Tap to try again." explains a failure. Strings live in `app/lib/src/ui/strings/`.

## 10. Boot screen

`app/web/index.html` paints a splash before the app loads. It is plain HTML and CSS: a 56 dp
accent square with a speech-bubble glyph, the name "Yappitron", and a small dot that pulses
(`prefers-reduced-motion` stops the pulse). Its colours are the Tidepool neutrals, with a dark
version under `prefers-color-scheme: dark`. `app/web/yap_splash.js` is an external script (the
Content-Security-Policy forbids inline scripts). It removes the splash when Flutter dispatches
`flutter-first-frame`, after a 240 ms fade. A 30-second fallback removes it anyway.
`<meta name="theme-color">` is set for both schemes, and `manifest.json` uses off-white as the
background and the Tidepool accent as the theme colour.

Phone screenshots from the end-to-end run (`e2e/tests/screens.spec.ts`), taken with the palette
set to Tidepool.

| Sign in (light) | Chats (light) | Chats (dark) | Settings (dark) |
|:---:|:---:|:---:|:---:|
| ![Sign in, light](img/design-v3/sign-in-light.png) | ![Chats, light](img/design-v3/chat-list-light.png) | ![Chats, dark](img/design-v3/chat-list-dark.png) | ![Settings, dark](img/design-v3/settings-dark.png) |

| Chat (light) | Chat (dark) | Typing preview (light) | Typing preview (dark) |
|:---:|:---:|:---:|:---:|
| ![Chat, light](img/design-v3/chat-phone-light.png) | ![Chat, dark](img/design-v3/chat-phone-dark.png) | ![Typing preview, light](img/design-v3/chat-typing-phone-light.png) | ![Typing preview, dark](img/design-v3/chat-typing-phone-dark.png) |

| Voice message (light) | Message menu (light) | Chat menu (light) | Chat menu (dark) |
|:---:|:---:|:---:|:---:|
| ![Voice note, light](img/design-v3/voice-note-phone-light.png) | ![Message menu, light](img/design-v3/message-menu-phone-light.png) | ![Chat menu, light](img/design-v3/chat-menu-phone-light.png) | ![Chat menu, dark](img/design-v3/chat-menu-phone-dark.png) |

| New message (light) | New message (dark) | New group (light) | New group (dark) |
|:---:|:---:|:---:|:---:|
| ![New message, light](img/design-v3/new-message-empty-light.png) | ![New message, dark](img/design-v3/new-message-empty-dark.png) | ![New group, light](img/design-v3/new-message-group-light.png) | ![New group, dark](img/design-v3/new-message-group-dark.png) |

| Composer staged (light) | Composer staged (dark) | Composer desktop (light) | Composer desktop (dark) |
|:---:|:---:|:---:|:---:|
| ![Composer, light](img/design-v3/composer-390-light.png) | ![Composer, dark](img/design-v3/composer-390-dark.png) | ![Composer desktop, light](img/design-v3/composer-1280-light.png) | ![Composer desktop, dark](img/design-v3/composer-1280-dark.png) |

| Pinned message (light) | Pinned message (dark) | Two pins (light) | Pinned sheet (light) |
|:---:|:---:|:---:|:---:|
| ![Pinned, light](img/design-v3/pins-phone-light.png) | ![Pinned, dark](img/design-v3/pins-phone-dark.png) | ![Two pins, light](img/design-v3/pins-two-phone-light.png) | ![Pinned sheet, light](img/design-v3/pins-sheet-phone-light.png) |

| Link confirmation (light) | Swipe left (light) | Swipe delete (light) | Swipe right (light) |
|:---:|:---:|:---:|:---:|
| ![Link confirmation](img/design-v3/link-confirm-phone-light.png) | ![Swipe left](img/design-v3/swipe-phone-panel-left.png) | ![Swipe deleted](img/design-v3/swipe-phone-deleted-toast.png) | ![Swipe right](img/design-v3/swipe-phone-panel-right.png) |

| Desktop right-click 1280 | Desktop right-click 780 | Call join (desktop) | Call rejoined (desktop) |
|:---:|:---:|:---:|:---:|
| ![Desktop menu 1280](img/design-v3/swipe-desktop-menu-1280.png) | ![Desktop menu 780](img/design-v3/swipe-desktop-menu-780.png) | ![Join call](img/design-v3/call-rejoin-button-desktop-alice.png) | ![Rejoined call](img/design-v3/call-rejoined-desktop-alice.png) |

| Swipe muted (light) | Swipe pinned (light) | Call group (desktop) |
|:---:|:---:|:---:|
| ![Swipe muted](img/design-v3/swipe-phone-muted.png) | ![Swipe pinned](img/design-v3/swipe-phone-pinned.png) | ![Call group](img/design-v3/call-group-desktop-alice.png) |

## 11. Theme builder and tokens (code map)

| File | Holds |
|:---|:---|
| `palettes.dart` | `YapAccentSet`, `YapPalette`, `yapPalettes`, `paletteFor` (unknown ids fall back to Tidepool) |
| `tokens.dart` | `YapColors` (`build`, `of`, `bubbleGradient`, equality by brightness and palette), `YapMotion`, `YapElevation`, FNV-1a and member colours |
| `spacing.dart` | `YapSpace`, `YapRadius`, `YapLayout` |
| `typography.dart` | `yapFontFamily` (Figtree), `yapTextTheme`, `yapMonoStyle` |
| `theme.dart` | `yapTheme(brightness, accent:)`, `yapThemeFor` (cached), `context.yap` |
| `glass_bar.dart`, `live_glow.dart`, `ghost_bubble.dart`, `bubble_cluster.dart`, `yap_sheet.dart`, `skeleton.dart`, `glow_send_button.dart`, `haptics.dart` | Shared components |
| `widgets.dart` | `YapAvatar`, `YapEmptyState`, `YapBubble`, `YapCard`, section headers and settings rows |

`app.dart` builds the light and dark themes from `AppSettings.accent` and `ThemePreference`, so a
change in Settings applies at once.

## 12. V3 conversation controls

- The Chats header keeps the account avatar, large title and compose action in one row. Filter chips wrap when the available width or text size requires it. Pinned chats have their own section.
- Message and chat actions use the shared menu, with a reaction picker and keyboard and screen-reader actions. The conversation menu opens local search and shared media.
- The voice composer holds the recording gesture while its controls replace the text field. Locked recordings can be paused, stopped, played back, discarded or sent. Voice messages show a waveform, playback position, speed and played state.
- The optional send and receive sounds are short local tones, with receive sounds suppressed for muted chats and blocked senders.
- The account profile link uses a local QR code and platform sharing. Photo capture and image paste use the attachment confirmation and preparation path.

## 13. V5 visual & performance refinements

- **Surface depth.** Light-mode received bubbles sit on white (`bubbleTheirs: #FFFFFF`) with a 1 dp `divider` border on the `#F7F6F2` canvas, while `surfaceRaised` (`#ECEAE2`) holds inputs, chips, and quoted previews. Floating menus declare elevation once through `YapElevation.layered` (no extra outline border) on `surface` in light mode and `surfaceRaised` in dark mode.
- **Reply quotes.** Quoted previews inside and above bubbles replace the left accent bar with a soft tinted rounded card (`YapRadius.sm`), a 0.75 dp full hairline border, a reply icon beside the sender name, and a 44 dp minimum tap height.
- **Bottom-right bubble metadata.** Text bubbles place `LinkText` and timestamp/receipt metadata inside a single `Wrap(alignment: WrapAlignment.end, crossAxisAlignment: WrapCrossAlignment.end)` so short lines stay on one row and multi-line messages tuck metadata into the bottom-right corner without `IntrinsicWidth` layout passes. Bubble entrances use compositor `FadeTransition` (`160 ms`, `YapMotion.enter`, 6 dp lift, no overshoot) and long-press lifts render with a transparent backdrop.
- **WebGL-safe `GlassBar` and GPU-pulsed `YapSkeleton`.** `GlassBar` uses a solid surface fallback on mobile/touch web and high-contrast modes to avoid WebGL `BackdropFilter` stalls, and `YapSkeleton` animates opacity on the compositor instead of repainting per-frame gradient sweeps.
- **Mobile web, media, and optimistic sends.** Mobile web pushes opaque history state when opening chats and resets viewport scroll when dismissing the Android keyboard; clipboard paste accepts animated GIFs without collapsing frames; optimistic messages show a `schedule` sending icon and limit their context menu to local copy/cancel actions until confirmed.
