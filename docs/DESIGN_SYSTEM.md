---
name: Yappitron
colors:
  canvas: "#F7F6F2"
  surface: "#FFFFFF"
  surface-raised: "#EFEDE6"
  text: "#1B1F1E"
  text-muted: "#5B635F"
  accent: "#0E6B63"
  bubble-mine: "#0E6B63"
  danger: "#B42318"
dark:
  canvas: "#121514"
  surface: "#1A1E1D"
  surface-raised: "#262D2B"
  text: "#E6EBE9"
  text-muted: "#A3ADA9"
  accent: "#5FD0BF"
  bubble-mine: "#1D5F58"
  danger: "#FF8A80"
---

# Design System: Yappitron

The source of truth for how Yappitron looks. Tokens live in `app/lib/src/ui/theme/`
(`tokens.dart`, `spacing.dart`, `typography.dart`, `breakpoints.dart`, `theme.dart`, `widgets.dart`).
When this document and the code disagree, fix the code or update this file in the same change.

## 0. Current state (extracted from source, before this redesign)

Derived from `app/lib/src/ui/app.dart` and the screens:

- Theme was `ColorScheme.fromSeed(0xFF0F766E)` with Material 3 defaults and `OutlineInputBorder`.
  No custom type, radii, spacing or component themes.
- Screens read colours through `colorScheme`, and dim text with `withValues(alpha: 0.75)`.
  Monospace is written inline for recovery keys.
- Spacing is literal numbers (8, 12, 16, 24). Radii come from Material defaults.
- Typing indicator is italic primary-coloured text in the chat list.

The new system keeps the teal family (more muted, with a readable dark-mode accent) and moves
every value into named tokens.

## 1. Visual Theme & Atmosphere

Calm and private. The app should feel like a well-lit room with good paper: warm off-white
grounds, deep teal for the one accent, plenty of air, and text that is easy to read for a long time.
Density is balanced: a chat list should show about six to eight rows on a phone without feeling
cramped. Motion is short and quiet. Nothing bounces, and nothing moves to show off.

Principles:

1. **Readable first.** Every text pair meets WCAG AA (4.5:1). Large text and icons meet 3:1.
2. **One accent.** Teal marks action, focus and your own messages. Nothing else is coloured
   for decoration.
3. **Flat by default.** Structure comes from tone and hairlines. Shadows appear only on sheets,
   dialogs and snackbars.
4. **Same look everywhere.** Phone, tablet, web and desktop share tokens. Layout changes, not styles.
5. **Plain copy.** Labels say what happens. See section 11.
6. **Respect the user's settings.** Reduced motion, larger text and high contrast must not break a screen.

## 2. Colour

Every colour is a `YapColors` token. Use `context.yap.<token>`, never a hex literal in a screen.
Each theme has its own values. Dark uses off-black, never pure black.

### Surfaces

| Token | Light | Dark | Role |
|:---|:---|:---|:---|
| `canvas` | `#F7F6F2` | `#121514` | Page ground behind lists and screens |
| `surface` | `#FFFFFF` | `#1A1E1D` | Cards, sheets, dialogs, app bar on tablet |
| `surfaceRaised` | `#EFEDE6` | `#262D2B` | Bubbles from others, input fills, chips |
| `border` | `#7D8580` | `#6F7A76` | Control edges: input outlines, switch tracks (3:1) |
| `divider` | `#E3E0D8` | `#2C3431` | Hairlines between rows and inside cards (decorative) |
| `scrim` | `#000000` at 40% | `#000000` at 60% | Modal barrier |

### Text

| Token | Light | Dark | Role |
|:---|:---|:---|:---|
| `text` | `#1B1F1E` | `#E6EBE9` | Body, titles, message text |
| `textMuted` | `#5B635F` | `#A3ADA9` | Timestamps, helper text, secondary labels |

### Accent

| Token | Light | Dark | Role |
|:---|:---|:---|:---|
| `accent` | `#0E6B63` | `#5FD0BF` | Primary buttons, links, focus ring, switch on, selected nav |
| `onAccent` | `#FFFFFF` | `#00302A` | Text and icons on `accent` |
| `accentSoft` | `#CFEDE7` | `#0F4A43` | Nav indicator, selected chip, highlighted row |
| `onAccentSoft` | `#05302B` | `#C9F2EA` | Text on `accentSoft` |

### Bubbles

