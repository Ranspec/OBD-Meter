#!/bin/sh
# Builds the platform-independent core (App/Core) together with Tests/*.swift and runs it on the Mac.
#   sh Tests/run.sh               all groups
#   sh Tests/run.sh island fuel   only those groups
#   sh Tests/run.sh --list        list the groups
set -e
cd "$(dirname "$0")/.."
OUT="${TMPDIR:-/tmp}/obdmeter-core-tests"
swiftc -swift-version 5 -Onone App/Core/*.swift Tests/*.swift -o "$OUT"
OBDB_CASES=Tests/Fixtures/obdb_cases.json "$OUT" "$@"
