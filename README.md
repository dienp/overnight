# Overnight

Close the lid. Your agents keep working.

Overnight is a macOS menu bar app that keeps a MacBook awake with the lid closed while your coding agents work: Claude Code, Codex and Grok Build. It lets the Mac sleep again once they're done or waiting for you, the battery runs low, the Mac gets too hot, or your stop time comes.

**[Read the guide](https://dienp.github.io/overnight/)**

<p align="center">
  <img src="docs/assets/popover-armed.png" width="340" alt="The Overnight popover keeping the Mac awake while Claude, Codex and Grok work">
</p>

## Install

[Download the latest version](https://github.com/dienp/overnight/releases/latest/download/Overnight-macos.zip), open the zip and move Overnight to your Applications folder. It runs on macOS 12 or later, on Apple silicon and Intel Macs.

Overnight isn't notarized by Apple yet. The first time you open it, go to System Settings › Privacy & Security and click Open Anyway.

After that, Overnight opens when you log in and tells you when a new version is out. It installs one only when you click Update, or by itself if you turn on Install updates automatically. Both are in Settings › General. During a run the button says Stop and Update: it ends the run, updates, and opens again so you can start the next one.

## Connect your agents

Overnight knows when an agent is working because the agent tells it. You turn that on once for each agent:

1. Click the moon in the menu bar and press Connect… to open Settings › Agents.
2. Press Connect next to each agent you use.
3. Codex needs one more step, because it asks before it runs new hooks. Type `/hooks` in Codex, or open Settings > Hooks in its app, and trust Overnight's.

Then press Keep awake tonight and close the lid.

If you're updating from version 0.1, connect your agents once. The old version didn't need this.

| In Settings › Agents | What Overnight can tell |
| --- | --- |
| Claude Code, in Terminal and in the Claude app | Working, done, asking you, needs approval, usage limits |
| Codex, in Terminal and in its app (experimental) | The same |
| Grok Build in the terminal (experimental) | The same |
| Grok Build app and Cursor (experimental) | Working, done and errors. It doesn't report questions or approvals, so a session waiting for you looks like it's working. |

Experimental means that support is newer and less tested. Now and then a session may show the wrong state.

With no agent connected, Overnight still works, but it can only keep the Mac awake until your stop time or until you stop it.

## How it works

Only an administrator can keep a MacBook awake with its lid closed, so Overnight asks for your password once a night and starts a small helper. The helper turns normal sleep back on and exits when the night ends or you quit Overnight. Nothing is installed system-wide.

Connecting an agent adds hooks to that agent's own settings file. A hook is a command the agent runs when something happens, such as a turn starting or ending. Overnight's hook writes down which session it was and what happened. It never writes down your prompts or the agent's replies.

The Mac also sleeps when the battery drops below 10%, or reaches 45 °C while the lid is closed. The popover shows both readings, and you can change both limits in Settings › General, or have the heat limit count with the lid open too. [ARCHITECTURE.md](ARCHITECTURE.md) has the details.

A Mac kept awake in a bag gets hot, so leave it somewhere with airflow.

## Uninstall

1. In Settings › Agents, press Disconnect next to each connected agent. This takes Overnight's hooks out of the agents' settings.
2. In Settings › General, turn off Open at login.
3. Right-click the moon and choose Quit Overnight.
4. Delete Overnight from Applications, and the folder `~/Library/Application Support/dev.local.overnight`.
5. Close the agent sessions that were open, then delete the folder `~/.overnight`.

If you deleted the app first, your agents keep running a small leftover program, `~/.overnight/hook`. It writes a small file for each session that nothing reads, and does no harm. The easiest way to remove it is to install Overnight again and follow the steps above. [ARCHITECTURE.md](ARCHITECTURE.md#removing-it-by-hand) explains how to do it by hand.

## Contributing

Report a problem through [GitHub issues](https://github.com/dienp/overnight/issues), or right-click the moon and choose Report a Problem…. To build Overnight yourself, see [CONTRIBUTING.md](CONTRIBUTING.md).
