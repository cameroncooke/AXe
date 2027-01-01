# Signing a build on a Mac with none of the user's certificates

A Mac in the cloud has no Apple account in Xcode and no certificates, so a device build fails to sign there. `axe signing` gets it the user's App Store Connect API key: asked for from here and allowed in the user's app, or handed over as a payload. `xcodebuild` signs in to Apple with the key and makes the development certificate and profile itself.

The key lets its holder manage the team's signing. Never print its contents, commit it, or copy it anywhere but where these commands put it.

## Ask for the key (the usual case for an agent on a cloud Mac)

Before a build for a real device, or an archive or export, on a Mac that is not the user's own:

```bash
axe signing request --note "Install <App> on your iPhone" --json
xcodebuild -project <project> -scheme <scheme> -destination "id=<device id>" \
  -derivedDataPath build $(axe signing xcodebuild-flags) build
xcrun devicectl device install app --device <device id> build/Build/Products/Debug-iphoneos/<App>.app
```

`request` asks the user for their key and waits. They are asked in AXe Mirror on their iPhone or iPad, or in AXe for Mac on their own Mac, whichever is paired with this Mac and connected to it: a prompt names this Mac, shows your note, and offers Allow or Not Now. On Allow the key comes over that paired, encrypted connection and `axe remote` here puts it in `~/.axe/signing`. Nothing is uploaded or pasted. The build is signed here, by `xcodebuild`, with that key; the user's device signs nothing.

- **Once per Mac, not once per build.** This Mac keeps the key. With a key here already, `request` answers `ready` at once (`"already": true`) and nobody is asked, so run it before every device build without thinking about it. A new cloud Mac starts with no key, so it asks once, and so does one the user had to pair with again, even if they allowed it before. Never remove a key that is here in order to ask again.
- **Not for simulator builds.** They need no signing; do not ask for the key until a device build or a packaged build is what the user wants.
- `--note` is one short line saying what the key is for, in the user's words for it ("Install Notes on your iPhone"). They read it as you wrote it, so no paths or flags.
- `--wait <seconds>` is how long to wait for the answer: 90 unless given, 5 to 3600. Say in the chat that a question is waiting in their app, since a user who is not looking at it will not see it. With their Developer VPN on, the phone is told with a notification even while AXe Mirror is closed. Where this Mac stops its background work when your turn ends, as some cloud agents' Macs do, do not end the turn to wait for the answer: the host that takes the key in stops with it. Wait here with a longer `--wait`.
- It ends with status 0 only when this Mac has a key. `--json` prints one object with `outcome`, a `message` saying what to do next, `key` (the ID, mostly hidden) and `shown` (the devices that were asked):

  | `outcome` | What it means | What to do |
  | --- | --- | --- |
  | `ready` | This Mac has a key. | Build with `$(axe signing xcodebuild-flags)`. |
  | `declined` | The user tapped Not Now. | Stop. Tell them the build needs it, and do not ask again unless they tell you to. |
  | `timedOut` | Nobody answered. `shown` empty: no paired device was connected. `tooOld` lists devices that are connected with an app too old to be asked. | Tell the user to open AXe Mirror, or AXe for Mac, and choose this Mac, then run it again. With `tooOld`: tell them to update the app on that device first. |
  | `noHost` | `axe remote` is not running here, so nobody could be asked. | `axe remote service start server`, pair the user's device ([mirror-reference.md](mirror-reference.md)), run it again. |

- A user with no key yet is told so in the app and asked again once they have one: in AXe Mirror, Signing, Sign In to Apple; in AXe for Mac, Settings › Signing. You never sign in for the user or ask for their Apple password or code.
- The user can let a Mac have the key without being asked each time (Allow Without Asking, per Mac, off unless they turn it on), and can take the key back at any time. So read the flags again for each build, and do not copy the key file anywhere else.
- A host started with `--allow-unpaired` or `--demo` takes no key.

For every build, however the key got here:

