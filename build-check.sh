#!/bin/bash
set -euo pipefail

source_dir="$(cd "$(dirname "$0")" && pwd)"
experiments="$(cd "${MAIN_HUB_EXPERIMENTS:-$source_dir/../experiments}" && pwd)"
app="$HOME/Applications/Main Hub Check.app"
workspace="$HOME/Library/Application Support/Main Hub Check/workspace"
bundle_id="org.dunloplab.mainhub.check"
source "$source_dir/build-signing.sh"
signing_identity="$(MAIN_HUB_SIGNING_IDENTITY="${MAIN_HUB_CHECK_SIGNING_IDENTITY:-${MAIN_HUB_SIGNING_IDENTITY:-}}" main_hub_signing_identity)"

if [[ ! -x "$experiments/.pixi/envs/hub/bin/python" ]]; then
    printf '%s\n' 'Install the locked hub environment in the experiments checkout with pixi install -e hub --locked.' >&2
    exit 1
fi

scratch="$(mktemp -d /private/tmp/main-hub-check-build.XXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT
built="$scratch/Main Hub.app"
bash "$source_dir/build.sh" "$scratch" >/dev/null
cp "$source_dir/assets/MainHubCheck.icns" "$built/Contents/Resources/AppIcon.icns"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $bundle_id" \
    -c "Set :CFBundleName Main Hub Check" "$built/Contents/Info.plist"
codesign --force --sign "$signing_identity" "$built"
codesign --verify --strict "$built"

mkdir -p "$HOME/Applications" "$workspace/experiment_data"
for support in .pixi functions; do
    if [[ ! -e "$workspace/$support" && ! -L "$workspace/$support" ]]; then
        ln -s "$experiments/$support" "$workspace/$support"
    fi
done

ditto --norsrc --noextattr "$built" "$app"
codesign --verify --strict "$app"
defaults write "$bundle_id" MainHubWorkspace -string "$workspace"
printf '%s\n' "$app"
