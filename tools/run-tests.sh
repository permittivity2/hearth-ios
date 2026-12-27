#!/bin/sh
# Runs the unit tests and the UI tests on a Simulator, against a live suite when HEARTH_DOMAIN, HEARTH_USER and
# HEARTH_PASS_FILE are set (the password file is read by the test, never printed). Output is filtered so the
# password cannot reach the log; the result bundle is removed afterwards.
#   tools/run-tests.sh "platform=iOS Simulator,name=iPhone 18 Pro" [-only-testing:HearthUITests/...]
set -eu
dest=${1:-"platform=iOS Simulator,name=iPhone 18 Pro"}; shift || true
cd "$(dirname "$0")/.."
rb=build/result-$$.xcresult
set +e
TEST_RUNNER_HEARTH_DOMAIN=${HEARTH_DOMAIN:-} TEST_RUNNER_HEARTH_USER=${HEARTH_USER:-} \
TEST_RUNNER_HEARTH_PASS_FILE=${HEARTH_PASS_FILE:-} TEST_RUNNER_HEARTH_SHOTS_DIR=${HEARTH_SHOTS_DIR:-} \
TEST_RUNNER_HEARTH_STAMP=${HEARTH_STAMP:-} TEST_RUNNER_HEARTH_SIGNIN_MODE=${HEARTH_SIGNIN_MODE:-} \
xcodebuild -project Hearth.xcodeproj -scheme Hearth -destination "$dest" -derivedDataPath build \
  -resultBundlePath "$rb" test "$@" 2>&1 | perl -pe 'BEGIN{ if ($ENV{HEARTH_PASS_FILE} && open my $f, "<", $ENV{HEARTH_PASS_FILE}) { $p = <$f>; chomp $p } } s/\Q$p\E/********/g if length($p // "")'
rc=$?
rm -rf "$rb"
exit $rc
