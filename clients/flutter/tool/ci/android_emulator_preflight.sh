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

# The Linux runner provides GNU timeout; keep every adb probe bounded.
command -v timeout >/dev/null 2>&1 || {
  echo "::error::GNU timeout is required by the Android emulator preflight."
  exit 1
}

health_started=$SECONDS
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

echo "::notice::Android emulator service preflight completed in $((SECONDS - health_started))s"

if [[ "$healthy" != true ]]; then
  capture_device "emulator-logcat.txt" logcat -d -t 3000
  echo "::error::Android 11 emulator did not expose activity, package, and settings services; instrumentation was not started."
  exit 1
fi

test_results_dir="$PWD/build/pocketlink_saf/outputs/androidTest-results/connected/debug"

print_instrumentation_failures() {
  python3 - "$test_results_dir" <<'PY'
from pathlib import Path
import sys
import xml.etree.ElementTree as ET

root = Path(sys.argv[1])
reports = sorted(root.rglob("TEST-*.xml")) if root.exists() else []
if not reports:
    print(f"No JUnit XML reports found under {root}")
    raise SystemExit(0)

for report in reports:
    try:
        suite = ET.parse(report).getroot()
    except ET.ParseError as error:
        print(f"Could not parse {report}: {error}")
        continue
    print(f"\nJUnit report: {report}")
    print(
        "Tests: "
        f"{suite.attrib.get('tests', '?')}, "
        f"failures: {suite.attrib.get('failures', '0')}, "
        f"errors: {suite.attrib.get('errors', '0')}, "
        f"skipped: {suite.attrib.get('skipped', '0')}"
    )
    for case in suite.iter("testcase"):
        for failure in (*case.findall("failure"), *case.findall("error")):
            print(
                f"FAILED: {case.attrib.get('classname', '')}."
                f"{case.attrib.get('name', '')}"
            )
            print(f"Type: {failure.attrib.get('type', 'unknown')}")
            print(f"Message: {failure.attrib.get('message', '')}")
            if failure.text:
                print(failure.text.rstrip())
PY
}

print_instrumentation_summary() {
  python3 - "$test_results_dir" <<'PY'
from pathlib import Path
import sys
import xml.etree.ElementTree as ET

root = Path(sys.argv[1])
reports = sorted(root.rglob("TEST-*.xml")) if root.exists() else []
cases = []
totals = {"tests": 0, "failures": 0, "errors": 0, "skipped": 0}
for report in reports:
    try:
        suite = ET.parse(report).getroot()
    except ET.ParseError as error:
        print(f"Could not parse {report}: {error}")
        continue
    for key in totals:
        try:
            totals[key] += int(suite.attrib.get(key, "0"))
        except ValueError:
            pass
    for case in suite.iter("testcase"):
        try:
            duration = float(case.attrib.get("time", "0") or 0)
        except ValueError:
            duration = 0.0
        cases.append((
            duration,
            case.attrib.get("classname", ""),
            case.attrib.get("name", ""),
        ))

print(
    "Android 11 instrumentation results: "
    f"{totals['tests']} tests, {totals['failures']} failures, "
    f"{totals['errors']} errors, {totals['skipped']} skipped, "
    f"{len(reports)} report files"
)
print(f"Total reported test-case time: {sum(item[0] for item in cases):.1f}s")
for duration, classname, name in sorted(cases, reverse=True)[:12]:
    print(f"SLOW TEST {duration:.1f}s {classname}.{name}")
PY
}

cd android
gradle_started=$SECONDS
profile_init="$diagnostic_dir/pocketlink-gradle-profile.init.gradle"
cat > "$profile_init" <<'GRADLE'
import java.util.concurrent.ConcurrentHashMap

def pocketlinkTaskStarts = new ConcurrentHashMap()
def pocketlinkBuildStarted = System.nanoTime()

gradle.taskGraph.whenReady {
    println "POCKETLINK_GRADLE_CONFIGURATION_MS=${(System.nanoTime() - pocketlinkBuildStarted) / 1_000_000L}"
}
gradle.taskGraph.beforeTask { task ->
    pocketlinkTaskStarts.put(task.path, System.nanoTime())
}
gradle.taskGraph.afterTask { task, state ->
    def started = pocketlinkTaskStarts.remove(task.path)
    if (started != null) {
        def elapsed = (System.nanoTime() - started) / 1_000_000L
        def outcome = state.failure == null ? "success" : "failed"
        println "POCKETLINK_GRADLE_TASK_MS=${elapsed} path=${task.path} outcome=${outcome}"
    }
}
gradle.buildFinished { result ->
    def elapsed = (System.nanoTime() - pocketlinkBuildStarted) / 1_000_000L
    def outcome = result.failure == null ? "success" : "failed"
    println "POCKETLINK_GRADLE_BUILD_MS=${elapsed} outcome=${outcome}"
}
GRADLE
if ! ./gradlew --max-workers=4 -I "$profile_init" -Ppocketlink.testAbi=x86_64 \
  :pocketlink_saf:connectedDebugAndroidTest --info \
  > "$diagnostic_dir/gradle-instrumentation.log" 2>&1; then
  echo "::error::Android instrumentation Gradle task failed after $((SECONDS - gradle_started))s"
  tail -n 160 "$diagnostic_dir/gradle-instrumentation.log"
  print_instrumentation_failures
  capture_device "emulator-logcat.txt" logcat -d -t 3000
  echo "Recent Android logcat output:"
  tail -n 160 "$diagnostic_dir/emulator-logcat.txt" || true
  exit 1
fi

echo "::notice::Android instrumentation Gradle task completed in $((SECONDS - gradle_started))s"
print_instrumentation_summary
python3 - "$diagnostic_dir/gradle-instrumentation.log" <<'PY'
from pathlib import Path
import re
import sys

log = Path(sys.argv[1]).read_text(encoding="utf-8", errors="replace")
task_pattern = re.compile(
    r"POCKETLINK_GRADLE_TASK_MS=([0-9.]+) path=(\S+) outcome=(\S+)"
)
tasks = [
    (float(match.group(1)), match.group(2), match.group(3))
    for match in task_pattern.finditer(log)
]
configuration = re.findall(r"POCKETLINK_GRADLE_CONFIGURATION_MS=([0-9.]+)", log)
build = re.findall(r"POCKETLINK_GRADLE_BUILD_MS=([0-9.]+) outcome=(\S+)", log)
print(f"Gradle configuration time: {configuration[-1] if configuration else 'unavailable'} ms")
print(f"Gradle measured build time: {build[-1] if build else 'unavailable'} ms")
print(f"Gradle task timing records: {len(tasks)}")
for duration, path, outcome in sorted(tasks, reverse=True)[:30]:
    print(f"GRADLE TASK {duration / 1000:.2f}s {outcome} {path}")
PY
