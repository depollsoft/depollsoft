# Public repository preparation

Firebase client config files, OAuth client IDs, ad IDs, and the shared
`Android/debug.jks` development key are intentionally public. Production signing
keys and service-account credentials belong in GitHub Actions secrets or the
deployed service's secret store.

## Firebase API key restrictions

Public Firebase keys need an explicit API allowlist in Google Cloud. A scanner
exception in this repository does not configure those restrictions. Review the
live settings in each project's **APIs & Services > Credentials** page.

On September 18, 2026, all four Android and iOS client keys were restricted to
the Firebase client APIs in [Google's compatibility allowlist](https://firebase.google.com/docs/projects/api-keys#required-apis-for-firebase),
excluding the unused Firebase AI Logic and Phone Number Verification APIs.
Gemini, Maps, Translation, and other unrelated services are excluded. Production
and private variants share their platform's key; no key values were changed.

| Project | Android key resource ID | iOS key resource ID |
| --- | --- | --- |
| `pitch-perfect-94415` | `2` | `58` |
| `tag-master` | `2` | `49` |

The keys have no application restrictions. Firebase's browser-based sign-in
flows can fail with Android package/certificate or iOS bundle-ID restrictions;
Google documents this requirement for [Android](https://firebase.google.com/docs/auth/android/phone-auth)
and [iOS](https://firebase.google.com/docs/auth/ios/phone-auth). Test all supported
sign-in flows, existing production builds, and private builds before adding
application restrictions or narrowing the Firebase API allowlist further.

Deployed Firestore rules were checked against the files under `Firebase/`:
users can access only their own user records, and other paths are denied.
Read-only probes confirmed that Firebase Auth configuration still loads and
unauthenticated user-document reads are denied. These probes do not replace
end-to-end sign-in tests. App Check enforcement is not enabled; introduce its
client integration and verify adoption before enabling enforcement.

## Android signing

Release builds require `ANDROID_UPLOAD_KEYSTORE_PATH`,
`ANDROID_UPLOAD_KEYSTORE_PASSWORD`, `ANDROID_UPLOAD_KEY_ALIAS`, and
`ANDROID_UPLOAD_KEY_PASSWORD`. They no longer fall back to the development key.

Private APKs for sideloading explicitly select development signing:

```sh
cd Android
./gradlew :PitchPerfect:assemblePrivate :TagMaster:assemblePrivate \
  :PitchPerfectWear:assemblePrivate -PDEPOLLSOFT_PRIVATE_DEBUG_SIGNING=true
```

The PR preview workflow supplies this flag. Play upload workflows supply the
upload credentials and leave the flag unset. Normal debug builds retain their
existing signing configuration.

## Preventing new leaks

The `Check repository secrets` workflow runs on GitHub-hosted runners. It checks
the current files and new PR commits, including secrets deleted later in a PR.
Its Gitleaks binary is pinned by version and SHA-256. It accepts Firebase API
keys only in client config paths; private keys and unrelated tokens in those
same files are still checked.

`scripts/ci/check_sensitive_files.py` also rejects tracked user exports, local
environment files, legacy credential files, and non-debug signing material.
Ignore rules prevent accidental additions. Neither ignore rules nor the scanner
can identify every possible export filename or confidential value.

## History cleanup and publication

The removed `Firebase/pitchperfect/allUsers` file contained user identifiers and
must be removed from published history. Historical Parse master-key and Fabric
build-secret material must also be purged. Fabric copies existed in the Android
properties files and the iOS Xcode project build scripts.

A normal cleanup commit does not erase these earlier versions. Before making
the existing repository public:

1. Apply and verify the prepared history rewrite across all published branches
   and tags. Coordinate with collaborators because commit IDs change. Re-clone
   or rebase active work onto the cleaned history; merging old branches can
   restore the removed history.
2. Resolve GitHub's retained pull-request refs and cached views with GitHub
   Support where needed. Those refs cannot be replaced with a normal Git push.
3. Confirm the retired Parse/Fabric credentials have no surviving valid use.
4. Review existing Actions artifacts and logs before their visibility changes.
5. Enable GitHub secret scanning and push protection where available.

## GitHub-hosted runners and public pull requests

All workflows use GitHub-hosted runners. Android, API, uploads and metadata
use `ubuntu-latest`. iOS builds, tests and screenshots use `xcode-27` with
Xcode 27.1 selected. The separate production signing provisioning job uses
`macos-latest`. The manual runner checks also cover Windows. Android screenshots
use Linux with KVM. Each job gets a fresh machine. Signing and deployment
credentials remain in GitHub Actions secrets.

External PR builds remain disabled in the mobile and release workflows.
The secret scanner still checks external PRs. The runner smoke workflow is
manual only.

Keep public-repository access disabled on the organization's self-hosted runner
groups, or remove this repository from their allowed repositories. Workflow
conditions alone cannot prevent a PR from requesting a self-hosted runner.
No workflow in the default branch requires access to those runners.
