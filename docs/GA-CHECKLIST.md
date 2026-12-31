# Releasing AltSpaces

Pull requests run the Swift tests on macOS 26 and 27. The release workflow runs the same tests before signing, notarizing and publishing. Add user-facing release notes at `docs/releases/<tag>.md`. Releases without custom notes link to the changes since the previous version.

## v1.0.0 acceptance checks

Record the macOS build, Mac model, display configuration and results. Run the UI checks on macOS 27 Golden Gate and repeat them on macOS 26 Tahoe to check for regressions.

- **Space switching.** With separate Spaces and two displays, switch via menu rows on each display while the pointer stays on the other display. Test with direct desktop shortcuts enabled, then with them off and relative shortcuts on. Test left, right, a target multiple Spaces away, a full-screen target, and a display left of or above the primary. On macOS 27, confirm the Mission Control path selects the target Space with the pointer staying on its original display. Repeat with relative shortcuts off.
- **Mission Control.** Open from a desktop and a full-screen Space using the system gesture and AltSpaces’ shortcut. Check thumbnail labels, highlight alignment, next and previous navigation, release to switch, Escape, adding and closing a Space, and labels disappearing on exit. Check both displays and repeat with Reduce Motion enabled.
- **Accessibility.** Launch from a clean account, defer permission, and press the switcher shortcut. Confirm the explanation appears before Mission Control opens. Grant permission and confirm the shortcut works without a restart. Use VoiceOver to activate a Space row and independently reach its Edit button.
- **Menu bar.** Check default text on light and dark wallpapers, including an inactive display. Set a background color and check that the name is still readable. Toggle “Switch to Desktop 1” in System Settings and reopen the menu to check the hint.
- **Saved names.** Upgrade with existing names and styles. In a test account, replace the test `spaces.json` with malformed JSON and confirm renaming and applying defaults preserve the file byte for byte. Restore the original file and relaunch.
- **Battery.** Compare idle process energy counters on the prior and candidate builds. Repeat on battery with Accessibility granted and sample active switching separately. Keep displays, brightness, settings and sample duration fixed. Record CPU time, wakeups, and Energy Impact or process energy.
- **Release name.** The maintainer chose to keep AltSpaces after reviewing the preliminary U.S. trademark search.
- **Distribution.** Test installing a signed and notarized candidate from its disk image and updating to it from the prior release using a test appcast.

## Publish

After acceptance, merge a pull request into `main`. Every pull request merged into `main` triggers a release once its tests and signed build pass. The workflow selects the version from the PR’s label or source branch and the latest version tag.

| Label or source branch | Bump from v1.2.3 |
| --- | --- |
| `major` label, or `release/major/<name>` | v2.0.0 |
| `minor` label, or `release/minor/<name>` | v1.3.0 |
| Anything else | v1.2.4 |

If the label and the branch disagree, the bigger step counts. Running the workflow of an older release again changes neither the latest release nor the Homebrew cask.

If a release run stops halfway, run it again. It finishes a draft with its own files, and leaves a complete public release as it is. It fails if the version’s tag belongs to another commit, or if the release is public but incomplete; sort that out by hand.

Add the `major` label to the v1.0.0 pull request before merging it, while the current releases are on v0.x. The workflow tags the tested commit and publishes the disk image, update ZIP and appcast to GitHub Releases. Its Homebrew step updates the tap when configured.

The update window and the GitHub release show `docs/releases/<version>.md` if it exists. Otherwise they show the “Release notes” section of the pull request’s description, or its title if that section is empty.

For an explicit version, choose **Actions → Release → Run workflow** on `main`, or push a version tag pointing to a commit from `main`.

Configure `DEVELOPER_ID_P12_BASE64` and `DEVELOPER_ID_P12_PASSWORD` for signing, `NOTARY_KEY_P8_BASE64`, `NOTARY_KEY_ID` and `NOTARY_ISSUER` for notarization, and `SPARKLE_PRIVATE_KEY` for Sparkle update signing. `HOMEBREW_TAP_TOKEN` is optional. Preserve the signing identities across releases so updates and permissions continue to work.

## Idle comparison

On macOS 26.7.3 (25G342), measure 30 seconds after a five-second warm-up using each ad hoc signed debug build. The menu was closed, Accessibility was off, and the host was on AC power. Counters came from macOS process resource usage.

| 30 seconds idle | Before watcher removal (74eeb44) | GA candidate |
| --- | ---: | ---: |
| CPU time | 3.59 ms | 0.084 ms |
| Package idle wakeups | 68 | 1 |
| Interrupt wakeups | 2,052 | 8 |

This comparison measures idle CPU work and wakeups. Battery runtime and the energy cost of active switching still need measurement.
