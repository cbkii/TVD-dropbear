#!/usr/bin/env bash
# Download only explicitly approved companions. No rebuild during promotion.
set -euo pipefail
promote() {
    local module=$1 approved=$2 version zip
    [[ -n "$approved" ]] || return 0
    [[ "$approved" =~ ^[0-9a-f]{64}$ ]]
    version=$(sed -n 's/^version=//p' "modules/$module/module.prop")
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+-a4\.[0-9]+$ ]]
    zip="$module-v$version.zip"
    gh release download "$TESTING_TAG" --dir dist --pattern "$zip" --pattern "$zip.sha256"
    (cd dist
     [[ "$(sha256sum "$zip")" = "$approved  $zip" ]]
     [[ "$(cat "$zip.sha256")" = "$approved  $zip" ]]
     [[ "$(unzip -p "$zip" module.prop | sed -n 's/^id=//p')" = "$module" ]]
     [[ "$(unzip -p "$zip" PROVENANCE.json | jq -r .module)" = "$module" ]]
     unzip -tq "$zip")
}
promote a4_adb_early "${APPROVED_ADB:-}"
promote a4_media_rm_compat "${APPROVED_RAM:-}"
