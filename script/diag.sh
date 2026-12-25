#!/usr/bin/env bash
# Temporary: where the CI test step spends its time.
set -u
M='^DefiMacOSTests\.' D='^DefiDaemonTests\.' S='DefiMacOSTests\.SettingsSearchViewTests'
O='^Defi(CLI|Config|Core|IPC|Model|Runtime)Tests\.'
now() { perl -MTime::HiRes=time -e 'printf "%.2f", time'; }
lane() { # lane NAME ARGS: prints when each test run starts and ends
  local name=$1; shift
  { DEFI_E2E=0 /usr/bin/time -p script -q /dev/null swift test --skip-build --ignore-lock --disable-xctest --skip DesktopE2ETests "$@" < /dev/null 2>&1; } \
    | T0=$T0 L=$name perl -MTime::HiRes=time -ne 'BEGIN{$|=1} printf "%6.2f %-8s %s", time-$ENV{T0}, $ENV{L}, substr($_,0,110)."\n" if /Test run (started|with)|^(user|sys) |✘/; END{printf "%6.2f %-8s end\n", time-$ENV{T0}, $ENV{L}}' &
}
scenario() { echo; echo "=== $1"; T0=$(now); export T0; }
sampler() { while sleep 4; do echo "      load $(sysctl -n vm.loadavg) | $(ps -Aceo %cpu,comm -r | sed -n 2,8p | awk '{printf "%s %s; ",$1,$2" "$3}')"; done; }
sysctl -n hw.ncpu machdep.cpu.brand_string
for round in 1 2; do
  scenario "current $round"; sampler & s=$!
  lane first --filter "$M|$D" --skip "$S"; a=$!; lane second --filter "$S|$O"; b=$!
  ( bash Tests/Verification/test_verification.sh > /dev/null 2>&1; perl -MTime::HiRes=time -e 'printf "%6.2f workflow end\n", time-$ENV{T0}' ) & c=$!
  wait $a $b $c; kill $s
  scenario "width 2, $round"
  lane first --experimental-maximum-parallelization-width 2 --filter "$M|$D" --skip "$S"; a=$!; lane second --experimental-maximum-parallelization-width 2 --filter "$S|$O"; b=$!; wait $a $b
done
scenario "macOS alone, serial"; lane serial --no-parallel --filter "$M" --skip "$S"; wait $!
