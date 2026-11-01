# Releasing

Artifacts are published as GitHub releases. There is no app store
involved, so the signing key is the only thing that makes an update
installable over an earlier build — set it up once, before the first
release.

## One-time: the release signing key

Android refuses to install an update signed with a different key than
the copy already on the device. A CI runner makes a fresh debug keystore
every run, so an APK built without a stable key can never update an
installed build — users would have to uninstall, losing their queue.

Create the key once, with:

```bash
./run_task.sh keystore
```

That writes the keystore to `$HOME/.secrets/mytube-release-keystore.jks`
— deliberately **outside** the repo, so it cannot be committed by
accident — and an `android/key.properties` that points at it:

```properties
storeFile=$HOME/.secrets/mytube-release-keystore.jks
```

Gradle expands `$HOME` and `~`, so that one file works unchanged on
every machine you build from.

**Back up both files, with the password. If you lose them, existing
installs can never be updated again** — only uninstalled and
reinstalled, which throws away the queue and the downloads.

## Building from a second machine

Neither file is in git. To build signed APKs from another machine (say
macOS as well as Linux), copy both across by hand, through something
private — not the repo:

```bash
# on the second machine, after cloning
mkdir -p ~/.secrets
scp you@first-machine:~/.secrets/mytube-release-keystore.jks ~/.secrets/
scp you@first-machine:path/to/mytube/android/key.properties android/
```

`key.properties` needs no edits: `$HOME` resolves to the right place on
each machine. Both machines then produce APKs that update each other's
installs, because they share the one key.

Do **not** run `./run_task.sh keystore` on the second machine — that
would mint a *different* key, and APKs signed with it could not update
anything installed from the first.

## For CI

Then add four repository secrets under
*Settings → Secrets and variables → Actions*:

| Secret | Value |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | `base64 -w0 < ~/.secrets/mytube-release-keystore.jks` (Linux) or `base64 -i ~/.secrets/mytube-release-keystore.jks` (macOS) |
| `ANDROID_KEYSTORE_PASSWORD` | the store password |
| `ANDROID_KEY_ALIAS` | `mytube` |
| `ANDROID_KEY_PASSWORD` | the key password |

Never commit the keystore or `android/key.properties`; both are ignored
by git, and CI writes them at build time from these secrets.

## Cutting a release

The artifact filenames carry the version from `pubspec.yaml`, so the tag
has to agree with it — the workflow checks this and fails the release if
it doesn't.

```bash
# 1. bump the version
vim pubspec.yaml          # e.g. version: 0.2.0+2

# 2. commit it
git commit -am "chore: release 0.2.0"

# 3. tag and push
git tag v0.2.0
git push origin main --tags

# 4. start the release on the tag (pushing it starts nothing)
gh workflow run release.yml --ref v0.2.0
```

Step 4 can also be done from the Actions tab: *release → Run workflow*,
with the tag picked as the ref. `release.yml` then builds the Android APK and the Linux AppImage and
.deb, and publishes them to a new GitHub release. Its notes open with
[`.github/release-notes.md`](../.github/release-notes.md) — which file
is which, and the one Terminal command a Mac needs — followed by
GitHub's generated list of changes. Edit that file to change what every
release page says first.

Then, on a Mac, add the dmg. It is built from a clean checkout of the
tag in `/tmp`, with a pub cache of its own, because the compilers write
source paths into the binaries and a path under your home folder names
you:

```bash
tag=v0.2.0
git worktree add --detach /tmp/mytube-release "$tag"
(cd /tmp/mytube-release && export PUB_CACHE=/tmp/mytube-pub-cache \
  && flutter pub get && ./run_task.sh macos-build)

# must print nothing: an app that names this machine is not uploaded
grep -rlaF -e "$HOME" -e "$PWD" -e "$(pwd -P)" \
  /tmp/mytube-release/build/macos/Build/Products/Release/MyTube.app

# add the dmg, and its line in SHA256SUMS.txt
dmg=MyTube_${tag#v}_macos_arm64.dmg
cp "/tmp/mytube-release/build/outputs/$dmg" build/outputs/
sums=$(mktemp -d)
gh release download "$tag" --pattern SHA256SUMS.txt --dir "$sums"
{ grep -vF "$dmg" "$sums/SHA256SUMS.txt"
  (cd build/outputs && shasum -a 256 "$dmg"); } > "$sums/merged"
mv "$sums/merged" "$sums/SHA256SUMS.txt"
gh release upload "$tag" "build/outputs/$dmg" "$sums/SHA256SUMS.txt" --clobber
git worktree remove --force /tmp/mytube-release
```

`macos-build` rather than `dmg`: the build runs the tag's own copy of
`run_task.sh`, and older tags only know that name. The release page
links to the dmg from the start, so add it as soon as the release is up.

Bump the `+N` build number too. Android uses it as `versionCode`, and it
must increase or the device will refuse the update as a downgrade.

## What runs when

Nothing runs on its own: no workflow starts on a push, a pull request
or a tag. Each one is started by hand.

| Workflow | Trigger | Does |
| --- | --- | --- |
| `ci.yml` | run by hand | analyze and test, then the APK and Linux bundle, kept as run artifacts for 7 days |
| `release.yml` | run by hand on a `v*` tag | the same builds, signed, attached to a GitHub release |
| by hand, on a Mac | once the release is up | the Mac dmg, built from the tag, added to that release (above) |
| `release.yml` | run by hand on a branch | the same builds, published nowhere: a dry run. Grab anything you want to inspect the same day — the run artifacts are kept for 1 day |

Both build `--release` only; there is no debug build anywhere in the
pipeline.

CI tolerates missing signing secrets and warns, so the repo has working
CI before the key exists. `release.yml` treats them as required and
fails loudly — publishing an unsignable-as-update APK is worse than not
publishing.

## Local builds

`./run_task.sh` with no arguments lists every task. `apk`, `appimage`,
`deb` and `macos-build` all write to `build/outputs/` using the same
naming as CI. A local build with no `android/key.properties` falls back
to the debug key: fine for testing on your own device, not for handing
out.