| Token | Light | Dark | Role |
|:---|:---|:---|:---|
| `bubbleMine` | `#0E6B63` | `#1D5F58` | Your messages |
| `onBubbleMine` | `#FFFFFF` | `#F2FBF9` | Text on your bubbles |
| `bubbleTheirs` | `#EFEDE6` | `#262D2B` | Other people's messages |
| `onBubbleTheirs` | `#1B1F1E` | `#E6EBE9` | Text on their bubbles |

### Status

| Token | Light | Dark | On |
|:---|:---|:---|:---|
| `success` | `#1F7A3D` | `#7BD69A` | `onSuccess` `#FFFFFF` / `#0B2414` |
| `warning` | `#8A5A00` | `#F5C36B` | `onWarning` `#FFFFFF` / `#2A1D00` |
| `danger` | `#B42318` | `#FF8A80` | `onDanger` `#FFFFFF` / `#3A0A06` |

Status colours mark things like a failed send ("Not sent. Tap to try again."). Never use colour alone:
pair it with an icon and a word.

### Group members

Ten colours per brightness, chosen so each reads at 4.5:1 on `surface`, `canvas` and
`bubbleTheirs`. Each username maps to one slot with `memberColorFor(colors, name)`, using FNV-1a
over the UTF-8 bytes (`fnv1a32`). The mapping is the same on every device and platform. Do not
use `String.hashCode`, which can differ between builds.

| # | Light | Dark | Name (informal) |
|:---|:---|:---|:---|
| 0 | `#9A3412` | `#FDA772` | rust / apricot |
| 1 | `#855A00` | `#E8C25A` | ochre / butter |
| 2 | `#4D6B12` | `#A6D36E` | olive / lime |
| 3 | `#1E7A3C` | `#6FD08C` | green / mint |
| 4 | `#00717F` | `#5ED3E4` | teal / sky |
| 5 | `#1D4ED8` | `#7DB4FF` | blue / cornflower |
| 6 | `#4338CA` | `#A9A6FF` | indigo / periwinkle |
| 7 | `#7E22CE` | `#CFA2FF` | violet / lilac |
| 8 | `#A21CAF` | `#F28BD8` | plum / orchid |
| 9 | `#BE123C` | `#FF94A6` | rose / coral |

Avatars use the member colour as the fill and black or white as the initial, whichever contrasts
more (`onColorFor`). The light and dark sets are chosen separately for each theme.

### Contrast (computed from the token values)

| Pair | Light | Dark |
|:---|:---|:---|
| text on canvas | 15.40 | 15.24 |
| text on surface | 16.65 | 13.97 |
| text on surfaceRaised | 14.21 | 11.67 |
| textMuted on canvas | 5.72 | 7.97 |
| textMuted on surface | 6.19 | 7.30 |
| textMuted on surfaceRaised | 5.28 | 6.10 |
| accent on canvas | 5.88 | 9.85 |
| onAccent on accent | 6.36 | 7.73 |
| onAccentSoft on accentSoft | 11.56 | 8.35 |
| onBubbleMine on bubbleMine | 6.36 | 7.05 |
| onBubbleTheirs on bubbleTheirs | 14.21 | 11.67 |
| success / warning / danger on surface | 5.37 / 5.93 / 6.57 (on white) | 9.56 / 10.34 / 7.37 (on surface) |
| border on surface, canvas, raised | 3.79, 3.51, 3.24 | 3.79, 4.13, 3.16 |

The member palette is checked in `app/test/theme_test.dart`, which fails if any pair drops below
4.5:1.

## 3. Typography

System sans-serif (the platform face). No web fonts are downloaded at runtime. Hierarchy comes
from size, weight, tracking and line height. Body text never goes below 14 logical pixels.

