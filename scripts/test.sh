#!/bin/bash

set -e # stop script when error occures
set -u # stop when undefined variable is used
#set -x # print all execution (good for debugging)

SCRIPT_FOLDER=$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )
XCODE_PROJECT="WultraDigitalOnboarding.xcodeproj"
XCODE_SCHEME="WultraDigitalOnboardingTests"
BUILD_FOLDER="build"

# Function that resolves the best available simulator for the test run
function getSimulatorDestination {
  local scriptUrl="https://raw.githubusercontent.com/wultra/wultra-infrastructure/refs/heads/mobile/mobile/utils/ios-get-simulator/v1/get-ios-sim.js"
  curl -fsSL "${scriptUrl}" | node - -p "${SCRIPT_FOLDER}/.." "${XCODE_PROJECT}" "${XCODE_SCHEME}"
}

CONFIG_JSON=""
ENABLE_LIVENESS=true
ENABLE_NFC=true
UNIT_ONLY=false

# Parse parameters of this script
while [[ $# -gt 0 ]]
do
	case "$1" in
		-config)
			CONFIG_JSON="$2"
			shift
			shift
			;;
		-liveness|--liveness)
			ENABLE_LIVENESS=true
			shift
			;;
		-no-liveness|--no-liveness)
			ENABLE_LIVENESS=false
			shift
			;;
		-nfc|--nfc)
			ENABLE_NFC=true
			shift
			;;
		-no-nfc|--no-nfc)
			ENABLE_NFC=false
			shift
			;;
		-unit-only|--unit-only)
			UNIT_ONLY=true
			shift
			;;
		*)
			echo "Unknown parameter ${1}"
			exit 1
			;;
	esac
done

pushd "${SCRIPT_FOLDER}/.."

rm -rf "${BUILD_FOLDER}" # clear build folder

if [[ -n "${CONFIG_JSON}" ]]; then
	echo "${CONFIG_JSON}" > "WultraDigitalOnboardingTests/config.json"
fi

# print xc tests logs
printLogs() {
	SEARCH_DIR="${BUILD_FOLDER}/Logs/Test"

	if [ ! -d "${SEARCH_DIR}" ]; then
	  echo "Directory ${SEARCH_DIR} does not exist."
	  exit 1
	fi

	find "${SEARCH_DIR}" -type d -name "*.xcresult" | while read -r bundle; do
	  echo "XCRESULT: ${bundle}"
	  xcrun xcresulttool get --path "${bundle}" --format json --legacy
	done
}

# make sure that we search for log files even on exit
trap printLogs EXIT

PACKAGE_AUTH_ARGS=()
if [[ "${CI:-}" == "true" ]]; then
  PACKAGE_AUTH_ARGS+=("-packageAuthorizationProvider" "netrc")
fi

echo "Resolving Swift Package Manager dependencies"

xcrun xcodebuild \
  -derivedDataPath "${BUILD_FOLDER}" \
  -project "${XCODE_PROJECT}" \
  -scheme "${XCODE_SCHEME}" \
  ${PACKAGE_AUTH_ARGS[@]+"${PACKAGE_AUTH_ARGS[@]}"} \
  -resolvePackageDependencies

# Resolve the newest available iOS Simulator destination through the shared Node helper.
# This must run after package resolution because the helper invokes xcodebuild with
# -disableAutomaticPackageResolution and needs a Package.resolved file to be present.
echo "Resolving the best simulator for the ${XCODE_SCHEME}..."
DESTINATION=$(getSimulatorDestination)

echo "Simulator to use: ${DESTINATION}"

COMPILATION_CONDITIONS="DEBUG ENABLE_ONBOARDING_DEMO"
if [[ "${ENABLE_LIVENESS}" == true ]]; then
  COMPILATION_CONDITIONS="${COMPILATION_CONDITIONS} ENABLE_LIVENESS_VERIFICATION"
fi
if [[ "${ENABLE_NFC}" == true ]]; then
  COMPILATION_CONDITIONS="${COMPILATION_CONDITIONS} ENABLE_NFC_SCANNING"
fi

EXTRA_XCODEBUILD_ARGS=("SWIFT_ACTIVE_COMPILATION_CONDITIONS=${COMPILATION_CONDITIONS}")

if [[ "${UNIT_ONLY}" == true ]]; then
  EXTRA_XCODEBUILD_ARGS+=("-skip-testing:WultraDigitalOnboardingTests/IntegrationTests")
fi

echo "Starting the test"

xcrun xcodebuild \
  -derivedDataPath "${BUILD_FOLDER}" \
  -project "${XCODE_PROJECT}" \
  -scheme "${XCODE_SCHEME}" \
  -destination "${DESTINATION}" \
  -parallel-testing-enabled NO \
  -configuration "Debug" \
  ${PACKAGE_AUTH_ARGS[@]+"${PACKAGE_AUTH_ARGS[@]}"} \
  ${EXTRA_XCODEBUILD_ARGS[@]+"${EXTRA_XCODEBUILD_ARGS[@]}"} \
  test

popd
