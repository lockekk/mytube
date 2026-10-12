# Going public

A checklist for the one-way door: flipping this repository from private
to public. Written while it is still private, so the order matters —
several of these are cheap now and expensive or impossible afterwards.

[RELEASING.md](RELEASING.md) covers cutting a release once the repo is
public. This covers everything that has to be true *before* the first
one.

## Why the order matters

Two things cannot be undone once the repo is public:

- **Git history is copied by anyone who clones or forks.** Whatever is
  in history the moment you flip the switch is public permanently —
  rewriting afterwards fixes your copy and nobody else's, and GitHub
  serves unreachable commits by SHA for a long time. So the decision
  about history has to be taken now, either way. It has been: see
  *Git authorship* below.
- **Published release artifacts are mirrored and archived.** An APK with
  something in it you did not intend to ship cannot be recalled.

Everything below is cheap to do while the repo is private.

## 1. Identity sweep

### What is actually being protected

Be precise about this, because it decides how much work is worth doing.

**Already public, and not worth chasing.** The repo is published from
`github.com/lockekk/mytube`, under a personal account that already has
public repositories. The GitHub handle, the profile name and the Gmail
address in the commit history are all reachable from those other repos
anyway, and anyone can connect the account to this project without
reading a single commit. There is no anonymity here to preserve.

**Must never appear.** The legal name on the passport, the work email
address, and machine-local paths like `/home/<user>`. None of these are
in the repository today.

The distinction matters because it moves the real risk away from git
entirely. The passport name cannot leak through a commit — it has never
been in one. It can only leak through the two surfaces that demand
**verified legal identity**:

- **Code signing.** An Apple Developer ID certificate embeds the legal
  name of an individual account holder into every binary it signs. A
  Windows OV certificate does the same. See *The signing certificates*
  below — the answer for both is to stay unsigned.
