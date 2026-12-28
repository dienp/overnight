---
name: Overnight
description: A macOS menu bar app that keeps a MacBook awake while coding agents work, then lets it sleep.
colors:
  night-a: "#1b1e41"
  night-b: "#3a316f"
  dusk-a: "#2a2d3b"
  dusk-b: "#3f4459"
  morning-a: "#4f3d70"
  morning-b: "#7a4b70"
  moon: "#f7d680"
  ink: "#23264f"
  sky-text: "#ffffff"
  sky-error: "#ffb8ad"
  brand: "#5856d6"
  brand-dark: "#5e5ce6"
  good: "#1d7a35"
  good-dark: "#30d158"
  warn: "#a35200"
  warn-dark: "#ff9f0a"
  bad: "#c41e14"
  bad-dark: "#ff7a72"
typography:
  status:
    fontFamily: "SF Pro, system-ui"
    fontSize: "18px"
    fontWeight: 600
  body:
    fontFamily: "SF Pro, system-ui"
    fontSize: "13px"
    fontWeight: 400
  detail:
    fontFamily: "SF Pro, system-ui"
    fontSize: "12px"
    fontWeight: 400
  caption:
    fontFamily: "SF Pro, system-ui"
    fontSize: "11px"
    fontWeight: 400
rounded:
  card: "8px"
  group: "10px"
  sky-button: "10px"
spacing:
  popover-width: "340px"
  popover-edge: "16px"
  popover-block: "14px"
  popover-gap: "12px"
  settings-width: "528px"
  settings-edge: "24px"
  settings-gap: "10px"
  sky-height: "92px"
components:
  sky:
    textColor: "{colors.sky-text}"
    padding: "14px 16px"
    width: "{spacing.popover-width}"
  sky-button:
    backgroundColor: "{colors.moon}"
    textColor: "{colors.ink}"
    rounded: "{rounded.sky-button}"
    height: "34px"
  notice-card:
    rounded: "{rounded.card}"
    padding: "9px 11px"
---

# Design system: Overnight

## Overview

Overnight looks like a part of macOS. It uses AppKit's own controls, fonts, focus rings and spacing, and follows the system's light and dark appearance. One thing is its own: the sky at the top of the popover. The moon rises when the Mac is kept awake and crosses to the stop time, and in the morning the sun is there. It says at a glance whether the Mac is being kept awake, and how much of the night is left.

The values here come from `Sources/Overnight/Sky.swift`, `Popover.swift`, `Views.swift` and `SettingsWindow.swift`. If they differ, the code is right. Sizes are in points, written as px.

## Colors

### The sky

A two-color gradient from the upper left to the lower right. It's the same in light and dark appearance, and controls on it use the dark appearance.

| State | Colors | When |
| --- | --- | --- |
| Night | `#1B1E41` to `#3A316F` | The Mac is being kept awake. The moon is lit and the stars are out. |
| Morning | `#4F3D70` to `#7A4B70` | The last run's summary is showing, with the sun low on the right. |
| Dusk | `#2A2D3B` to `#3F4459` | Everything else: off, or on while the Mac is free to sleep. The moon is dim. |

The moon, the sun, the line behind them and the main button are the app icon's gold, `#F7D680`. Titles are white, details are white at 78%, the times are white at 72%, and an error is `#FFB8AD`.

### Status colors

Each is a pair, for light and dark.

| Name | Light | Dark | Used for |
| --- | --- | --- | --- |
| `brand` | `#5856D6` | `#5E5CE6` | The cards that offer an update, a connection or auto-continue |
| `good` | `#1D7A35` | `#30D158` | working, finishing, in background; Connected; a meter that's far from its limit |
| `warn` | `#A35200` | `#FF9F0A` | asking you, needs approval, paused; a step left to do; Experimental; a meter close to its limit |
| `bad` | `#C41E14` | `#FF7A72` | stopped; something failed |

Everything else uses system colors: label, secondary label, link, separator. Cards for limits and low disk space are tinted with system orange or red.

**The sky rule.** Sky colors, and the gold, appear only in the sky at the top of the popover.

**The text-safe rule.** Status words use `good`, `warn` and `bad`, which are made for small text. The brighter system orange and red are for card tints only.

## Typography

The system font throughout. Hierarchy comes from size and weight.

- **18 semibold:** the status at the top of the popover.
- **13 regular:** session names and Settings controls. Settings headings and the readings in the tiles are 13 semibold.
- **12:** the line under the status, card titles (semibold), log entries.
- **11:** the times in the sky, card text, the tiles, the line under a session's name, session states (medium), notes in Settings, the footer.

## Layout

**Popover.** 340 wide and as tall as its content, never scrolling. From top to bottom:

