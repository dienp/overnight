---
name: Overnight
description: A macOS menu bar app that keeps a MacBook awake while coding agents work, then lets it sleep.
colors:
  night-a: "#23264f"
  night-b: "#3a316f"
  dusk-a: "#2a2d3b"
  dusk-b: "#3f4459"
  morning-a: "#4f3d70"
  morning-b: "#6b4a7a"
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
    fontSize: "17px"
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
spacing:
  popover-width: "340px"
  popover-edge: "16px"
  popover-block: "14px"
  popover-gap: "12px"
  settings-width: "528px"
  settings-edge: "24px"
  settings-gap: "14px"
components:
  sky:
    textColor: "{colors.sky-text}"
    padding: "14px 16px"
    width: "{spacing.popover-width}"
  notice-card:
    rounded: "{rounded.card}"
    padding: "9px 11px"
---

# Design system: Overnight

## Overview

Overnight looks like a part of macOS. It uses AppKit's own controls, fonts, focus rings and spacing, and follows the system's light and dark appearance. One thing is its own: the strip of sky at the top of the popover, which says at a glance whether the Mac is being kept awake.

The values here come from `Sources/Overnight/Popover.swift`, `Views.swift` and `SettingsWindow.swift`. If they differ, the code is right. Sizes are in points, written as px.

## Colors

### The sky

A two-color gradient, drawn at -60 degrees from the upper left to the lower right. It's the same in light and dark appearance, and controls on it use the dark appearance.

| State | Colors | When |
| --- | --- | --- |
| Night | `#23264F` to `#3A316F` | The Mac is being kept awake. |
| Morning | `#4F3D70` to `#6B4A7A` | The last run's summary is showing. |
| Dusk | `#2A2D3B` to `#3F4459` | Everything else: off, or on while the Mac is free to sleep. |

Titles on it are white, details are white at 78%, and an error is `#FFB8AD`.

### Status colors

Each is a pair, for light and dark.

| Name | Light | Dark | Used for |
| --- | --- | --- | --- |
| `brand` | `#5856D6` | `#5E5CE6` | The Keep awake tonight button, the cards that offer an update or a connection |
| `good` | `#1D7A35` | `#30D158` | working, finishing, in background; Connected |
| `warn` | `#A35200` | `#FF9F0A` | asking you, needs approval, paused; a step left to do |
| `bad` | `#C41E14` | `#FF7A72` | stopped; something failed |

Everything else uses system colors: label, secondary label, link, separator. Cards for limits and low disk space are tinted with system orange or red.

**The sky rule.** Sky colors appear only behind the status at the top of the popover.

**The text-safe rule.** Status words use `good`, `warn` and `bad`, which are made for small text. The brighter system orange and red are for card tints only.

## Typography

The system font throughout. Hierarchy comes from size and weight.

- **17 semibold:** the status at the top of the popover.
- **13 regular:** session names and Settings controls. Settings headings are 13 semibold.
- **12:** the line under the status, card titles (semibold), log entries.
- **11:** card text, the line under a session's name, session states (medium), notes in Settings, the footer.

## Layout

**Popover.** 340 wide and as tall as its content, never scrolling. From top to bottom:

1. The sky: status, one line of detail, the main button, and one small link (Sleep now, or Hide this summary).
2. The mode, then Stop at with its time.
3. Notices, only when there are any: an update, a limit, agents to connect, low disk space.
4. Sessions, at most six. What needs you comes first, then what's working, then the rest.
5. The footer: battery, lid lock, and the gear that opens Settings.

Both halves pad 14 above and below and 16 at the sides. Blocks sit 12 apart, sessions 9.

**Settings.** A standard window with a toolbar of five tabs: General, Agents, Notifications, Storage, Log. 528 wide, as tall as the tab needs, with 24 at the sides and 14 between items. Separator lines divide groups.

What you look at every night is in the popover. What you set once is in Settings.

## Elevation & Depth

Flat. The popover and the window bring the system's own shadow. Nothing inside them has one.

## Shapes

Cards have 8 corners. Buttons, checkboxes and fields keep the system's shape. The menu bar icons are 18 by 18 template images, so macOS colors them: a moon that's off, on, or on standby.

## Components

- **Main button:** large and full width. Keep awake tonight is filled with `brand` and answers to Return. Let it sleep is a plain button. It's the only filled button in the app.
- **Notice card:** the tint at 13%, padding 9 by 11, 4 between lines. A bold line says what it is, a second line says what to do, and a small button or link does it.
- **Session row:** the name, then the agent and project under it, and the state at the right. The whole row is a button that brings the session's app to the front. The tooltip explains the state.
- **Links:** system link color, no border, 11 (12 on the sky).
- **No animation.** The popover and the Settings window appear at once.

Views that aren't system controls carry an accessibility role and label.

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
