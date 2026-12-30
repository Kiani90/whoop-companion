# OpenStrap Pulse Companion

Offline-first Flutter companion for local wearable data, HealthKit/Health Connect,
Strava activity sync, haptic alarms, and daily notes.

## Local development

From `mobile_app/`, run:

```shell
flutter pub get
flutter test
flutter analyze
```

## Unsigned iOS build

The GitHub Actions workflow at `.github/workflows/build-ios.yml` builds on
`macos-latest`, packages `Payload/Runner.app` into `whoop-companion.ipa`, and
publishes it as the `whoop-companion` workflow artifact. Download it from the
successful workflow run's **Artifacts** section.

The artifact is intentionally unsigned. An unsigned IPA cannot be installed on
a physical iPhone as-is; sideloading requires signing with an Apple development
certificate and a matching provisioning profile.

Recovery, strain, respiratory, stress, illness-radar, and training-load values
are experimental wellness estimates. They are not medical advice or a
diagnosis.
