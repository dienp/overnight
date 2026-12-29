# Product

<!-- impeccable:product-schema 1 -->

## Platform

macos

A native Swift and AppKit menu bar app, with two small C programs beside it: the hook the agents run and the root helper. It uses system controls, the system font, and light and dark appearance. The public guide in `docs/` is the only web page.

## Users

People who run coding agents on a MacBook (Claude Code, Codex, Grok Build, Cursor), in a terminal or in the agent's own app, and leave them working on long tasks overnight or while away. They want to close the lid and walk off knowing that the Mac stays awake exactly as long as there's work, that it won't drain the battery or overheat, and that in the morning they can see what happened and what needs them.

Overnight is meant for public release, so copy and flows must not assume the reader knows how the app was built, what `pmset` is, or what a hook is.

## Product Purpose

Close the lid. Your agents keep working.

Overnight keeps a MacBook awake with the lid closed while agents work, then lets it sleep again when the work is done, the battery runs low, the Mac gets too hot, or the stop time comes.

A good night: the agents finish; the Mac sleeps once nothing is left to do; the battery and temperature stay within the user's limits; and the morning summary says what happened. If an agent stopped or needs the user, Overnight says so and says what to do.

## Positioning

Overnight knows what the agents are doing because they tell it, through their own lifecycle hooks. It holds the Mac awake while a session works, and lets go when every session is done, waiting for the user, paused or stopped. It treats every agent the same way: what it says and offers works with any of them, and it names one only where that agent's own settings are the subject. Codex, Grok Build and Cursor are marked **Experimental**, because support for them is newer and less tested than for Claude Code. It does this with one admin password per night and nothing installed system-wide.

## Operating Context

- Used twice a day: in the evening before closing the lid (turn it on, check the settings), and in the morning (read the summary, answer sessions that wait).
- Lives in the menu bar with no Dock icon. A left click opens the popover, 340 points wide and as tall as its content, which closes when you click elsewhere. A right click opens the menu. Everything that's set once is in the Settings window.
- The user connects each agent once, in Settings › Agents. Codex also asks them to trust the hook.
- Usage limits stop sessions until a reset time. Only Claude Code goes on by itself after the reset, and only if auto-continue is on. Overnight checks that by itself.
- Uses macOS notifications for anything the user should know while away from the popover.

## Capabilities and Constraints

