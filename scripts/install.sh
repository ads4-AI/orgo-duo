#!/bin/zsh
# Builds Orgo Duo and installs it on the iPhone Duo plugged into this Mac.
#
# The app stops opening on the date this prints. Run it again after that; your
# API key and settings stay on the phone.
#
# Your Apple team comes from the signing certificate Xcode made on this Mac, and
# the app ID from your team. To choose them yourself, set TEAM and BUNDLE_ID, or
# put them in scripts/local.env, which git ignores.
set -euo pipefail
cd "${0:A:h}/.."

[[ -f scripts/local.env ]] && source scripts/local.env
team=${TEAM:-$(security find-certificate -c "Apple Development" -p 2>/dev/null \
  | openssl x509 -noout -subject -nameopt sep_multiline 2>/dev/null | sed -nE 's/^ *OU ?= ?//p' | head -1 || true)}
if [[ -z $team ]]; then
  print -u2 "No signing certificate found. In Xcode: Settings → Apple Accounts → your account → Manage Certificates → + → Apple Development."
  exit 1
fi
bundle=${BUNDLE_ID:-com.orgoduo.${team:l}}

list=$(mktemp)
trap 'rm -f "$list"' EXIT
xcrun devicectl list devices --json-output "$list" >/dev/null
device=${DEVICE:-$(jq -r '[.result.devices[]
  | select(.hardwareProperties.reality == "physical" and .hardwareProperties.productType == "iPhone19,4")
  | .hardwareProperties.udid][0] // empty' "$list")}
if [[ -z $device ]]; then
  print -u2 "No iPhone Duo found. Plug it in, unlock it, and try again."
  exit 1
fi

xcodegen generate --quiet
xcodebuild -project OrgoDuo.xcodeproj -scheme OrgoDuo -configuration Release \
  -destination "id=$device" -derivedDataPath DerivedData \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  DEVELOPMENT_TEAM="$team" PRODUCT_BUNDLE_IDENTIFIER="$bundle" -quiet build

app=DerivedData/Build/Products/Release-iphoneos/OrgoDuo.app
codesign --verify --strict "$app"
xcrun devicectl device install app --device "$device" "$app" >/dev/null

expires=$(security cms -D -i "$app/embedded.mobileprovision" 2>/dev/null | plutil -extract ExpirationDate raw -)
print "Installed $bundle. It opens until $expires."