1. The sky: 92 of moon, arc and times, then the status, one line of detail, the main button, and one small link (Sleep now, or Hide this summary). In the morning the facts of the night stand in columns.
2. The mode, then Stop at with its time.
3. Notices, only when there are any: an update, a limit, agents to connect, auto-continue that's off, low disk space.
4. Sessions, at most six. What needs you comes first, then what's working, then the rest.
5. Two tiles, Battery and Heat: the reading, a meter with a mark at the limit, and the limit in words. The heat limit counts only with the lid closed unless you change that, and its tile says which. They open the limits in Settings.
6. The footer: lid lock, and the gear that opens Settings.

Both halves pad 14 above and below and 16 at the sides. Blocks sit 12 apart, sessions 11.

**Settings.** A standard window with a toolbar of five tabs: General, Agents, Notifications, Storage, Log. 528 wide, as tall as the tab needs, with 24 at the sides. Rows that belong together share a group: a title above, one rounded ground, a separator between rows, and a note below when it needs one. On a screen too small for the tab, it scrolls.

What you look at every night is in the popover. What you set once is in Settings.

## Elevation & Depth

Flat. The popover and the window bring the system's own shadow. Nothing inside them has one.

## Shapes

Cards have 8 corners, groups and the sky's button 10. Every other control keeps the system's shape. The menu bar icons are 18 by 18 template images, so macOS colors them: a moon that's off, on, or on standby.

## Components

- **Main button:** 34 high and full width. Keep awake tonight is gold with `#23264F` text and answers to Return. Let it sleep is white at 13%. It's the only filled button in the app, and the only one that's drawn here: a system button turns gray in a window that isn't active, and its title couldn't be read on the sky.
- **Notice card:** the tint at 13%, padding 9 by 11, 4 between lines. A bold line says what it is, a second line says what to do, and a small button or link does it. A prompt is copied right there, and then the card says where to paste it.
- **Session row:** the name, then the agent and project under it, and the state at the right. A dot before it sends out a ring while there's work, is solid when the session waits, and hollow when it's done. The whole row is a button that brings the session's app to the front, and lights up under the pointer. The tooltip explains the state.
- **Meter:** 5 high, with a mark where the limit is. The number and the limit always stand next to it in words, so it never says anything by color alone.
- **Group:** the label color at 3.5%, a border at 7%.
- **Badge:** one word after a name, such as Experimental, in `warn`. The note below the group says what it means.
- **Links:** system link color, no border, 11 (12 on the sky).

Views that aren't system controls carry an accessibility role and label.

## Motion

Motion shows what changed. All of it is Core Animation, which the window server plays, so the app itself stays idle. It exists only while its view is on screen.

- **Turning it on:** the moon grows out of the horizon and its light spreads, in about a second. Turning it off dims it.
- **Opening the popover:** it fades in within 0.12 seconds, the moon settles into place, and the meters fill.
- **While it's open:** the stars, the moon's light and the rings of working sessions breathe slowly, at 24 frames a second.
- **When something changes:** the new content fades in over 0.2 seconds. So does a tab in Settings. The window takes its new height at once, because animating it costs about 100 MB.
- **Reduce Motion** stops everything that travels, grows or repeats. Fades stay.
- A view's own values are always the finished ones, and the animation only plays on top. If it doesn't run, nothing is missing.

## Do's and Don'ts

### Do:
- **Do** use the same words for a control everywhere: in the app, in notifications and in the guide.
- **Do** say what happened and what to do next. "Open it and send continue" helps more than "Session stopped".
- **Do** name the agent when it's known, and say "an agent" when it isn't.
- **Do** write sentence case in the popover ("Keep awake tonight"), and title case for buttons in Settings and the menu's commands ("Send a Test Alert", "Sleep Now").
- **Do** end a label with … when it needs another step first, such as "Connect…".
- **Do** show times in the user's 12- or 24-hour style.

### Don't:
- **Don't** name a session or project in a notification. It may show on a locked screen or a phone.
- **Don't** use technical words such as `pmset`, root or transcript when plain ones do. Where a command is the only fix, give the whole command.
- **Don't** add a second filled button to the popover.
- **Don't** draw a control that macOS already has.
- **Don't** show invented users, numbers or press.

## The guide

`docs/` is a web page with a look of its own: a night that moves from dusk to daylight as you scroll. Its colors and sizes are custom properties at the top of `docs/site.css`. The rules that matter:

- Use the system font, and set the name of a control in 600 weight (`.ui`), in the same words the app uses.
- Pictures are flat vector drawings inside a round window. The hero is the exception. Use no screenshots, code blocks or tables. Technical material lives in ARCHITECTURE.md and CONTRIBUTING.md.
- Each drawing plays once and rests on its last frame, so the page is complete without JavaScript or with reduced motion.
