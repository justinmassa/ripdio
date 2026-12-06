# Releasing RIPdio

This is the owner's checklist for shipping a signed, notarized RIPdio that opens with a normal double-click and updates itself. Nothing here has been done yet: each step below needs something only you can supply. Do them in order. The script `scripts/release.sh --dry-run` tells you exactly what is still missing.

## Prerequisites (blocked on the owner)

- An enrolled Apple Developer Program account and its Team ID (step 1).
- A decision on where updates are hosted. The default is GitHub Releases on the public repo, which needs your go to publish the repo (step 5).

## 1. Enroll in the Apple Developer Program and find the Team ID

1. Go to developer.apple.com/programs and enroll. It costs $99 a year and can take a day or two to approve.
2. Sign in at developer.apple.com/account and open Membership details. Copy the 10-character Team ID.
3. In Terminal, set it for your session: `export RIPDIO_TEAM_ID=YOURTEAMID`

## 2. Create a Developer ID Application certificate

1. Open Xcode, then Settings, then Accounts. Add your Apple ID if it is not there.
2. Select your team and click Manage Certificates.
3. Click the plus button and choose Developer ID Application.

The certificate lands in your keychain. `scripts/release.sh` looks for it there.

## 3. Create an app-specific password and store the notary profile

1. Go to account.apple.com, open Sign-In and Security, then App-Specific Passwords, and create one named "ripdio notary". Copy it.
2. Run this once. It asks for the password you just copied and saves it in your keychain, so you never paste it again:

   ```
   xcrun notarytool store-credentials "ripdio-notary" --apple-id YOUR_APPLE_ID --team-id "$RIPDIO_TEAM_ID"
   ```

If you pick another profile name, set `RIPDIO_NOTARY_PROFILE` to match.

## 4. Generate the Sparkle update key

The update key proves an update really came from you.

1. Download Sparkle's tools by resolving the project's packages once:

   ```
   xcodegen generate && xcodebuild -resolvePackageDependencies -project RIPdio.xcodeproj -scheme RIPdio -derivedDataPath build
   ```
2. Generate the key:

   ```
   build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys
   ```

   It stores the private key in your keychain and prints the public key. Paste the public key between the quotes of `SUPublicEDKey` in `project.yml`, then run `xcodegen generate`.
3. Back up the private key to a private folder outside this project, and never commit it. Don't use Documents or Desktop: iCloud Drive often syncs them. This makes a folder only you can open (`chmod 700` also fixes one that already existed), writes the backup there and makes the file readable only by you:

   ```
   mkdir -p -m 700 ~/.config/ripdio
   chmod 700 ~/.config/ripdio
   build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys -x ~/.config/ripdio/ripdio-sparkle-backup.key
   chmod 600 ~/.config/ripdio/ripdio-sparkle-backup.key
   ```

   Keep a second copy somewhere offline, such as an encrypted USB drive. If you lose the key, existing installs can never be updated.

Until this key is set, the app's "Check for updates" menu item stays disabled ("Updates turn on with the first signed release").

## 5. Publish the repo and fill the URL placeholders

Publishing the repo makes it public, so this needs your explicit go. After the repo exists:

1. In `project.yml`, replace `<owner>` in `SUFeedURL` with your GitHub account name. TODO: this is still a placeholder.
2. In `appcast.xml`, replace `<owner>` the same way.
3. Run `xcodegen generate`.

## 6. Run the release

1. Dry run. It checks every prerequisite and builds nothing:

   ```
   scripts/release.sh --dry-run
   ```

   If something is missing it prints a numbered list with the exact fix for each item. Fix them and run it again until it says "All prerequisites found".
2. The real thing. It archives, exports with Developer ID, sends the app to Apple to notarize (a few minutes), staples the ticket, zips it, signs the update, and prints an appcast item:

   ```
   scripts/release.sh
   ```

To raise the version for the next release, change `MARKETING_VERSION` (what people see) and `CURRENT_PROJECT_VERSION` (a whole number that only goes up) in `project.yml`.

## 7. Upload the zip and the appcast

1. Create a GitHub release tagged `v<version>` (for example `v0.1.0`).
2. Upload the zip the script printed the path of (`RIPdio-<version>.zip`).
3. Paste the printed `<item>` into `appcast.xml`, and upload `appcast.xml` to the same release. The app reads it from `releases/latest/download/appcast.xml`.

## Verify

On the machine that built it:

```
spctl -a -vv build/release/<folder>/export/RIPdio.app
```

You want `accepted` and `source=Notarized Developer ID`. Then copy the zip to another Mac user account, unzip it, and open it with a normal double-click. There should be no Gatekeeper warning. To test updates, install an older release and use RIPdio, then Check for updates.