- `xcodebuild-flags` prints one line: `-allowProvisioningUpdates -allowProvisioningDeviceRegistration -authenticationKeyPath <file> -authenticationKeyID <id> -authenticationKeyIssuerID <id> CODE_SIGN_STYLE=Automatic`. Leave `$(axe signing xcodebuild-flags)` unquoted, so the shell passes each flag as its own argument: in quotes, or handed to a program as one string, `xcodebuild` takes the whole line as one unknown option. `--json` gives them as a list, `flags`, for a script that builds its own argument list or a path with a space in it. With no key here it fails and names `axe signing request`.
- The flags carry the key's team as `DEVELOPMENT_TEAM=<id>`, so a project with no team in it builds and the user is not asked for one. AXe reads it from Apple with the key the first time and keeps it (`team` in `axe signing xcodebuild-flags --json`, and under `imported` in `axe signing status --json`). Only when the command says on standard error that the team could not be read, a team with no certificate or App ID yet or a key Apple refuses, ask the user for their ten-character team ID and add `DEVELOPMENT_TEAM=<id>` yourself. Do not guess one.
- `errSecInternalComponent` while signing means the keychain is locked. Make and unlock a build keychain, make it the default, and build once more:

  ```bash
  security create-keychain -p "" build.keychain
  security default-keychain -s build.keychain
  security unlock-keychain -p "" build.keychain
  security set-keychain-settings build.keychain
  ```

- If signing still fails, report the exact error. Do not try other signing methods: the user chose this one.
- `axe signing status` says which key is here, with most of its ID hidden. `axe signing remove` deletes it when the work is done.
- The device has to be reachable from this Mac first. For a device somewhere else, see the developer VPN in [mirror-reference.md](mirror-reference.md).

## A payload the user gave you

The other way a key arrives, for a Mac the user's app is not connected to, or one with no `axe remote`:

```bash
axe signing import <path to axe-signing.zip>   # puts the key in ~/.axe/signing, deletes the zip
```

- The user makes `axe-signing.zip` with `axe signing payload` or AXe for Mac and attaches it to the chat. After `import`, build as above.
- With no file, `axe signing import` reads the payload from the environment variable `AXE_SIGNING_PAYLOAD`, which is how a saved cloud environment hands it to each machine it starts. If `axe signing xcodebuild-flags` says there is no key and that variable is set, run `axe signing import` and try again. Never print the variable.
- `import` reads only the key from the zip and runs nothing in it. `--keep` leaves the zip; otherwise it is deleted, because it holds the key. If you unzipped it first, delete that folder too, and check neither is staged in git.
- No `axe` on that Mac: the zip's own `INSTRUCTIONS.md` and `setup.sh` do the same job, to the same place.

## On the user's own Mac

Run these only when the user asks, since they change the user's Keychain and write a file that holds the key.

```bash
axe signing add --key <AuthKey_XXXXXXXXXX.p8> --issuer-id <issuer id>   # kept in the login Keychain
axe signing payload --to <folder or .zip>                              # writes axe-signing.zip
axe signing payload --secret | pbcopy                                  # the same as one line, on the clipboard
axe signing status --json
axe signing remove
```

- In AXe for Mac the user needs none of these to get a key: Settings › Signing has Sign In to Apple, which has Apple make the key, and Revoke, which switches it off at Apple. `axe` has no sign-in, and you never sign in for the user or ask for their Apple password or code.
- By hand, the key and its issuer ID come from App Store Connect, Users and Access, Integrations, Team Keys. The key ID is read from the file's name; `--key-id` gives it for a renamed file. One key is kept: adding another replaces it.
- `payload` prints where the zip is and the message to send with it (`--json`: `path`, `message`). Tell the user to attach the zip to their agent's chat, not to paste the key, and to revoke the key when the agent is finished, with Revoke in AXe for Mac or AXe Mirror or in App Store Connect: `axe signing remove` does not stop a payload already made from working.
- `payload --secret` is for an agent product that saves a machine's set-up (Grok Build's `.cursor/environment.json`, for one): the user stores the line as the secret `AXE_SIGNING_PAYLOAD` there, and the environment's start command runs `axe signing import`. Only the line goes to standard output; pipe it to the clipboard so it is never shown, and do not write it to a file in a repository. `--json` gives `name` and `value`.
- `status --json`: `kept` (`keyID`, `issuerID`, `added`, `shown`, `place`) is the user's key; `imported` (the same, with `path`) is one taken in from a payload. Neither is present when there is none.
