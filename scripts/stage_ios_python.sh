#!/usr/bin/env bash
#
# Stages the Python half of the iOS build: the worker in ios/python and
# the packages it needs, laid out the way the serious_python_darwin pod
# bundles them (third_party/serious_python_darwin).
#
# Run before every iOS build -- ./run_task.sh ios does. The pod copies
# what is staged here into the app; nothing here is read at run time.
#
# Prints the two environment variables the pod needs, for eval:
#   eval "$(scripts/stage_ios_python.sh)"

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

STAGE="$PWD/build/ios_python"
SITE="$STAGE/site-packages"
APP="$STAGE/app"
PLUGIN="$PWD/third_party/serious_python_darwin/darwin"

rm -rf "$STAGE"
mkdir -p "$SITE" "$APP"

# Everything in requirements.txt is pure Python, so one install serves
# every architecture. The pod still wants a directory per slice.
python3 -m pip install --quiet --disable-pip-version-check \
  --no-deps --only-binary=:all: \
  --target "$SITE/common" -r ios/python/requirements.txt >&2
# pip's console scripts and man pages mean nothing inside an app.
rm -rf "$SITE/common/bin" "$SITE/common/share"
find "$SITE/common" -name __pycache__ -type d -prune -exec rm -rf {} +
for slice in iphoneos.arm64 iphonesimulator.arm64 iphonesimulator.x86_64; do
  cp -R "$SITE/common" "$SITE/$slice"
done
rm -rf "$SITE/common"

cp ios/python/*.py "$APP/"

export SERIOUS_PYTHON_SITE_PACKAGES="$SITE"
export SERIOUS_PYTHON_APP="$APP"

# The pod does this itself, but only when CocoaPods re-runs it, which
# Flutter skips when nothing in the Podfile changed. Running it here is
# what gets an edit to ios/python into the very next build. Both scripts
# are idempotent, and the Python download they start is cached.
python_version=$(sed -n 's/^default_python_version=//p' "$PLUGIN/python_versions.properties")
full_version=$(sed -n "s/^${python_version}.full_version=//p" "$PLUGIN/python_versions.properties")
build_date=$(sed -n 's/^python_build_release_date=//p' "$PLUGIN/python_versions.properties")
bridge_version=$(sed -n 's/^dart_bridge_version=//p' "$PLUGIN/python_versions.properties")
(
  cd "$PLUGIN"
  ./prepare_ios.sh "$python_version" "$full_version" "$build_date" "$bridge_version" >&2
  ./sync_site_packages.sh >&2
)

echo "export SERIOUS_PYTHON_SITE_PACKAGES='$SITE'"
echo "export SERIOUS_PYTHON_APP='$APP'"
