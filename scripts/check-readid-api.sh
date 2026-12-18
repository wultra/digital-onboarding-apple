#!/bin/bash

#set -x
set -e

NO_ERROR=false
UPDATE=false
INTERFACE_PATH=""

TOP=$(dirname "$0")
PROJECT_HOME="${TOP}/.."
SNAPSHOT_FILE="scripts/readid-api-snapshot.txt"

pushd "${PROJECT_HOME}" > /dev/null

while [[ $# -gt 0 ]]
do
    opt="$1"
    case "$opt" in
        -ne | --no-error)
            NO_ERROR=true
            ;;
        -u | --update)
            UPDATE=true
            ;;
        -i | --interface)
            INTERFACE_PATH="$2"
            shift
            ;;
        *)
            echo "Unknown parameter: ${opt}"
            echo "Usage: sh scripts/check-readid-api.sh [--no-error] [--update] [--interface <path>]"
            exit 1
            ;;
    esac
    shift
done

find_interface() {
    local candidates=(
        "build/SourcePackages"
        ".build"
        "${HOME}/Library/Developer/Xcode/DerivedData"
        "${HOME}/Library/Caches/org.swift.swiftpm"
    )
    local dir found
    for dir in "${candidates[@]}"; do
        if [ -d "${dir}" ]; then
            found=$(find "${dir}" -path "*ReadID_UI.xcframework*" -name "*.swiftinterface" ! -name "*.private.swiftinterface" 2>/dev/null | sort | head -n 1)
            if [ -n "${found}" ]; then
                echo "${found}"
                return 0
            fi
        fi
    done
    return 1
}

extract_api() {
    awk '
    BEGIN {
        enums["NFCResultDataMode"] = 1
        enums["ManualInputMode"] = 1
        enums["AccessControlOption"] = 1
        enums["DocumentType"] = 1
        enums["DateFormat"] = 1
        enums["ReadIDColor"] = 1
        enums["ReadIDError"] = 1
        enums["DataGroup"] = 1
        enums["ScreenOrientation"] = 1
        enums["DateSeparator"] = 1
        enums["VIZResultDataMode"] = 1
        enums["ExtendedLengthAPDUPreference"] = 1
        enums["ReadIDImage"] = 1
        enums["ReadIDResult"] = 1
        enums["FailureReason"] = 1

        props["Flow"] = 1
        props["VIZNFCFlow"] = 1
        props["NFCWithAccessControlFlow"] = 1
        props["UIResources"] = 1
        props["NFCResultScreenConfiguration"] = 1
        props["VIZConfirmationScreenConfiguration"] = 1
        props["VIZResultScreenConfiguration"] = 1

        inits["ReadIDReplayButtonConfiguration"] = 1

        depth = 0
    }
    {
        line = $0
        if (match(line, /(public |open )?(final )?(class|struct|enum) ([A-Za-z0-9_]+)/)) {
            tmp = substr(line, RSTART, RLENGTH)
            n = split(tmp, parts, " ")
            tname = parts[n]
            if (depth == 0 && ((tname in enums) || (tname in props))) {
                type_at_depth[1] = tname
            } else if (depth == 1 && type_at_depth[1] == "UIResources" && (tname in inits)) {
                type_at_depth[2] = tname
            }
        }
        if (depth in type_at_depth) {
            tname = type_at_depth[depth]
            if ((tname in enums) && match(line, /^[[:space:]]*case[[:space:]]+[A-Za-z0-9_]+/)) {
                s = substr(line, RSTART, RLENGTH)
                gsub(/^[[:space:]]*case[[:space:]]+/, "", s)
                print tname ".case." s
            } else if ((tname in props) && match(line, /^[[:space:]]*(final |open |@objc )*(public )[[:space:]]*(final |open )?(var|let)[[:space:]]+[A-Za-z0-9_]+/)) {
                s = substr(line, RSTART, RLENGTH)
                sub(/^.*(var|let)[[:space:]]+/, "", s)
                print tname ".prop." s
            } else if ((tname in inits) && match(line, /^[[:space:]]*public[[:space:]]+init\([^)]*\)/)) {
                s = substr(line, RSTART, RLENGTH)
                gsub(/^[[:space:]]*/, "", s)
                print tname "." s
            }
        }
        opens = gsub(/\{/, "{", line)
        closes = gsub(/\}/, "}", line)
        depth += opens - closes
        for (d in type_at_depth) {
            if (d > depth) delete type_at_depth[d]
        }
    }
    ' "$1" | LC_ALL=C sort -u
}

echo ""
echo "###################################################"
echo "Checking ReadID_UI API snapshot against wrapped types."

if [ -z "${INTERFACE_PATH}" ]; then
    INTERFACE_PATH=$(find_interface || true)
fi

if [ -z "${INTERFACE_PATH}" ] || [ ! -f "${INTERFACE_PATH}" ]; then
    echo " > ⚠️ ReadID_UI.swiftinterface not found."
    echo " > Resolve packages first (e.g. ./scripts/test.sh -nfc -unit-only) or pass --interface <path>."
    echo "###################################################"
    echo ""
    if [ "${NO_ERROR}" == true ]; then
        exit 0
    fi
    exit 1
fi

echo " > Using interface: ${INTERFACE_PATH}"

TMP_FILE=$(mktemp)
trap 'rm -f "${TMP_FILE}"' EXIT

extract_api "${INTERFACE_PATH}" > "${TMP_FILE}"

if [ "${UPDATE}" == true ]; then
    cp "${TMP_FILE}" "${SNAPSHOT_FILE}"
    echo " > Updated ${SNAPSHOT_FILE} ($(wc -l < "${SNAPSHOT_FILE}" | tr -d ' ') entries) 👍."
    echo "###################################################"
    echo ""
    exit 0
fi

if [ ! -f "${SNAPSHOT_FILE}" ]; then
    echo " > ⚠️ Snapshot file ${SNAPSHOT_FILE} does not exist. Run with --update to generate it."
    echo "###################################################"
    echo ""
    if [ "${NO_ERROR}" == true ]; then
        exit 0
    fi
    exit 1
fi

EXIT_CODE=0
DIFF_OUTPUT=$(diff -u "${SNAPSHOT_FILE}" "${TMP_FILE}" || true)

if [ -z "${DIFF_OUTPUT}" ]; then
    echo " > ReadID_UI API matches snapshot ($(wc -l < "${SNAPSHOT_FILE}" | tr -d ' ') entries) 👍."
else
    echo ""
    echo " > ⚠️ ReadID_UI API changed compared to ${SNAPSHOT_FILE}:"
    echo ""
    echo "${DIFF_OUTPUT}"
    echo ""
    echo " > Review the changes, update WDONFCScanConfiguration / ReadIDNFCScanningAdapter as needed,"
    echo " > and then run: sh scripts/check-readid-api.sh --update"
    if [ "${NO_ERROR}" == true ]; then
        echo " > Continuing because --no-error was specified."
        EXIT_CODE=0
    else
        echo " > Exiting with error."
        EXIT_CODE=1
    fi
fi

echo "###################################################"
echo ""

exit $EXIT_CODE
