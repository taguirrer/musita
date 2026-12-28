# Making a release

A tag makes it, on GitHub:

```bash
git tag v0.9.0 origin/main && git push origin v0.9.0
```

`.github/workflows/release.yml` builds, signs and notarizes that version and leaves it in a **draft** release with the installer (twice: `Musita.dmg` is the same file, for the website's button), its SHA-256, `appcast.xml` and the symbols to read crash reports with. Download the installer from the draft, try it, and publish.

**Publishing is what updates everyone.** The copies already installed look at the `appcast.xml` of the latest release and install what it says without asking. So:

- Every release needs its `appcast.xml`. Without it, they can't look for updates.
- A release marked as a pre-release isn't "the latest": nobody is updated to it.
- The repository has to be public.

It also writes the version's Homebrew cask in `taguirrer/homebrew-tap` (`homebrew.yml`, with `scripts/make-cask.sh`) and, the first time, puts the website up (`site.yml`).

The tag has to be on `main`: the build number is its number of commits, and has to grow. If something fails before the draft is there, fix it, delete the tag and push it again.

A pull request that changes the workflow, `scripts/`, `Resources/` or `Package.swift` rehearses all this with a certificate made on the spot, without Apple and without publishing. The tests run on every pull request (`tests.yml`).

## What `scripts/release.sh` does

The workflow only prepares the keys and runs `scripts/release.sh 0.9.0`, which also works on a Mac with those keys in its keychain. It leaves everything in `.build/dist` and publishes nothing. In order, it:

1. Stops if there are uncommitted changes, or if the certificate or the notarization credentials are missing.
2. Runs the tests and builds the app with its version.
3. Signs it with the Developer ID certificate and the hardened runtime. Its only entitlement is the microphone.
4. Sends the app to Apple to be notarized and staples the answer to it, makes the disk image, and does the same with that.
5. Writes `appcast.xml`, signs it and the image with the update key, and checks that it is the key the app trusts.
6. Checks the app and the image as Gatekeeper would on another Mac.

`scripts/release.sh 0.9.0 --test` does it without an Apple account, signed with the "Musita Dev" certificate, not notarized and without `appcast.xml`. Other Macs block what it makes until it is allowed by hand. `--beta` makes the one that is given out meanwhile, with its `appcast.xml`: see [beta.md](beta.md).

## Once, before the first one

1. Join the [Apple Developer Program](https://developer.apple.com/programs/).
2. Make the certificate: Xcode › Settings › Accounts › Manage Certificates › + › *Developer ID Application*. Keep a copy of it, exported from Keychain Access, somewhere safe: Apple limits how many there can be.
3. Only to make releases on this Mac: make an app-specific password at [account.apple.com](https://account.apple.com), then store the credentials in the keychain. It asks for the Apple ID, that password and the team ID:

```bash
xcrun notarytool store-credentials musita-notary
```

4. Make the key updates are signed with, and write its public half where the build looks for it. The first command keeps the private one in the keychain:

```bash
$(find .build/artifacts -path '*/Sparkle/bin/generate_keys' | head -1) --account susurro
```

```bash
$(find .build/artifacts -path '*/Sparkle/bin/generate_keys' | head -1) --account susurro -p > Resources/update-key.pub
```

   Commit `Resources/update-key.pub`. Export the private one with `-x <file>` and keep it somewhere safe, out of the repository: **if it is lost, the copies already installed can't be updated**, and whoever has it can sign an update for them.

### The keys, on GitHub

They go in the repository's secrets. These commands ask for the value, or read it from a file, so it doesn't stay in the shell's history. Delete the files afterwards, except the copies you keep somewhere safe.

| Secret | What it is |
|---|---|
| `DEVELOPER_ID_P12` | The certificate with its private key, exported from Keychain Access as `.p12`, in base64 |
| `DEVELOPER_ID_P12_PASSWORD` | The password given when exporting it |
| `NOTARY_KEY` | An App Store Connect API key, the `.p8` file: [App Store Connect](https://appstoreconnect.apple.com/access/integrations/api) › Users and Access › Integrations › Team Keys, with the *Developer* role. It can only be downloaded once |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER` | The key's ID and the issuer ID, on that same page |
| `UPDATE_KEY` | The private update key, exported with `generate_keys --account susurro -x update.key` |

```bash
base64 -i certificate.p12 | gh secret set DEVELOPER_ID_P12
```

```bash
gh secret set DEVELOPER_ID_P12_PASSWORD
```

```bash
gh secret set NOTARY_KEY < AuthKey.p8
```

```bash
gh secret set NOTARY_KEY_ID
```

```bash
gh secret set NOTARY_ISSUER
```

```bash
gh secret set UPDATE_KEY < update.key
```

On a Mac without those keys in its keychain, `release.sh` takes `NOTARY_KEY` and `UPDATE_KEY_FILE` (the paths of both files), `NOTARY_KEY_ID` and `NOTARY_ISSUER` from the environment.

### Homebrew

`brew install --cask taguirrer/tap/musita` reads the public repository `taguirrer/homebrew-tap`. `homebrew.yml` writes in it with a deploy key, which opens that repository and no other:

```bash
gh repo create taguirrer/homebrew-tap --public --add-readme --description "Homebrew tap for Musita"
```

```bash
ssh-keygen -t ed25519 -N "" -C "musita releases" -f tap-key
```

```bash
gh repo deploy-key add tap-key.pub --repo taguirrer/homebrew-tap --title "Musita releases" --allow-write
```

```bash
gh secret set TAP_KEY < tap-key
```

Delete both `tap-key` files afterwards: if the key is lost, make another.

### The website

`site/` is plain HTML, in English and, under `es/`, in Spanish. `site.yml` publishes it when it changes on `main`, once the repository is public and has a version to download. Turn it on once, with the repository already public: Settings › Pages › Source › *GitHub Actions*.

To see it on this Mac:

```bash
python3 -m http.server 8799 --bind 127.0.0.1 --directory site
```

Its screenshots come from the app: `.build/Musita.app/Contents/MacOS/Musita --snapshot <folder> -uiLanguage en`.

### Donations

The button in Settings › General opens the website's `#donate`, which links to [GitHub Sponsors](https://github.com/sponsors/taguirrer), as do the README and `.github/FUNDING.yml`. The Sponsors page has to exist first.

## What differs from an app built with `install.sh`

- It shows its version instead of a commit, and updates itself with Sparkle instead of from a source folder.
- Nothing in it names the folders of the Mac it was built on. The symbols needed to read crash reports are kept with each release, in `Musita-0.9.0-symbols.zip`.
- macOS sees it as another app than one signed with "Musita Dev": changing from one to the other means granting the permissions again. History and settings stay.

## The installer's window

The picture and the position of the icons are in `Resources/dmg`. To change them, edit `scripts/make-dmg-background.swift` or the layout in `scripts/make-dmg.sh`, and run this, which needs `uv`:

```bash
scripts/make-dmg.sh --layout .build/Musita.app
```