| Style | Size / line height | Weight | Tracking | Use |
|:---|:---|:---|:---|:---|
| `displaySmall` | 28 / 1.2 | 600 | -0.4 | Empty-screen hero text (rare) |
| `headlineMedium` | 24 / 1.25 | 600 | -0.3 | Auth and onboarding titles |
| `headlineSmall` | 20 / 1.3 | 600 | -0.2 | Screen titles on wide layouts, dialog titles |
| `titleLarge` | 18 / 1.3 | 600 | -0.1 | App bar titles |
| `titleMedium` | 16 / 1.35 | 600 | 0 | Chat and contact names, empty-state titles |
| `titleSmall` | 14 / 1.35 | 600 | 0.1 | Section-level emphasis |
| `bodyLarge` | 16 / 1.5 | 400 | 0 | List row titles, longer messages on wide screens |
| `bodyMedium` | 15 / 1.5 | 400 | 0 | Message text, field text |
| `bodySmall` | 14 / 1.45 | 400 | 0 | Helper text, subtitles (muted) |
| `labelLarge` | 15 / 1.3 | 600 | 0.1 | Buttons |
| `labelMedium` | 14 / 1.3 | 500 | 0.1 | Section headers, chips, nav labels |
| `labelSmall` | 12 / 1.3 | 500 | 0.2 | Timestamps, badges, nav labels on phones |

Rules:
- Use `FontFeature.tabularFigures()` wherever digits line up (times, unread counts, key codes).
- Recovery keys, link codes and device ids use `yapMonoStyle` (monospace, 15 / 1.5, tabular).
- Message text wraps at about 65 characters on wide screens. The chat column caps at 760dp.
- Sentence case everywhere. No all-caps labels.
- Honour the system text scale. Nothing may clip at 200%: rows grow, text wraps.

## 4. Spacing

4-point base (`YapSpace`). Use these names, not raw numbers.

| Token | dp | Typical use |
|:---|:---|:---|
| `xxs` | 2 | Icon-to-label nudges |
| `xs` | 4 | Stack gap inside a row |
| `sm` | 8 | Between related lines (title and subtitle) |
| `md` | 12 | Bubble padding inside groups, chip gaps |
| `lg` | 16 | Side gutter on phones, card padding |
| `xl` | 24 | Section spacing, empty-state padding, gutter on wide screens |
| `xxl` | 32 | Between major blocks on settings and auth |
| `xxxl` | 48 | Hero spacing on auth screens (rare) |

Gutters: `gutter` 16 on phones, `gutterWide` 24 from 600dp up. Minimum tap target: `tapTarget` 48.

## 5. Radii

| Token | dp | Use |
|:---|:---|:---|
| `xs` | 6 | Bubble tail corner, small badges |
| `sm` | 10 | Buttons, input fields, snackbars |
| `md` | 14 | Cards and attachment tiles (`cardRadius`) |
| `lg` | 20 | Dialogs and bottom sheets (`sheetRadius` on top corners) |
| `bubble` | 18 | Message bubble body |
| `pill` | 999 | Badges, chips, avatars |

Message bubbles round all corners at 18. The corner on the speaker's side (bottom-right for you,
bottom-left for others) is 6, so the bubble points to its sender without a drawn tail.

## 6. Elevation

Flat is the default. Surface tone and a 1dp `divider` do the work.

| Level | Value | Used on |
|:---|:---|:---|
| flat | 0 | Cards, list rows, app bar, navigation bar |
| raised | 1 | Floating action buttons, pinned notices (use sparingly) |
| overlay | 3 | Dialogs, bottom sheets, snackbars, menus |

Surface tint is disabled (`surfaceTintColor` transparent). Do not add coloured glows.

## 7. Motion

| Token | Duration | Use |
|:---|:---|:---|
| `fast` | 120 ms | Press feedback, switch thumb, badge pop |
| `medium` | 200 ms | Bubble arrival, sheet and dialog enter, list reorder |
| `slow` | 320 ms | Two-pane transitions on rotation or resize |

Curves: `enter` = easeOutCubic (things arriving), `exit` = easeInCubic (things leaving),
`standard` = easeInOutCubic (moving between two places). No springs, no looping animations on
resting screens, and no animation longer than 320 ms.

Reduced motion: always wrap durations with `YapMotion.duration(context, d)`. It returns
`Duration.zero` when the platform asks for reduced motion (`MediaQuery.disableAnimationsOf`).
Crossfades stay; slides and scales become instant.

Typing indicator: three dots that fade in turn, 120 ms each, stopped entirely under reduced motion
(the dots then show as static text "typing").

## 8. Iconography

- Material Icons, outlined variants (`Icons.*_outlined`) for resting states, filled variants only
  for selected navigation items.
- 24dp in lists and app bars, 20dp inside dense rows, 48dp only for empty-state heroes.
- Icons always carry a tooltip or a semantics label. An icon alone never names an action without one.
- Never use emoji as icons, decoration or section markers.

## 9. Components

