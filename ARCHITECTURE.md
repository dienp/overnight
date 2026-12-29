# How Overnight works

The technical side of Overnight: how it keeps the Mac awake with the lid closed, how it knows what your agents are doing, and what it keeps on disk. For using it, see [the guide](https://dienp.github.io/overnight/). To build it, see [CONTRIBUTING.md](CONTRIBUTING.md).

Overnight is three programs in one app bundle:

| Program | Language | What it does |
| --- | --- | --- |
| `overnight` | Swift, AppKit | The menu bar icon, the popover and the Settings window. Decides whether the Mac stays awake. |
| `overnight-hook` | C | Run by the agents when something happens. Writes one small file and exits. |
| `overnight-helper` | C | Runs as root while a night lasts. Turns sleep off and on. |

## Keeping the lid closed

Only root can stop a MacBook from sleeping when its lid closes (`pmset -a disablesleep 1`). When you press Keep awake tonight, macOS asks for your password once and Overnight starts [the helper](Sources/helper/main.c). For the rest of the night the app steers it through empty files in `~/Library/Application Support/dev.local.overnight/ctl/`:

| File | Meaning |
| --- | --- |
| `hold` | While it exists, the helper keeps the Mac awake. |
| `release` | The helper turns normal sleep back on and exits. |
| `sleep` | The helper deletes it and puts the Mac to sleep once. |
| `desk` | The Mac is plugged in and has a display of its own, so letting go of the hold with the lid closed doesn't put it to sleep. |
| `reapplied` | Made by the helper when something else turned sleep back on during a hold and it had to put the hold back. |
| `failsafe` | Made by the helper when a low battery made it drop the hold. |

The helper waits for the kernel to say that the folder changed, that the app exited or that a signal arrived. While it holds, it also checks the battery and the sleep setting every 30 seconds. It lets the Mac sleep by itself at 8% battery, even if the app is stuck.

However it stops, the helper turns normal sleep back on (`disablesleep 0`). It doesn't restore the value it found, because that could be a hold an earlier helper never undid. It stops when it's told to, when the app quits or crashes, when its folder disappears, and when you log out or shut down. If `pmset` fails, it keeps trying until sleep is back on.

When the hold ends with the lid closed, the helper puts the Mac to sleep right away, as closing the lid would have.

The app belongs to you, so another program of yours could swap the helper inside it before root runs it. Overnight notes the helper's SHA-256 hash when it opens. The command that you approve with your password copies the helper to a folder in `/var/run` that only root can write to, compares the copy with that hash, and runs the copy. The helper deletes the copy as soon as it runs. This guards the time after Overnight opened. It can't help if the app was changed before that.

The folder with the files belongs to you as well, so the helper trusts nothing in it. It follows no links, reads no contents, refuses a folder that others can write to, and only accepts an app process that belongs to the folder's owner.

**Sleep now** sleeps the Mac without ending the run. The app removes `hold` and creates `sleep`. It keeps the hold off until the Mac has slept and someone is using it again with the lid open, so a Power Nap wake doesn't bring the hold back. If the Mac is still awake a minute later, something stopped the sleep, and the hold comes back.

Nothing is installed system-wide. There's no sudoers entry, launch daemon or kernel extension.

## Knowing when agents work

Agents report to Overnight through their own lifecycle hooks: commands an agent runs when a turn starts, when it ends, and so on. Overnight adds its hook only when you press Connect in Settings › Agents, one agent at a time.

| In Settings | File it changes | Events |
| --- | --- | --- |
| Claude Code | `~/.claude/settings.json` | `SessionStart`, `UserPromptSubmit`, `PermissionRequest`, `PreToolUse`, `PostToolUse`, `Notification`, `Stop`, `StopFailure`, `Interrupt`, `SessionEnd` |
| Codex | `~/.codex/hooks.json` | `SessionStart`, `UserPromptSubmit`, `PermissionRequest`, `PreToolUse`, `PostToolUse`, `Stop`, `Interrupt`, `SessionEnd` |
| Grok Build in the terminal | `~/.grok/hooks/overnight.json` | `SessionStart`, `UserPromptSubmit`, `Notification`, `Stop`, `StopFailure`, `StopCancelled`, `SessionEnd` |
| Grok Build app and Cursor | `~/.cursor/hooks.json` | `sessionStart`, `beforeSubmitPrompt`, `stop`, `sessionEnd` |

`PreToolUse` and `PostToolUse` are limited to the tools that ask you something, so ordinary tool calls don't run the hook. `Interrupt` is added for Claude Code only when every version found on the Mac is 2.1.335 or later, because older ones warn about an event they don't know.

### Connecting and disconnecting

Connect adds entries to the file and leaves the rest of it as it was, down to the spacing. Before the first change it saves a copy next to the file, named `<file>.before-overnight`. A file that isn't valid JSON is left alone. So is one that changes while Overnight is editing it, and a link to a file that isn't there. The Grok terminal file is Overnight's own.

The agents run a copy of the hook, `~/.overnight/hook`, so moving, updating or deleting the app doesn't break them. Overnight refreshes the copy when it starts, if an update changed it.

Codex runs a new hook only after you've trusted it. Until Overnight hears from Codex for the first time, Settings shows what's left to do: type `/hooks` in Codex, or open Settings > Hooks in its app, and trust Overnight's. Codex trusts the exact command, so the command never changes between versions.

Disconnect takes Overnight's entries out again and leaves everyone else's. It deletes the saved copy, and the settings file too if Overnight made it and nothing else is in it. When the last agent is disconnected, the session files go. The hook itself stays in `~/.overnight`, because sessions that are still running may call it until you close them. Without the session folder it does nothing.

### What the hook writes

[The hook](Sources/hook/main.c) keeps one file per session in `~/.overnight/s/`, a few `key=value` lines that each event replaces:

```
v=1
agent=claude
pid=4242
start=1798160400
at=1798163127450
session=0f5c2a…
event=UserPromptSubmit
cwd=/Users/you/project
transcript=/Users/you/.claude/projects/…/0f5c2a….jsonl
turn=…
```

Depending on the event there can also be a tool name, a kind of notification, an error code, a status, a subagent's ID, and marks for work left in the background or a closing question. Prompts, replies and tool input are skipped as they stream past and never stored. The tests check that none of them reach the disk.

An agent waits for its hooks, so this one takes about 2 ms, gives up after 2 seconds and always reports success. It never prints an error and can't block the agent.

The app gets a signal from the kernel when the folder changes and reads only the files that did. It also watches each agent's process, so a crash or a closed terminal ends its sessions.

### What the events mean

- **Working:** you sent a prompt, or answered a question.
- **Asking you / needs approval:** the agent asked a question or for permission. If the closing message of a turn in the Claude app asks something, the session is asking you too.
- **Done:** the turn ended or you stopped it. A turn that ends by itself shows as *finishing* for a minute first (see below).
- **In background:** the turn ended with background work still running. It counts as working for up to 2 hours after the last event.
- **Paused / stopped:** a usage limit or an error ended the turn.

Events from subagents are ignored, except for a question or an approval of their own. While one of a session's calls or subagents waits for you, the session keeps the Mac awake as long as others go on: another call is running, or another subagent wrote something in the last 5 minutes. That holds for 2 hours at most.

The Grok Build app and Cursor report only starts, ends and errors. A session waiting for your answer or approval there looks like it's working.

### What Overnight still checks

Some things no event reports. Overnight looks at those sessions itself, at set times and only while there's a reason to:

- **After a turn ends.** It counts as done 60 seconds later, unless the agent went on writing its session file, or the agent and what it started use at least 20% of a CPU core over the last 15 seconds. A busy one is looked at again each minute, for up to 2 hours. For 10 minutes after that, Overnight still notices if the agent goes on, which a hook of yours can make it do. The CPU check is skipped for the Grok app and Cursor, because the editor around the agent is busy either way.
- **A turn that says nothing.** Overnight looks every 5 minutes. If the session file shows that the turn ended, it's over. Otherwise a turn with no sign of life for 15 minutes (the setting No agent has started within) stops counting as work, unless a tool call is still open or its processes are busy. An open call that stays silent counts for up to 2 hours, and so does a Codex turn with no end on record. Time the Mac spent asleep doesn't count as silence.
- **A Codex turn that failed.** Codex runs no hook for a turn stopped by an error or a usage limit. After 2 minutes of silence Overnight reads the end of the session file, which records it.
- **An approval you gave.** Agents don't report that you allowed something. While one waits, Overnight watches for it to start a process or write to its session file, and then checks whether it went on. Claude Code records the moment an approved call starts, so that takes about a second. A subagent's approval shows in that subagent's own file. Other calls that finish or start meanwhile don't count as your answer. For Codex it's a command that has run for 5 seconds. Without either sign it looks less and less often, from once a minute to once every 10 minutes.
- **Sessions that were already working** when Overnight started, connected or was switched on. Claude Code keeps a list of its running sessions, and Overnight reads it at those moments. Sessions of other agents appear with their next event.

For these checks Overnight reads the last 256 KB of a Claude Code or Codex session file, or 4 MB when one long line fills that, on your Mac, and keeps nothing from it but the times, the state and an error or limit message. For Grok and Cursor it only looks at when the file last changed. It reads session names from Claude Code's and Codex's own lists when you open the popover.

## When the Mac may sleep

Every event, power change, lid change and deadline leads to one decision in [the engine](Sources/OvernightCore/Engine.swift). Between them nothing runs.

In **While agents work** mode, Overnight keeps the Mac awake while any session is working, finishing or has work in the background. It also stays awake for the first 15 minutes after you press Keep awake tonight, so an agent has time to start. After that the Mac can sleep a minute after nothing is left. The minute covers a script that starts the next session, and lets the notifications go out first. The run goes on: if an agent starts working again while the Mac is awake, so does the hold.

In **All night** mode the Mac stays awake whatever the agents do.

If no agent is connected, Overnight can't tell when work ends, so While agents work mode also stays awake until the stop time or until you stop it. A Codex connection that waits for your trust doesn't count as connected yet.

In every mode these end the run:

- the stop time, 8:00 AM unless you change it
- the battery dropping below 10% while unplugged (you can set 10% to 50%)
- while the lid is closed (or always, if you turn off Only while the lid is closed): the battery reaching 45 °C (you can set 38 to 55 °C, or no limit), or macOS reporting a critical thermal state

The temperature is the battery's own reading from the I/O Registry. The battery is the part that heat wears out, and it warms slowly, so a busy minute doesn't end the night. The chip gets far hotter and protects itself. Overnight reads it whenever something happens, at most twice a minute, and otherwise, while the limit counts, every 1 to 10 minutes: the closer to the limit, the sooner. With the lid open the Mac can cool itself and you can see it, so by default heat never ends the run then. If you close the lid while the Mac is over the limit, the run ends right away, and the popover warns you about that beforehand. If the registry has no reading, it asks the battery's sensor through functions that IOKit exports but doesn't document. A Mac that gives neither goes by macOS's thermal state alone, and then serious is enough to end the run.

If something else turns sleep back on during a hold, the helper puts the hold back within about 30 seconds and Overnight tells you. If something else turns sleep off while Overnight isn't keeping the Mac awake, it tells you that too, because then its battery and heat guards aren't watching.

## Usage limits and errors

A session paused on a usage limit doesn't count as working, so in While agents work mode the Mac can sleep.

**Claude Code** can go on by itself after the reset. Overnight gets the reset time from the session file and waits. If the session still hasn't continued 10 minutes after the reset, it counts as stopped and Overnight tells you. Whether Claude continues depends on settings that belong to Claude:

| Where | Setting |
| --- | --- |
| Claude Code, `~/.claude/settings.json` | `"autoContinueAtUsageLimit"`, on unless set to `false` (Claude Code 2.1.234 or later) |
| The `env` block in `~/.claude/settings.json` | `"CLAUDE_CODE_RETRY_WATCHDOG": "1"`, optional, keeps retrying while the servers are busy. Auto-continue doesn't need it. |
| Claude desktop app, Code tab | The Auto-continue when limits reset checkbox on a session's usage-limit card |

The Claude Code docs cover [waiting for a usage limit to reset](https://code.claude.com/docs/en/interactive-mode.md#wait-for-a-usage-limit-to-reset) and the [autoContinueAtUsageLimit setting](https://code.claude.com/docs/en/settings-reference.md#autocontinueatusagelimit). While Claude Code is connected, Overnight checks the first one, your organization's managed settings and the versions of the sessions that run now. It checks when you open the popover or Settings. Only if auto-continue is off, or a session is too old for it, does it suggest Copy Prompt, which copies a request that any agent can carry out. If your organization turned it off, it says that instead. It can't see the checkbox in the desktop app.

**Codex and Grok Build in the terminal** don't continue by themselves, so a limit counts as stopped right away. So does any agent's turn that ends on an error.

A stopped session asks for you for 12 hours, so it's still there in the morning. After that it shows as an ordinary finished one.

## Notifications

Each kind has a Mac and a Phone switch in Settings › Notifications. All of them start on.

| Notification | When |
| --- | --- |
| A session has a question or needs approval | It has waited 30 seconds for you, and you're away. |
| The work is done, after 5 minutes or more | Nothing is running any more. Shorter work sends nothing. |
| A session pauses on a usage limit | With the reset time, and whether it goes on by itself. |
| A session stops and needs you to go on | An error, a limit that won't continue by itself, or a session that didn't continue after a reset. |
| The stop time is reached | The run ended. |
| The battery is low, or the Mac is hot | The run ended. It says the reading, and how many sessions were working or waiting. |
| Overnight stops early | The helper stopped unexpectedly. If it was killed and couldn't turn sleep back on, it says so, and the popover says how to. |
| Something else changes the sleep setting | On or off, outside Overnight. |
| Disk space is low | Less than 30 GB free, unless you change it in Settings › Storage. |

With many sessions, one notification for each question would be noise, so they're gathered:

- **At the Mac**, questions don't notify. A number next to the moon counts the sessions that started waiting since you last opened the popover. If you leave before you answer, you hear about it then. You can turn this off under With many sessions.
- **Away** means the lid is closed, unless you're using the Mac with a display of its own, or nobody has used the keyboard or mouse for 5 minutes. The first question or finished job notifies at once. After that, one notification sums up everything new after 10 minutes, then after 30, then every hour. If nothing is new, nothing is sent.
- **Before the Mac sleeps** with its lid closed, whatever is left goes out, about half a minute ahead.
- **A new one replaces the last** about the same thing, on the Mac and in ntfy apps that support it. It's taken back when you open the popover or when nothing waits any more.

When the same limit or error stops several sessions of one agent close together, you hear about it once. Notifications are a few words and one line, and never name an agent, session or project: "2 sessions need you", "4 working, 1 done." The popover and the log say which. macOS asks whether to allow them when you first connect an agent or press Keep awake tonight.

## Phone alerts

Turn on Send alerts to my phone and Overnight makes up a random topic on ntfy.sh. Install the ntfy app on your phone, subscribe to the topic and press Send a Test Alert. On an iPhone, Copy Topic Name and Universal Clipboard save you typing it. Scanning a QR code doesn't work there, because the iPhone app doesn't open `ntfy://` links.

Anyone who knows an ntfy.sh topic name can read it, so keep the random one or point Overnight at your own ntfy server. With "Only when I'm away" on, the default, alerts go to the phone only while the lid is closed (unless you're using the Mac with a display of its own) or nobody has used the keyboard or mouse for 5 minutes. An alert that can't be sent is written to the log.

Claude's own phone notifications go through Remote Control, which some organizations turn off. These alerts don't depend on it.

## Updates and opening at login

A minute after it starts, and every 6 hours, Overnight reads `latest.json` from the newest GitHub release. When that names a newer version, it sends one notification and shows an Update button in the popover. Nothing installs until you press it, unless Install updates automatically is on. Then Overnight installs the update by itself while it isn't keeping the Mac awake and the popover is closed, and says so in a notification as it restarts. It never does that during a run, because restarting ends the run.

You can still update during one: the button then says Stop and Update. The run goes on while the update downloads and is checked, and ends only once the new app is in place, so an update that fails changes nothing. The new app then opens its popover, because starting again takes your password: Overnight keeps no admin rights between runs. If you close the lid during the download, or start another run, the update isn't installed and the Mac stays awake.

Before it replaces itself, [the updater](Sources/OvernightCore/Updater.swift) checks the archive's signature against the public key built into the app. It also checks that the version is newer and matches the signed one, that the archive holds nothing but Overnight, and that the app's code signature is intact. The new app takes the old one's place in one step, so there's always a complete app.

Turning off Check for updates in Settings › General stops the background checks. Check Now there, and Check for Updates… in the menu, check at once either way.

Open at login is a LaunchAgent, `~/Library/LaunchAgents/Overnight.plist`, that starts the app's own executable. Overnight turns it on the first time it runs from an Applications folder, and never again after that, so switching it off sticks. A copy run from Downloads leaves it off.

## Files

Overnight keeps its own files in `~/Library/Application Support/dev.local.overnight/`, in the same format as version 0.1:

| File | What it holds |
| --- | --- |
| `settings.json` | Your settings |
| `events.jsonl` | The log. When it reaches 2 MB, the older half goes. |
| `ctl/` | The files that steer the helper |
| `update-announced` | The last new version a notification went out for |
| `instance.lock` | Locked while Overnight runs, so only one copy does |
| `.login-default` | Marks that Open at login was turned on the first time |
| `.welcomed` | Marks that the popover opened by itself the first time |

Once you've connected an agent there's also `~/.overnight/`:

| File | What it holds |
| --- | --- |
| `hook` | The copy of the hook that agents run |
| `s/` | One file per session, deleted when the session ends |
| `t/` | Where the hook writes a file before moving it into `s/` |
| `codex-ok` | Marks that Codex has run the hook, so you've trusted it |

macOS keeps two more settings in the app's preferences: which morning summary you hid, and which agents you said you don't use.

### Removing it by hand

The [README](README.md#uninstall) has the normal steps, and they start with Disconnect. If you deleted the app first, the agents still run `~/.overnight/hook`. That's harmless: it goes on writing its small file per session, and nothing reads or deletes them. To take it out without the app:

1. In `~/.claude/settings.json`, `~/.codex/hooks.json` and `~/.cursor/hooks.json`, whichever you have, delete the entries under `hooks` whose command contains `/.overnight/hook`.
2. Delete `~/.grok/hooks/overnight.json`.
3. Delete the folder `~/.overnight`. Do this last, or the agents will try to run a program that's gone.
4. Delete `~/Library/LaunchAgents/Overnight.plist` if it's there.

The `.before-overnight` copies hold the settings as they were before you connected. Restoring one also undoes everything else that changed since.

## Resource use

Measured on an Apple silicon Mac with macOS 26:

| | |
| --- | --- |
| App on disk | About 2 MB, for Apple silicon and Intel together |
| Memory, idle | About 10 MB, 20 to 24 MB once you've opened the popover, and 34 to 41 MB once you've been through every tab in Settings |
| CPU, idle | Next to nothing, also while the popover is open and moving |
| The hook | About 2 ms per event |
| The helper's memory | About 1.5 MB |

Overnight reads the battery, its temperature, the lid and the sleep setting through IOKit, without running commands. It wakes up for events and deadlines only. When nothing else is due it looks once an hour, mostly for disk space, and during a run it also notes the battery every half hour and, while the heat limit counts, watches the temperature as described above. The popover, the menu and the Settings window exist only while they're open. While the popover or the General tab is on screen, its readings refresh every 30 seconds. Animations are Core Animation's, so the window server plays them and the app doesn't draw frames.

## Things to know

A Mac kept awake in a bag gets hot. The heat guard helps, but leave the Mac somewhere with airflow.

On a managed work Mac, check that your IT policy allows running `pmset` as an administrator.

If you moved an agent's settings folder with `CLAUDE_CONFIG_DIR`, `CODEX_HOME` or `GROK_HOME`, Overnight uses that folder only if it was started with the same variable. An app opened from Finder or at login doesn't see what your shell sets, so it connects to the usual folder.
