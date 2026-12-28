#!/bin/zsh
# Builds Orgo Duo for the iOS Simulator and runs the RFB, auth, and TCP tests.
set -euo pipefail
cd "${0:A:h}"

if ! command -v xcodegen >/dev/null; then
  print -u2 "xcodegen is required. Install it with: brew install xcodegen"
  exit 1
fi

xcodegen generate --quiet

destination=${DESTINATION:-}
if [[ -z $destination ]]; then
  destination="platform=iOS Simulator,name=iPhone 27.2"
fi

xcodebuild -project OrgoDuo.xcodeproj -scheme OrgoDuo -configuration Debug \
  -destination "$destination" -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO build

xcodebuild -project OrgoDuo.xcodeproj -scheme OrgoDuo -configuration Debug \
  -destination "$destination" -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO test

print "Build and tests succeeded."
