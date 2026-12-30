# OpenStrap Pulse Companion

An independent, locally oriented Flutter companion for supported wearable
devices. It is not affiliated with or endorsed by any device or service
manufacturer. Brand names in integration settings identify third-party
services only.

## Features

- Local heart-rate, R-R interval, movement, sleep, and workout views with
  interactive trends and wellness estimates.
- Bluetooth heart-rate broadcasting, haptic alarm controls, breathing
  exercises, and configurable recovery reminders.
- Optional Strava and HealthKit/Health Connect integrations, activity import
  and export, and a local daily journal.
- Performance, autonomic, metabolic, bloodwork, and cycle-phase tools. These
  are exploratory estimates, not clinical measurements or medical advice.
- Optional AI Coach integration. Provider keys are stored in the device
  keychain; a user-approved summary is sent to the selected AI provider when
  requesting a response.
- Local PDF reports and password-encrypted database backups.

Wake-up webhooks and Shortcuts are attempted once when the scheduled time is
detected or when the strap reports alarm dismissal. Mobile operating systems
may suspend app timers in the background; a missed deadline is checked when
the app resumes, but execution is not guaranteed while the app is terminated.

## Local development

Install Flutter and Python, then run:

```shell
cd mobile_app
flutter pub get
flutter analyze
flutter test
```

From the repository root, install the Python test dependencies and run the
protocol and capture-tool tests:

```shell
python -m pip install -r requirements.txt
python -m pytest
```

The checked-in BLE test data is synthetic and contains no device addresses or
personal biometric history. Live capture output is written under `captures/`
and is excluded from version control.

## iOS build and sideloading

The GitHub Actions workflow at `.github/workflows/build-ios.yml` builds an
unsigned iOS app on macOS and publishes `whoop-companion.ipa` as a workflow
artifact. Download the artifact from the successful run's **Artifacts**
section.

The artifact is unsigned and cannot be installed on an iPhone as-is. To
sideload it, sign it with an Apple development certificate and a provisioning
profile for the app's bundle identifier, then install the signed IPA with a
compatible sideloading tool. Some Windows sideloading tools can perform
Apple-ID-based signing; free provisioning can expire and require reinstalling.
Capabilities such as App Groups may require an eligible Apple Developer
account and matching entitlements. This repository does not include signing
credentials or provisioning profiles.

## License

This project is distributed under GPL-3.0-only. See [LICENSE](./LICENSE) for
the SPDX identifier and the official license text link.
