#!/usr/bin/env bash
#
# Writes android/key.properties (and the keystore it points at) from the
# repository secrets, so `flutter build apk --release` signs with the
# real release key.
#
# Android refuses to install an update signed with a different key than
# the installed copy. A runner generates a fresh debug keystore every
# run, so an APK built without these secrets can never update an
# installed build — the user would have to uninstall and lose their
# queue.
#
# Required environment:
#   KEYSTORE_BASE64     base64 of the .jks keystore
#   KEYSTORE_PASSWORD   store password
#   KEY_ALIAS           key alias inside the store
#   KEY_PASSWORD        key password
#
# With REQUIRE_SIGNING=1 a missing keystore is a hard failure, which is
# what a release build wants. Otherwise it warns and lets the build fall
# back to the debug key.

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

if [[ -z "${KEYSTORE_BASE64:-}" ]]; then
  if [[ "${REQUIRE_SIGNING:-0}" == "1" ]]; then
    echo "::error::ANDROID_KEYSTORE_BASE64 is not set. A release must be" \
         "signed with the real key, or it cannot update installed copies." >&2
    exit 1
  fi
  echo "::warning::No signing secrets configured; falling back to the" \
       "debug keystore. This APK cannot update an installed release."
  exit 0
fi

echo "$KEYSTORE_BASE64" | base64 -d > android/app/release-keystore.jks

# storeFile is resolved against the Gradle root project, which is android/.
cat > android/key.properties <<EOF
storeFile=app/release-keystore.jks
storePassword=${KEYSTORE_PASSWORD}
keyAlias=${KEY_ALIAS}
keyPassword=${KEY_PASSWORD}
EOF

echo "Release signing configured."
