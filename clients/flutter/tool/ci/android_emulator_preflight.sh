#!/usr/bin/env bash
set -Eeuo pipefail

# android-emulator-runner executes its script input through sh -c. Keep loops
# and conditionals in this checked-in Bash script.
diagnostic_dir="$PWD/build/android-emulator-diagnostics"
mkdir -p "$diagnostic_dir"

capture_device() {
  local output="$1"
  shift
  timeout 10s adb -s emulator-5554 "$@" > "$diagnostic_dir/$output" 2>&1 || true
}

adb devices -l > "$diagnostic_dir/adb-devices-before.txt" 2>&1 || true

# sys.boot_completed alone is insufficient: the emulator can report booted
# while system_server is unavailable. Verify the services Gradle and tests use.
health_command='
  test "$(getprop sys.boot_completed)" = "1" &&
  test "$(getprop ro.build.version.sdk)" = "30" &&
  service check activity 2>&1 | grep -q found &&
  service check package 2>&1 | grep -q found &&
  service check settings 2>&1 | grep -q found
'

# macOS does not ship GNU timeout. Use Perl's alarm, which survives exec,
# to bound adb calls without installing Homebrew packages on the runner.
timeout() {
  local duration="${1%s}"
  shift
  if [[ ! "$duration" =~ ^[0-9]+$ ]] || (( duration < 1 )); then
    echo "timeout: expected a positive duration in seconds" >&2
    return 2
  fi
  perl -e 'my $seconds = shift; alarm($seconds); exec @ARGV or die "exec: $!";' "$duration" "$@"
}

healthy=false
for ((attempt = 1; attempt <= 24; attempt++)); do
  if timeout 8s adb -s emulator-5554 shell "$health_command" > "$diagnostic_dir/device-health.txt" 2>&1; then
    healthy=true
    break
  fi

  if (( attempt % 3 == 0 )); then
    adb reconnect offline >> "$diagnostic_dir/adb-reconnect.txt" 2>&1 || true
  fi
  sleep 5
done

adb devices -l > "$diagnostic_dir/adb-devices-after.txt" 2>&1 || true
capture_device "device-properties.txt" shell getprop
capture_device "android-services.txt" shell service list

if [[ "$healthy" != true ]]; then
  capture_device "emulator-logcat.txt" logcat -d -t 3000
  echo "::error::Android 11 emulator did not expose activity, package, and settings services; instrumentation was not started."
  exit 1
fi

cd android
if ! ./gradlew --max-workers=2 -Ppocketlink.testAbi=x86_64 \
  :pocketlink_saf:connectedDebugAndroidTest --info \
  > "$diagnostic_dir/gradle-instrumentation.log" 2>&1; then
  tail -n 160 "$diagnostic_dir/gradle-instrumentation.log"
  capture_device "emulator-logcat.txt" logcat -d -t 3000
  exit 1
fi
