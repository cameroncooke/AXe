# Signing a build on a Mac with none of the user's certificates

A Mac in the cloud has no Apple account in Xcode and no certificates, so a device build fails to sign there. `axe signing` carries an App Store Connect API key from the user's Mac to that one. `xcodebuild` signs in to Apple with the key and makes the development certificate and profile itself.

The key lets its holder manage the team's signing. Never print its contents, commit it, or copy it anywhere but where these commands put it.

## On the Mac that builds (the usual case for an agent)

The user gives you `axe-signing.zip`, made by `axe signing payload` or AXe for Mac.

```bash
axe signing import <path to axe-signing.zip>   # puts the key in ~/.axe/signing, deletes the zip
xcodebuild -project <project> -scheme <scheme> -destination "id=<device id>" \
  -derivedDataPath build $(axe signing xcodebuild-flags) build
xcrun devicectl device install app --device <device id> build/Build/Products/Debug-iphoneos/<App>.app
```

- With no file, `axe signing import` reads the payload from the environment variable `AXE_SIGNING_PAYLOAD`, which is how a saved cloud environment hands it to each machine it starts. If `axe signing xcodebuild-flags` says no key has been imported and that variable is set, run `axe signing import` and try again. Never print the variable.
- `import` reads only the key from the zip and runs nothing in it. `--keep` leaves the zip; otherwise it is deleted, because it holds the key. If you unzipped it first, delete that folder too, and check neither is staged in git.
- `xcodebuild-flags` prints one line: `-allowProvisioningUpdates -allowProvisioningDeviceRegistration -authenticationKeyPath <file> -authenticationKeyID <id> -authenticationKeyIssuerID <id> CODE_SIGN_STYLE=Automatic`. `--json` gives them as a list, `flags`, for a path with a space in it.
- The project needs a `DEVELOPMENT_TEAM`. If none is set, ask the user for the team ID; do not guess one.
- `errSecInternalComponent` while signing means the keychain is locked. Make and unlock a build keychain, make it the default, and build once more:

  ```bash
  security create-keychain -p "" build.keychain
  security default-keychain -s build.keychain
  security unlock-keychain -p "" build.keychain
  security set-keychain-settings build.keychain
  ```

- If signing still fails, report the exact error. Do not try other signing methods: the user chose this one.
- `axe signing status` says which key is here, with most of its ID hidden. `axe signing remove` deletes it when the work is done.
- No `axe` on that Mac: the zip's own `INSTRUCTIONS.md` and `setup.sh` do the same job, to the same place.
- The device has to be reachable from that Mac first. For a device somewhere else, see the developer VPN in [mirror-reference.md](mirror-reference.md).

## A key sent from the user's phone

The user can keep the key in the AXe Mirror app instead, under Signing, where they sign in to Apple and the app has the key made, or add one by hand. The app sends it to each Mac it is paired with when it connects, and `axe remote` on that Mac puts it in the same place as `axe signing import`. Nothing is imported by hand:

- `axe signing status` shows it as imported, and `$(axe signing xcodebuild-flags)` works as above.
- If `xcodebuild-flags` says the Mac has no signing key, and the user has no zip for you, ask them to open Signing in AXe Mirror, sign in to Apple there (or add a key by hand) and connect to this Mac. `axe remote` has to be running here, and the app paired with it ([mirror-reference.md](mirror-reference.md)).
- The user can take the key back from the app at any time, so read the flags again for each build; do not copy the key file anywhere else.
- A host started with `--allow-unpaired` or `--demo` takes no key.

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