- **Taking money.** A personal PayPal account shows the recipient's
  legal name on the payment page and the receipt. Stripe does not — it
  verifies identity privately and shows the platform's name to the
  donor. See [§3](#3-readme-and-donations).

Those two are where the attention belongs. Git is not a threat here.

**Current state: the working tree is clean.** Checked and confirmed:

| Surface | State |
| --- | --- |
| Tracked files — names, emails, `/home/...` paths | clean |
| `scripts/create_deb.sh` maintainer field | `Maintainer: MyTube` |
| `macos/Runner/Configs/AppInfo.xcconfig` copyright | `Copyright © 2026 com.mytube` |
| Android keystore subject | `CN=MyTube` |
| `macos/Runner.xcodeproj` | no `DEVELOPMENT_TEAM`, release is ad-hoc signed |
| `.idea/`, `*.iml` | not tracked |
| Mac dmg, built on your own machine | `macos-release` builds it in `/tmp` and refuses to upload an app carrying `$HOME` or the checkout path |

Re-run before flipping the switch, since any of these can regress:

```bash
# The passport name, the work domain, and machine-local paths.
# Deliberately does NOT look for the GitHub handle or the Gmail
# address — see "What is actually being protected" above.
git ls-files -z | xargs -0 grep -nliE '<passport-name>|<work-domain>|/home/locke'

# An Apple team ID or Developer ID written in by Xcode's automatic
# signing. This is the one that silently regresses.
grep -rn 'DEVELOPMENT_TEAM\|Developer ID' macos/

# The .deb maintainer field and the macOS copyright string
grep -n 'Maintainer' scripts/create_deb.sh
grep -n 'PRODUCT_COPYRIGHT' macos/Runner/Configs/AppInfo.xcconfig
```

### Git authorship — considered and declined

`git log` shows two identities: `lockekk
<lockekk@users.noreply.github.com>` on 18 commits, and `Locke Huang
<locke.huang@gmail.com>` on the other 36, as both author and committer.

**Decision: leave it alone.** Rewriting with `git filter-repo --mailmap`
was considered and rejected, because it buys nothing here:

- That name and address are already public across other repositories on
  the same account, so removing them from this one changes nothing about
  what can be found.
- The repo is published from `github.com/lockekk/mytube`. The account is
  the link, not the commits.
- Neither string is the passport name, which is what §1 is actually
  protecting, and which has never been in this repository.

Against that, a rewrite would have cost a force push of every branch, a
broken clone on the Mac, and — if that clone were refreshed by deleting
and re-cloning rather than resetting — the loss of the git-ignored
`android/key.properties`.

**If this is ever reconsidered**, the only moment it is cheap is before
the repo goes public. Afterwards it fixes your copy and nobody else's:
clones and forks keep the old history, and GitHub serves unreachable
commits by SHA for a long time. The procedure would be a mailmap through
`git filter-repo`, run on a clean tree with every other machine pushed
first, then `git push --force` and a `git reset --hard origin/<branch>`
on each other clone.

### Going forward

Nothing above stops new commits being consistent. Setting this costs
nothing and keeps future history tidy:

```bash
git config user.name  "lockekk"
git config user.email "lockekk@users.noreply.github.com"
```

GitHub's *Settings → Emails → Block command line pushes that expose my
email* would enforce it, but note that it rejects any push containing a
commit authored with the Gmail address — including, potentially, work
already sitting unpushed on another machine. Given the address is
already public, this is optional rather than protective.

One consequence to accept knowingly:
[`release.yml`](../.github/workflows/release.yml) sets
`generate_release_notes: true`, so **generated release notes list commit
author names** — both identities will appear on public release pages.
That follows from the decision above and is fine; it is only noted so it
is not a surprise.


### The signing certificates

Both Android and macOS are already arranged so they leak nothing, and
both should stay that way:

- **Android** — the keystore subject is `CN=MyTube`. Anyone can read it
  with `keytool -printcert -jarfile MyTube.apk`; it says MyTube and
  nothing else. Nothing to change.
- **macOS** — the dmg is **ad-hoc signed**, not Developer ID signed.
  An individual Apple Developer ID certificate embeds
  `Developer ID Application: <legal name> (TEAMID)` into every binary,
  readable by anyone with `codesign -dv --verbose=4`. Staying ad-hoc
  costs users one Terminal command — `xattr -dr com.apple.quarantine
  /Applications/MyTube.app`, which the README and every release page
  give — and keeps the name out entirely.
  **Watch the footgun:** the Runner target's release config is
  `CODE_SIGN_STYLE = Automatic`, so opening this project in Xcode on a
  Mac signed into a developer account can write `DEVELOPMENT_TEAM` into
  the committed `project.pbxproj`. The grep above catches it.
- **Windows**, if it ever ships — same trade-off. Unsigned means a
  SmartScreen click; every certificate that removes it carries a
  verified legal name. See [WINDOWS.md](WINDOWS.md).

## 2. Licensing — done

- [`LICENSE`](../LICENSE) — GPL-3.0.
- [`THIRD_PARTY.md`](../THIRD_PARTY.md) — what is bundled per platform
  and under what terms.

This was not a preference. `youtubedl-android`, which the Android build
links against, is GPL-3.0, and that propagates to the combined work.
Two consequences worth keeping in mind:

- Do not add a dependency under a GPL-incompatible licence.
- The Android APK bundles yt-dlp, Python, ffmpeg and libmpv, so the
  source must be available to anyone who receives a binary. A public
  repo built from the published tag satisfies this — provided the tag
  that built the APK is the tag that ships.

The exact ffmpeg and libmpv build variants are confirmed from the
libraries in a built APK and the macOS frameworks, and named in
`THIRD_PARTY.md`: youtubedl-android's ffmpeg is GPL-3.0-or-later,
libmpv and the FFmpeg inside it are LGPL. None is `nonfree`.

## 3. README and donations

[`README.md`](../README.md) is rewritten for a stranger arriving from a
release link, and the License section now names GPL-3.0.

**Decision: Ko-fi plus GitHub Sponsors**, both pointing at the same
place, surfaced in two spots — the repo and the app. The app matters
because someone who sideloads an APK visits the GitHub page exactly
once and never again; the daily user is only ever in Settings.

### Ko-fi, with Stripe as the payout — set up at ko-fi.com/lockekk

**The payout method is the privacy decision, not the platform.** Ko-fi
offers two, and they differ in exactly the way that matters here:

| Payout | What a donor sees |
| --- | --- |
| **Stripe** ← chosen | The Stripe account's statement descriptor, set in Stripe → *Settings → Public details*. Set it to *MYTUBE*; left alone it can carry the account holder's name. |
| PayPal (personal) | The recipient's **full legal name**, on the payment page and the receipt. |

Ko-fi's PayPal option sends money straight to the PayPal account, so
PayPal has to tell the payer who they are paying. With Stripe the
statement shows whatever descriptor the Stripe account is given — Ko-fi
says it has no say in it — and the receipt shows the Ko-fi display name
and the account's email, so that email should be one that can be
public. Stripe itself needs a legal name, date of birth, address and a
bank account — that is between you and Stripe, and none of it is
public.

Stripe is a payment processor, not a consumer account to open in
advance. Ko-fi creates it during signup; there is no separate visit to
stripe.com.

Steps, when there is time for them:

1. <https://ko-fi.com> → **Sign up**.
2. Pick the **page name** — it becomes `ko-fi.com/<handle>`.
   Something like `mytube`.
3. **Settings → Profile** → set the **display name** to *MyTube* or
   *lockekk*. This one is public.
4. **Settings → Payments** → connect **Stripe** and complete its form.
   Roughly ten minutes. Then, in Stripe, set the public business name
   and statement descriptor to *MYTUBE*, and leave the support phone off
   receipts.
5. Then wire the handle into the three places listed below.

*Fallback if the Stripe form is more than it is worth:* convert the
existing PayPal to a **business** account, free and open to sole
traders, and set the business name to *MyTube* — business accounts show
the business name to buyers rather than the account holder's. Confirm
that is what PayPal actually displays before relying on it.

### Outstanding

- **Enable GitHub Sponsors** at <https://github.com/sponsors>. Optional,
  and slower than Ko-fi — it needs Stripe Connect plus a tax form
  (a W-8BEN for a non-US resident). Then uncomment `github: [lockekk]`
  in [`.github/FUNDING.yml`](../.github/FUNDING.yml); it stays commented
  until then, because the button would otherwise link to a page saying
  you are not accepting sponsorships. Ko-fi alone is fine.
- **Screenshots.** A README for a phone app that shows no phone is a
  hard sell. Two or three: the queue mid-download, the player, the QR
  hand-off. The placeholder comment is near the top of the README.

Done: `ko_fi: lockekk` in FUNDING.yml, the README Support section, and
a *Support MyTube* row beside the GitHub one in Settings → About.

## 4. First public release

1. Confirm the four signing secrets exist under *Settings → Secrets and
   variables → Actions* (see [RELEASING.md](RELEASING.md)).
   `release.yml` fails hard without them, which is deliberate.
2. Bump `pubspec.yaml`, including the `+N` build number — Android uses
   it as `versionCode` and refuses a non-increasing update.
3. Tag and push. CI builds Android and Linux, writes
   `SHA256SUMS.txt`, and publishes. Then, on the Mac,
   `./run_task.sh macos-release` adds the dmg.
4. Download the published APK and verify it before telling anyone:
   ```bash
   apksigner verify --print-certs MyTube_*.apk
   sha256sum -c SHA256SUMS.txt
   ```
5. Put the certificate fingerprint in the README so others can check
   that a future APK came from you.

## What stays private forever

- `~/.secrets/mytube-release-keystore.jks` and its password. Losing it
  means no installed copy can ever be updated again — only uninstalled,
  which throws away the user's queue and downloads.
- `android/key.properties`. Git-ignored, and it contains the password in
  plain text.

Both are already in [`.gitignore`](../.gitignore) along with
`**/*.keystore` and `**/*.jks`.

## Worth knowing

GitHub took youtube-dl down under a DMCA request in 2020 and restored it
a few weeks later. A downloader app is a much smaller target, but it is
not a zero risk. Keeping the README factual — a personal offline-viewing
tool, no claims about bypassing anything, no mention of DRM — is the
cheapest insurance, and it is how the README is written today.
