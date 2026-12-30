#!/bin/sh
# ./build.sh mac | ios | test   Low priority and few jobs, so the Mac stays usable.
cd "$(dirname "$0")" || exit 1
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
case "$1" in
  mac) set -- -scheme LocalAI-macOS -destination 'platform=macOS,arch=arm64' build ;;
  ios) set -- -scheme LocalAI-iOS -destination 'generic/platform=iOS Simulator' ARCHS=arm64 build ;;
  test) set -- -scheme LocalAI-macOS -destination 'platform=macOS,arch=arm64' test ;;
  *) echo "Use: ./build.sh mac|ios|test"; exit 1 ;;
esac
xcodegen -q && exec nice -n 10 xcodebuild -project LocalAI.xcodeproj -derivedDataPath .build -jobs 3 -allowProvisioningUpdates -quiet "$@"
