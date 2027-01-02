#!/bin/bash
# The CI's UI test run, with the retry it was meant to have: xcodebuild's -retry-tests-on-failure did not re-run a failed test on
# the hosted runners (the log says "Restarting after unexpected exit, crash, or test timeout" and the test stays failed), so the
# tests that failed are run again here, up to two more times, and only a test that fails every time fails the job.
#   tools/ci-test.sh <destination> -- <-only-testing:... arguments>
dest=$1; shift
shift   # the --
mkdir -p build
run() {
    set -o pipefail
    TEST_RUNNER_HEARTH_WAIT_SCALE=3 xcodebuild -project Hearth.xcodeproj -scheme Hearth -destination "$dest" -derivedDataPath build "$@" 2>&1 | tee build/ci-last.log
}
run test "$@"; rc=$?
attempt=1
while [ $rc -ne 0 ] && [ $attempt -le 2 ]; do
    failing=$(sed -n 's/^[[:space:]]*HearthUITests\.\(test[A-Za-z0-9_]*\)().*/\1/p' build/ci-last.log | sort -u)
    [ -n "$failing" ] || break
    args=()
    for t in $failing; do args+=("-only-testing:HearthUITests/HearthUITests/$t"); done
    echo "=== retry $attempt of the tests that failed: $(echo $failing)"
    run test-without-building "${args[@]}"; rc=$?
    attempt=$((attempt + 1))
done
exit $rc
