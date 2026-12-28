#!/bin/bash

set -e # stop sript when error occures
set -u # stop when undefined variable is used
#set -x # print all execution (good for debugging)

SCRIPT_FOLDER=$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )

pushd "${SCRIPT_FOLDER}/.."

PACKAGE_AUTH_ARGS=()
if [[ "${CI:-}" == "true" ]]; then
    PACKAGE_AUTH_ARGS+=("-packageAuthorizationProvider" "netrc")
fi

xcrun xcodebuild \
    -project "WultraDigitalOnboarding.xcodeproj" \
    -scheme "WultraDigitalOnboarding" \
    -configuration "Release" \
    -sdk "iphonesimulator" \
    ${PACKAGE_AUTH_ARGS[@]+"${PACKAGE_AUTH_ARGS[@]}"} \
    -resolvePackageDependencies

xcrun xcodebuild \
    -project "WultraDigitalOnboarding.xcodeproj" \
    -scheme "WultraDigitalOnboarding" \
    -configuration "Release" \
    -sdk "iphonesimulator" \
    ${PACKAGE_AUTH_ARGS[@]+"${PACKAGE_AUTH_ARGS[@]}"} \
    build

popd