#!/usr/bin/env bash
set -Eeuo pipefail

# android-emulator-runner executes its script input as individual shell
# commands. Keep loops and conditionals in this checked-in Bash script.
diagnostic_dir="build/android-emulator-diagnostics"
mkdir -p "$diagnostic_dir"

adb devices -l > "$diagnostic_dir/adb-devices-before.txt" 2>&1 || true

healthy=false
for attempt in $(seq 1 36); do
  if adb -s emulator-5554 shell 'test "$(getprop sys.boot_completed)" = "1" && test "$(getprop ro.build.version.sdk)" = "30"' > "$diagnostic_dir/device-health.txt" 2>&1; then
    healthy=true
    break
  fi

  if (( attempt % 3 == 0 )); then
    adb reconnect offline >> "$diagnostic_dir/adb-reconnect.txt" 2>&1 || true
  fi
  sleep 5
done

adb devices -l > "$diagnostic_dir/adb-devices-after.txt" 2>&1 || true

if [[ "$healthy" != true ]]; then
  adb -s emulator-5554 logcat -d -t 2000 > "$diagnostic_dir/emulator-logcat.txt" 2>&1 || true
  echo "::error::Android 11 emulator did not remain ADB-ready after boot; instrumentation was not started."
  exit 1
fi

cd android
./gradlew :pocketlink_saf:connectedDebugAndroidTest
