#!/bin/sh
set -eu
cd "$(dirname "$0")"
task_check_dir=$(mktemp -d)
trap 'rm -rf "$task_check_dir"' EXIT
swiftc -parse-as-library Sources/TimingCore/Recording.swift Sources/TimingCore/GuidedSequence.swift Tests/CoreChecks/main.swift -o "$task_check_dir/core-checks"
"$task_check_dir/core-checks"
swiftc -frontend -parse App/Capture.swift App/ControllerTimingLabApp.swift Sources/TimingCore/Recording.swift Sources/TimingCore/GuidedSequence.swift
plutil -lint App/Info.plist ControllerTimingLab.xcodeproj/project.pbxproj
swift test -q
python3 -m unittest discover -s analysis -p 'test_*.py' -v
echo 'PASS: local checks. Native iOS typecheck, build and device validation still require Xcode.'
