#!/bin/sh
# Runs the unit tests and the UI tests on a Simulator, against a live suite when HEARTH_DOMAIN, HEARTH_USER and
# HEARTH_PASS_FILE are set (a second suite for the accounts tests: HEARTH_DOMAIN2, HEARTH_USER2, HEARTH_PASS_FILE2) (the password file is read by the test, never printed). Output is filtered so the
# password cannot reach the log (XCTest prints typed text cut short with "...": every prefix of 8 or more is masked too); the result bundle is removed afterwards.
#   tools/run-tests.sh "platform=iOS Simulator,name=iPhone 18 Pro" [-only-testing:HearthUITests/...]
set -eu
dest=${1:-"platform=iOS Simulator,name=iPhone 18 Pro"}; shift || true
cd "$(dirname "$0")/.."
rb=build/result-$$.xcresult
set +e
TEST_RUNNER_HEARTH_DOMAIN=${HEARTH_DOMAIN:-} TEST_RUNNER_HEARTH_USER=${HEARTH_USER:-} \
TEST_RUNNER_HEARTH_PASS_FILE=${HEARTH_PASS_FILE:-} TEST_RUNNER_HEARTH_SHOTS_DIR=${HEARTH_SHOTS_DIR:-} \
TEST_RUNNER_HEARTH_DOMAIN2=${HEARTH_DOMAIN2:-} TEST_RUNNER_HEARTH_USER2=${HEARTH_USER2:-} TEST_RUNNER_HEARTH_PASS_FILE2=${HEARTH_PASS_FILE2:-} \
TEST_RUNNER_HEARTH_STAMP=${HEARTH_STAMP:-} TEST_RUNNER_HEARTH_SIGNIN_MODE=${HEARTH_SIGNIN_MODE:-} TEST_RUNNER_HEARTH_INVITE_TO=${HEARTH_INVITE_TO:-} \
TEST_RUNNER_HEARTH_RF_STAMP=${HEARTH_RF_STAMP:-} TEST_RUNNER_HEARTH_RF_ALIAS=${HEARTH_RF_ALIAS:-} TEST_RUNNER_HEARTH_RF_ALIAS2=${HEARTH_RF_ALIAS2:-} TEST_RUNNER_HEARTH_RF_SEND=${HEARTH_RF_SEND:-} \
TEST_RUNNER_HEARTH_V8_SUBJECT=${HEARTH_V8_SUBJECT:-} TEST_RUNNER_HEARTH_V8_STAMP=${HEARTH_V8_STAMP:-} TEST_RUNNER_HEARTH_V9_A=${HEARTH_V9_A:-} TEST_RUNNER_HEARTH_V9_B=${HEARTH_V9_B:-} TEST_RUNNER_HEARTH_V9_TRASHED=${HEARTH_V9_TRASHED:-} \
TEST_RUNNER_HEARTH_V7_SEND=${HEARTH_V7_SEND:-} TEST_RUNNER_HEARTH_V7_FOOTER_SUBJECT=${HEARTH_V7_FOOTER_SUBJECT:-} TEST_RUNNER_HEARTH_V7_FOOTER_TO=${HEARTH_V7_FOOTER_TO:-} TEST_RUNNER_HEARTH_V7_PHOTO_NAME=${HEARTH_V7_PHOTO_NAME:-} TEST_RUNNER_HEARTH_V7_EVENT=${HEARTH_V7_EVENT:-} TEST_RUNNER_HEARTH_V7_CALENDAR=${HEARTH_V7_CALENDAR:-} \
xcodebuild -project Hearth.xcodeproj -scheme Hearth -destination "$dest" -derivedDataPath build \
  -resultBundlePath "$rb" test "$@" 2>&1 | perl -pe 'BEGIN{ $|=1; for my $v (qw(HEARTH_PASS_FILE HEARTH_PASS_FILE2)) { if ($ENV{$v} && open my $f, "<", $ENV{$v}) { my $x = <$f>; chomp $x; next unless length $x; for (my $n = length $x; $n >= 8 || $n == length $x; $n--) { push @p, substr($x, 0, $n) } } } @p = sort { length $b <=> length $a } @p } for my $x (@p) { s/\Q$x\E/********/g }'
rc=$?
rm -rf "$rb"
exit $rc
