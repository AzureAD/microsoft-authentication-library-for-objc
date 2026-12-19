#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IOS_DIR="$ROOT_DIR/AuthPlatform/iOS"
PROJECT="$IOS_DIR/AuthPlatform.xcodeproj"
DERIVED="$ROOT_DIR/.build/AuthPlatformDerivedData"
SIMULATOR_NAME="${SIMULATOR_NAME:-iPhone 17}"

if [[ "$(uname -s)" != "Darwin" ]]; then
  cat >&2 <<'EOF'
AuthPlatform native iOS builds require macOS with Xcode and the iOS SDK.
This Termalin host is Linux and cannot run xcodebuild or SwiftUI/UIKit builds.
Use the repository's macos-26 GitHub Actions workflow, or connect a macOS host
to Termalin and run this script there. No Linux SDK substitute can produce an
installable iPhone app.
EOF
  exit 69
fi

command -v xcodebuild >/dev/null || { echo "Xcode command-line tools are required." >&2; exit 69; }
command -v xcodegen >/dev/null || { echo "Install XcodeGen with: brew install xcodegen" >&2; exit 69; }

xcodebuild -version
swift --version
xcodegen generate --spec "$IOS_DIR/project.yml" --project "$IOS_DIR"
xcodebuild -resolvePackageDependencies -project "$PROJECT" -scheme AuthPlatform

# Compile for the iPhone device SDK without signing. This validates device-target
# source compatibility but does not create an installable signed IPA.
xcodebuild \
  -project "$PROJECT" \
  -scheme AuthPlatform \
  -destination 'generic/platform=iOS' \
  -configuration Debug \
  -derivedDataPath "$DERIVED-device" \
  CODE_SIGNING_ALLOWED=NO \
  build

# Build the simulator app and embedded Credential Provider extension.
xcodebuild \
  -project "$PROJECT" \
  -scheme AuthPlatform \
  -destination 'generic/platform=iOS Simulator' \
  -configuration Debug \
  -derivedDataPath "$DERIVED-simulator" \
  CODE_SIGNING_ALLOWED=NO \
  build

# Execute CryptoKit/vault tests on an available simulator.
xcodebuild test \
  -project "$PROJECT" \
  -scheme AuthPlatformTests \
  -destination "platform=iOS Simulator,name=$SIMULATOR_NAME" \
  -derivedDataPath "$DERIVED-tests" \
  CODE_SIGNING_ALLOWED=YES \
  CODE_SIGNING_IDENTITY="-"

echo "AuthPlatform iOS simulator build, unsigned device build, and tests passed."
echo "Physical-device installation still requires valid signing/provisioning."