Capabilities today:
- Keep awake with the lid closed, in two modes: **While agents work** and **All night**. Each has an optional **Stop at** time.
- Guards: battery (sleep below 10% by default), heat (only while the lid is closed, unless you turn that off: sleep at 45 °C by default, from 38 to 55 °C or no limit), and stop time. The popover shows both readings next to their limits. Heat is measured at the battery, because that's the part it harms. The root helper also has its own failsafe at 8% battery.
- Connections for Claude Code, Codex, Grok Build in the terminal, and the Grok Build app together with Cursor. The last one reports starts, ends and errors of turns, but not questions or approvals.
- With no agent connected, Overnight can only stay awake until the stop time or until the user stops it. The popover says so and offers a **Connect…** button. With some connected, it points out one that's on the Mac but isn't, until the user connects it or says they don't use it.
- A session list, up to six, with what needs the user first. Clicking one brings its app to the front.
- Usage limits: a paused session counts as not working, so in While agents work the Mac doesn't stay up for a reset. Overnight says so if Claude didn't continue. While Claude is connected, it checks whether auto-continue is on, and only if it isn't does it offer a prompt that has any agent fix it. Without Claude connected it says nothing about it.
- Notifications: nine kinds, each with its own Mac and Phone switch, all on by default. With many sessions they stay few: at the Mac, questions only show as a number next to the moon. While the user is away, one notification sums up all sessions, at once and then after 10, 30 and every 60 minutes if there's news, and once more before the Mac sleeps. A new one takes the place of the last. They're short (a title of a few words and one line) and name no agent, session or project.
- Morning summary: the top of the popover shows the last run for up to 16 hours after it ended: its times, how it ended, how long agents worked, how long the Mac was held awake, and the battery change.
- Outside changes: if something else turns sleep back on mid-hold, the helper puts the hold back within about 30 seconds and the user is told. If something turns sleep off outside a run, the user is told, and the popover says how to turn it back on.
- Storage: a free-space warning, a measure of common space hogs, and a fixed prompt to copy into any agent, which lists what it found and asks before it deletes anything.
- Log: a summary of the last run and a timeline of the last 48 hours.
- Phone alerts through ntfy: the notifications the user picks for the phone, sent only while they're away by default (lid closed without an external display, or no input for 5 minutes). Claude's own phone push needs Remote Control, which organizations can turn off (the author's has), so Overnight doesn't rely on it.
- Updates: checks GitHub every 6 hours, says when a version is out, and installs it from the popover's **Update** button. During a run the button is **Stop and Update**: the run goes on through the download, ends once the new version is in place, and the new app opens its popover to start again from. **Install updates automatically** is off by default and never ends a run.

Binding constraints (confirmed):
- **No permanent root.** Never install sudoers rules, launch daemons or anything system-wide. A root helper is started through the macOS admin prompt, once per run, and exits when released or when the app quits.
- **Never deletes the user's files.** Cleanup is a prompt for the user's own agent, which has to ask first.
- **Changes an agent's settings only on the user's click**, keeps the rest of the file as it is, saves a copy first, and can take its hooks out again.
- **Never stores prompts or replies.** The hook drops them as it reads. Notifications never name an agent, session or project.
- **Never holds an agent up.** The hook takes about 2 ms and can't block a turn.
- **Stays light.** Nothing polls, and animations run in the window server. Running all night costs next to nothing, and views exist only while they're on screen.
- **macOS only.**
- **The Mac's safety comes first.** When goals conflict, the battery and heat guards win, even if an agent is mid-task.

Terminology (use consistently):
- *agent* for the product that works, *session* for one conversation with it. In the app, name the agent when it's known. In notifications, don't.
- *connected* for an agent that reports to Overnight.
- Session states, in the words of the list: *working*, *finishing*, *in background*, *asking you*, *needs approval*, *paused*, *stopped*. A finished session shows the time it finished.
- *paused* means a usage limit that should end by itself. *stopped* means it needs the user to go on.
- *continue*, matching Claude's own **Auto-continue**.
- **Keep awake tonight** / **Let it sleep** for the main action.
- **Sleep now** sleeps the Mac once during a run. The run carries on when the user is back.

Open decisions:
- Distribution: releases are built and published automatically on every push to main that changes the app. The workflow signs them with a Developer ID and notarizes them once the Apple signing secrets are set. Until then they're ad-hoc signed and users approve the first open in Privacy & Security. Still open: setting those secrets, and the minimum macOS version (currently 12).
- A license for the public repository (none chosen yet).
- First run: the popover opens by itself once and offers to connect agents. Whether people need more than that is untested.
- Phone alerts: whether to support private ntfy servers that need an access token (it would belong in the Keychain), and whether to offer other services such as Pushover.
- An accessibility standard. The app uses system controls and labels its custom views for VoiceOver. Nothing formal has been decided.
- Cursor's name: its sessions say Cursor in the list, but Grok in notifications and status lines.

## Brand Commitments

- Name: **Overnight**.
- Line: "Close the lid. Your agents keep working."
- Existing assets: the crescent-moon-and-star menu bar icons (off, standby, on) and app icon, drawn by `scripts/make-icons.py`.

## Evidence on Hand

- On the author's Mac, across 101 usage-limit stops, Claude continued by itself 4 times; the user restarted 68 by hand, and 29 never continued. This is the problem the usage-limit features address. Analysed from local transcripts, October 2026.
- Resource use on the author's Mac (Apple silicon, macOS 26), December 2026: the app is about 2 MB on disk with Apple silicon and Intel together, where version 0.1 was 14 MB. Idle memory is about 10 MB, where it was 31 to 33 MB, 20 to 24 MB once the popover has been opened, and 34 to 41 MB once every Settings tab has. Idle CPU is next to nothing, where 0.1 used about 0.7% of a core all day. The hook takes about 2 ms per event, and the root helper uses about 1.5 MB.
- Subscribing by QR code doesn't work on iPhone. On 30 October 2026, the author scanned QR codes of `ntfy://ntfy.sh/<topic>` (with and without `?display=`) with the iPhone Camera. The Camera read both and said "No usable data found", meaning no iPhone app handles `ntfy://` links. ntfy documents these links for its Android app only. Subscribing on iPhone stays **Copy Topic Name** plus Universal Clipboard.
- No users, testimonials, reviews or press exist. Do not invent any.

## Product Principles

1. **Safety before throughput.** The Mac's battery and temperature limits are never traded for more agent time.
2. **Least privilege, for the shortest time.** Ask for root once a night, hold it only as long as needed, and leave nothing behind.
3. **Hands off the user's files.** Overnight observes and reports; the agents, supervised by the user, act.
4. **Light enough to forget.** An all-night companion must cost close to nothing to run.
5. **Say what to do, not just what happened.** Every warning names the next step in plain words, in the same terms the agent uses.
