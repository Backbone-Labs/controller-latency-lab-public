# Build and validate locally

## Requirements

Use a Mac with full Xcode and an iOS SDK compatible with the test phone. The app deployment target is iOS 17. Python 3.9 or later runs the analyzer without third-party packages.

```sh
git clone https://github.com/Backbone-Labs/controller-latency-lab-public.git
cd controller-latency-lab-public
open ControllerTimingLab.xcodeproj
```

## Local signing

Keep development-team and bundle-identifier overrides in the ignored local configuration:

```sh
cp Config/Signing.local.xcconfig.example Config/Signing.local.xcconfig
open -e Config/Signing.local.xcconfig
```

Replace the placeholders with your development team and a unique bundle identifier. Sign into the corresponding Apple account in Xcode, select the ControllerTimingLab scheme and your connected iPhone, and follow Xcode's signing and device-trust prompts. Shared source has no configured signing team, certificates, or provisioning profiles.

Install a Release build, stop the debugger, and open Timing Lab from the Home Screen before recording. The app saves microphone audio and device/run metadata locally. Inspect recordings before sharing them; raw exports are ignored by Git and are not included in this repository.

## Software checks

```sh
sh check.sh
xcodebuild -project ControllerTimingLab.xcodeproj \
  -scheme ControllerTimingLab -configuration Release \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath DerivedData CODE_SIGNING_ALLOWED=NO build
```

The checks cover Swift recording/sequence logic, ZIP/JSON behavior, project validation, Python synthetic signal analysis, and Simulator compilation. They do not calibrate microphone timestamps or validate physical controller latency.

GitHub Actions runs the same software checks and an unsigned Simulator build. It does not publish an iPhone-installable app. See [README.md](README.md) for a device pilot and [PROTOCOL.md](PROTOCOL.md) for experimental limits.

## Public snapshot maintenance

Maintain this repository as a reviewed source snapshot. Copy only intended source/documentation changes into it and inspect the diff before pushing. Do not mirror another repository's branches, tags, or history into this repository. Keep recordings, signing files, internal notes, and build outputs outside published commits.