### Message bubble (1:1 and group)

- 1:1: your bubble on `bubbleMine`, right-aligned, max width 75% of the column. Their bubble on
  `bubbleTheirs`, left-aligned, same max width. Padding 12 horizontal, 8 vertical. Timestamp below,
  `labelSmall`, muted, right-aligned on your bubbles.
- Group: the first message in a run from one sender shows the sender's name above their bubble,
  `labelMedium` in that sender's member colour (light or dark set), with a 28dp avatar at the left
  edge. Consecutive messages from the same sender stack with `xxs` spacing and no name.
- Your messages never show a name in a 1:1; in a group they show none either.
- Text inside a bubble inherits `onBubbleMine` or `onBubbleTheirs` (`YapBubble` sets it).
- Read and delivered marks sit beside the timestamp in `textMuted`, with a text label for screen readers.
- Long words break; links use `accent` and underline.

### Chat list row

- Height 72 with one line of preview, 80 with two. Leading 40dp avatar (group avatars are the
  group's image or a 2x2 of member avatars).
- Title `titleMedium`, preview `bodySmall` muted, timestamp `labelSmall` at the trailing edge.
- Unread: the row title becomes `titleSmall` in `text`, and a `PillBadge` with the count on
  `accent`. Typing: the preview text becomes "typing..." in `accent`.
- Selected row (two-pane): `accentSoft` background, no border.
- Whole row is the tap target. Swipe actions are optional and always have a button equivalent.

### Composer

- Input field on `surfaceRaised`, radius 10, min height 48, grows to five lines, then scrolls.
- Attach button left (48dp), send button right (48dp, `accent`, disabled as `surfaceRaised` with
  `textMuted` icon when empty).
- Placeholder in `textMuted`, for example "Message".
- The composer shows no typing indicator of its own. Others see your typing from the chat.

### Typing indicator

- In a chat, a row above the composer: small muted avatar (28dp) and three 6dp dots in `textMuted`.
- In the list, the preview text (see chat list row).
- Never shows the draft text unless the sender chose preview mode.

### Attachment cards

- File card: `YapCard` with a 40dp tinted icon tile (`accentSoft` / `onAccentSoft`), file name in
  `titleSmall` (max 2 lines, ellipsis), size in `bodySmall` muted, and a download icon button at 48dp.
- Image: rounded 14 (`md`), `BoxFit.cover` in its box, aspect ratio from the file, max width 280dp in
  bubbles. Placeholder is `surfaceRaised` with a centred icon until the image loads.
- Image and video are never auto-played; a tap opens the viewer.

### Link card

- `YapCard` with the preview image (if any) on top at 16:9, then site name `labelSmall` in `accent`,
  title `titleSmall` (2 lines), description `bodySmall` muted (3 lines).
- Without a preview, the card shows the bare URL as a link in `accent` and nothing else.

### Video card

- 16:9 poster with a centred 48dp play button on a 60% `scrim`, duration `labelSmall` in a `PillBadge`
  at the bottom-left, file name and size below the poster.

### Text and markdown preview card

- `YapCard` with a 2-line excerpt in a monospace or body style (`bodySmall`), a "Show more" text
  button, and a file-type label `labelSmall` in `textMuted`. Full view opens in a page, not a sheet.

### Call screen controls

- Full-bleed `canvas` background, participant tiles in `surface` with radius 14.
- Control bar at the bottom: five 56dp round buttons (mic, camera, screen share, speaker, end call).
  Default state `surfaceRaised` with `text` icon. Active state `accent` with `onAccent`. End call uses
  `danger` with `onDanger`.
- Each button has a text label on wide screens and a tooltip everywhere; labels say what the button
  does next ("Mute" or "Unmute").
- Connection problems show as a `warning` banner under the status bar, with a sentence that says what
  to do.

### Settings rows and toggles

- `YapSettingsTile` for navigation rows: 56dp minimum, leading icon (24dp, `textMuted`), title
  `bodyLarge`, optional subtitle `bodySmall` muted, trailing chevron.
- `YapSwitchTile` for toggles: whole row toggles. Switch on `accent` with `onAccent` thumb, off in
  `surfaceRaised` with a `border` outline (3:1).
- Group rows under a `YapSectionHeader` on a `surface` card with `divider` between rows.
- Destructive rows use `danger` text and icon, and ask for confirmation in a dialog.

### Empty states

- `YapEmptyState`: 48dp muted icon, title `titleMedium`, one or two sentences that say what
  will appear and how to start, optional button. Centred, max width 360.
- Example: title "No chats yet", message "Start one with the button below, or wait for a
  link from a friend.", action "New chat".

### Dialogs

- Radius 20, `surface`, overlay elevation. Title `headlineSmall`, body `bodyMedium`.
- Actions: cancel as text button on the left, confirm as `FilledButton` on the right. Destructive
  confirmations use `danger` for the confirm button.
- On phones, dialogs fill the width minus the 16dp gutter.

### Bottom sheets

- Radius 20 on top corners, `surface`, drag handle shown (`showDragHandle`).
- Rows are 56dp list tiles. The sheet closes on scrim tap and on swipe; the close action is a
  visible control when the sheet has a decision to make.

### Buttons, fields, snackbars

- `FilledButton`: `accent`, 48dp min height, radius 10, label `labelLarge`.
- Text buttons and outlined buttons use the Material defaults with `accent` foreground.
- Input fields: `surfaceRaised` fill, 1dp `border` outline, 2dp `accent` outline on focus, helper
  text `bodySmall` muted, error text in `danger` with a leading icon.
- Snackbars: inverse surface, floating, radius 10. One action at most, and it is a word ("Undo").

### Avatars and badges

- `YapAvatar` sizes: 28 (inline), 40 (lists), 56 (headers). Fill is the member colour, initial is
  black or white by contrast. Screen readers read the name.
- `PillBadge`: unread counts, states. Background `accent` by default.

## 10. Layout and responsive rules

Classes (`ScreenClass`, from `MediaQuery.sizeOf`):

| Class | Width | Layout |
|:---|:---|:---|
| compact | under 600dp | Single column. Chat list and chat are separate screens. Gutter 16. |
| medium | 600 to 839dp | Single column, centred content up to 640dp. Gutter 24. |
| expanded | 840dp and up | Two panes: list 360dp on the left, chat on the right. Chat column max 760dp, centred. |

- Use `Adaptive(compact:, medium:, expanded:)` to pick a layout. A missing slot falls back to the
  next smaller class.
- Max content widths: `maxContentWidth` 640 for settings, auth and device lists; `maxChatWidth` 760
  for conversations. Center them in their pane.
- No horizontal scrolling on any screen at any width. Tables and code may scroll inside their own box.
- Vertical rhythm: section gaps are `xl` (24) on phones and `xxl` (32) on wide screens.
- Rotation and window resize keep the open chat and scroll position.

## 11. Accessibility and copy

- Tap and click targets are at least 48 x 48dp, including icon buttons and list rows.
- Focus: every focusable control shows a 2dp `accent` outline or a 16% `accent` highlight
  (`focusColor`). Focus order follows reading order. Do not remove focus indicators.
- Semantics: every icon button has a tooltip or `semanticLabel`. Avatars and status dots are labelled
  by the name or the status in words ("Read", "Sending", "Not sent"). Decorative images are
  excluded from semantics.
- Live updates (new message, typing, call state) use `Semantics(liveRegion: true)` only for status
  text that matters, not for every message.
- Colour is never the only signal. Error states have an icon and a sentence.
- Reduced motion, high-contrast system settings and 200% text scale all work (see sections 3 and 7).

Copy rules, applied to every string (the copy file is planned in `docs/V2_PLAN.md`):

- Short, plain sentences. Name the action: "Send", "Delete this chat". Avoid vague labels such as "Proceed".
- Errors say what went wrong and what to do next, without apology filler.
- No exclamation marks in product copy. No marketing words.
- Run new user-facing text through the `humanizer` pass before merging.

## 12. Usage in code

```dart
MaterialApp(
  theme: yapTheme(Brightness.light),
  darkTheme: yapTheme(Brightness.dark),
);

// In a screen
final c = context.yap;
Container(
  padding: const EdgeInsets.all(YapSpace.lg),
  decoration: BoxDecoration(color: c.surface, borderRadius: YapRadius.cardRadius),
  child: Text('Sam is typing', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: c.textMuted)),
);

// Group sender
YapAvatar(name: 'sam'); // same colour on every device
```

Widgets in `widgets.dart` take their text as parameters. Screens pass strings in from the copy file (`app/lib/src/ui/strings.dart`, planned in `docs/V2_PLAN.md`).
