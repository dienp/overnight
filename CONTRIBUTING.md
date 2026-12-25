# Contributing

Bug reports and ideas are welcome in [GitHub issues](https://github.com/dienp/overnight/issues). You can also right-click the menu bar icon and choose Report a Problem…, which fills in your macOS and app versions. [ARCHITECTURE.md](ARCHITECTURE.md) explains how the app works.

## Build it yourself

Overnight is a Swift package with no dependencies: an AppKit app and two small C programs. You need Xcode.

```bash
scripts/build-app.sh                # makes build/Overnight.app for this Mac
scripts/build-app.sh --universal    # for Apple silicon and Intel
scripts/build-app.sh --out DIR      # puts the app in DIR
```

The version comes from the `VERSION` file. The app is ad-hoc signed unless you set `SIGN_IDENTITY` (see [below](#signing-and-notarization)).

| Folder | What's in it |
| --- | --- |
| `Sources/Overnight` | The app: menu bar icon, popover, Settings window, updates |
| `Sources/OvernightCore` | Everything that can be tested without a window: the rules for staying awake, sessions, connections, settings, the updater |
| `Sources/hook` | `overnight-hook`, the C program the agents run |
| `Sources/helper` | `overnight-helper`, the C program that runs as root |
| `Resources` | `Info.plist` and the icons |

Use `xcrun swift` in place of a plain `swift` if you have another Swift toolchain on your `PATH`.

### Running your build

Only one copy of Overnight runs at a time. A second one waits five seconds and quits, so quit the installed copy first. Your build shares its settings, its log and its connected agents.

To keep your build apart from all that, give it a home folder of its own:

```bash
mkdir -p /tmp/overnight-home
HOME=/tmp/overnight-home build/Overnight.app/Contents/MacOS/overnight
```

It then looks for the agents' settings in that folder too, so it shows them as not on this Mac. Create a `.claude` folder there to try connecting. Keep awake tonight still changes the sleep setting of the real Mac.

## Tests and debugging

```bash
xcrun swift test                # sessions, the engine, connections, settings, the updater
sh scripts/test-hook.sh         # the hook, with every agent's events and random input
sh scripts/test-helper.sh       # the root helper, with a stand-in for pmset (no root needed)
build/Overnight.app/Contents/MacOS/overnight --probe   # prints live readings as JSON
```

`--probe` changes nothing. It prints the power, lid and disk readings, and whether each agent is connected.

`python3 scripts/make-icons.py` redraws the menu bar and app icons into `Resources/`. It needs [Pillow](https://pypi.org/project/pillow/).

## Releases

Every push to `main` that changes the app, whether a merged pull request or a direct push, makes a release through [the release workflow](.github/workflows/release.yml). It:

1. works out the next version with `scripts/release-version.sh`
2. runs all three sets of tests
3. builds a universal app, signs it and has Apple notarize it (see [Signing and notarization](#signing-and-notarization))
4. makes `Overnight-macos.zip` for people, and `Overnight.app.tar.gz` and `latest.json` for the updater
5. installs the update in a test, the way the app would
6. commits the new version to `main`, tags it and publishes everything on the [Releases page](https://github.com/dienp/overnight/releases)

Releases run one at a time. If something lands on `main` while one builds, that run stops before publishing and the run queued behind it releases the newer code.

The version goes up by a patch number each time. Put `[minor]` or `[major]` in a commit message for a bigger step, or `[skip release]` to leave a push out. Changes that only touch `docs/` or Markdown files don't release. To see what the next version would be:

```bash
scripts/release-version.sh --dry-run
```

### The updater key

The updater archive is signed with the key in the `TAURI_SIGNING_PRIVATE_KEY` repository secret. The name is from version 0.1, which was built with Tauri. Overnight has its own updater now, but it keeps the same key, signature format and archive layout, so copies of 0.1 can update to it. The workflow still signs with Tauri's command line tool. Nothing else uses Tauri.

The key has no password, so `TAURI_SIGNING_PRIVATE_KEY_PASSWORD` stays unset. Installed copies only accept archives signed by that key, whose public half is in `Sources/OvernightCore/Updater.swift`. Keep a backup of the private key. If it's lost, a new key needs a new public key in the app, and everyone has to download that version by hand once.

## Signing and notarization

Releases are signed with a Developer ID and notarized once five repository secrets are set. Without them the app is ad-hoc signed, as local builds are, and people have to click Open Anyway in Privacy & Security the first time they open it. Setting them up needs a paid Apple Developer Program membership.

1. Create a Developer ID Application certificate. In Xcode, open Settings › Accounts, choose your team, click Manage Certificates, then + › Developer ID Application.
2. In Keychain Access, find the certificate under My Certificates, Control-click it, choose Export and save it as a `.p12` file with a password.
3. Create an app-specific password for your Apple Account at [account.apple.com](https://account.apple.com), under Sign-In and Security › App-Specific Passwords. Notarization signs in with it.
4. Find your team ID under Membership details at [developer.apple.com/account](https://developer.apple.com/account).
5. From the repository folder, add the `.p12` file as `APPLE_CERTIFICATE`, its password as `APPLE_CERTIFICATE_PASSWORD`, your Apple Account email as `APPLE_ID`, the app-specific password as `APPLE_PASSWORD` and the team ID as `APPLE_TEAM_ID`. Each command after the first asks for its value.

```bash
base64 -i Certificates.p12 | gh secret set APPLE_CERTIFICATE
gh secret set APPLE_CERTIFICATE_PASSWORD
gh secret set APPLE_ID
gh secret set APPLE_PASSWORD
gh secret set APPLE_TEAM_ID
```

Then delete the `.p12` file. The next release is signed, notarized and stapled, so macOS opens it without the Open Anyway step. The updater archive is made from the same notarized app, so updates are notarized too. If a secret is wrong, the release fails rather than publishing an app that isn't notarized.

To sign a build on your own Mac with a Developer ID certificate in your login keychain, name it when you build. The script signs but doesn't notarize. Only the release workflow does that.

```bash
SIGN_IDENTITY="Developer ID Application" scripts/build-app.sh
```
