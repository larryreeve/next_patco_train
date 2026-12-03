#!/usr/bin/env python3
"""Run release gates without signing, uploading, erasing devices, or retrying failures."""
import argparse
import datetime as dt
import hashlib
import json
import os
import re
from pathlib import Path
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
OPTIONAL_CORE = "testLiveScheduleVerificationWhenRequested"


def write_core_xml(log_path, xml_path):
    # SwiftPM's parallel xUnit output silently marks XCTSkip as passed on this toolchain.
    # Validate the serial XCTest completion records against its final aggregate instead.
    log = log_path.read_text()
    records = re.findall(r"Test Case '-\[([^ ]+) ([^\]]+)\]' (passed|failed|skipped) \(([\d.]+) seconds\)\.", log)
    totals = re.findall(r"Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures?", log)
    if not records or not totals:
        raise ValueError("Missing XCTest completion records")
    total, skipped, failures = totals[-1]
    if len(records) != int(total) or sum(r[2] == "skipped" for r in records) != int(skipped or 0):
        raise ValueError("XCTest records do not match final counts")
    if int(failures) and not any(r[2] == "failed" for r in records):
        raise ValueError("XCTest failures missing from case records")
    root = ET.Element("testsuites")
    suite = ET.SubElement(root, "testsuite", tests=total, skipped=skipped or "0", failures=failures)
    for classname, name, status, seconds in records:
        case = ET.SubElement(suite, "testcase", classname=classname, name=name, time=seconds)
        if status != "passed":
            ET.SubElement(case, "skipped" if status == "skipped" else "failure", message="See core.log")
    ET.ElementTree(root).write(xml_path, encoding="utf-8", xml_declaration=True)


def core_summary(path):
    cases = ET.parse(path).getroot().findall(".//testcase")
    skipped = [c.get("name", "") for c in cases if c.find("skipped") is not None]
    failed = [c.get("name", "") for c in cases if c.find("failure") is not None or c.find("error") is not None]
    return {"total": len(cases), "failed": failed, "skipped": skipped,
            "unexpected_skips": [n for n in skipped if OPTIONAL_CORE not in n]}


def verdict(returncode, count, failures, unexpected_skips):
    if returncode != 0 or count == 0 or failures:
        return "FAIL"
    return "REVIEW" if unexpected_skips else "PASS"


def overall_status(statuses, complete, partial):
    if not complete:
        return "RUNNING"
    if not statuses or "FAIL" in statuses:
        return "FAIL"
    return "REVIEW" if "REVIEW" in statuses or partial else "PASS"


def capture(command):
    return subprocess.check_output(command, cwd=ROOT, text=True).strip()


def default_devices():
    inventory = json.loads(capture(["xcrun", "simctl", "list", "devices", "available", "-j"]))
    phones = [(runtime, d) for runtime, devices in inventory["devices"].items()
              for d in devices if d["name"].startswith("iPhone")]
    dedicated = [item for item in phones if item[1]["name"].endswith(" - PATCO Release")]
    if len(dedicated) >= 2:
        phones = dedicated
    if not phones:
        raise RuntimeError("No iPhone simulator is installed")
    def version(item):
        return tuple(int(n) for n in item[0].split("iOS-")[-1].split("-"))
    phones.sort(key=version)
    newest = [d for runtime, d in phones if runtime == phones[-1][0]]
    primary = next((d for d in newest if d["state"] == "Booted"), newest[-1])
    older = [d for runtime, d in phones if runtime == phones[0][0] and d["udid"] != primary["udid"]]
    secondary = next((d for d in older if d["name"].removesuffix(" - PATCO Release").endswith("e")), older[0] if older else None)
    return [primary["udid"]] + ([secondary["udid"]] if secondary else [])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", action="append", help="Simulator UUID; repeat for a matrix. Default: booted/newest + oldest compact iPhone.")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--core-only", action="store_true", help="Fast local run; never a complete release gate")
    args = parser.parse_args()
    stamp = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    output = (args.output or ROOT / "TestResults" / stamp).resolve()
    output.mkdir(parents=True, exist_ok=False)
    report = {"started": stamp, "phases": [], "limitations": [
        "WidgetKit scheduling, physical GPS/tunnels, battery use, notification delivery and App Store signing need device verification.",
        "Widget tests exercise production shared logic and provider wiring; they do not simulate SpringBoard rendering.",
        "iOS 17 minimum-version coverage requires an installed iOS 17 runtime or device."]}

    def save(complete=False):
        statuses = [p["status"] for p in report["phases"]]
        report["complete"] = complete
        report["automated_status"] = overall_status(statuses, complete,
            args.core_only or len(set(report.get("devices", []))) < 2)
        (output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
        lines = ["# PATCO Release Checks", "", "Automated result: **" + report["automated_status"] + "**", "",
                 "A passing result is not a guarantee of physical-device or WidgetKit behavior.", ""]
        for phase in report["phases"]:
            lines.append(f"- {phase['name']}: **{phase['status']}** ({phase['seconds']} sec), log: {phase['log']}")
            if "tests" in phase:
                lines.append("  Test details: " + json.dumps(phase["tests"]))
        lines += ["", "## Remaining Verification", ""] + ["- " + s for s in report["limitations"]]
        if args.core_only or len(report.get("devices", [])) < 2:
            lines.append("- Full two-device UI matrix was not requested or not available.")
        (output / "report.md").write_text("\n".join(lines) + "\n")

    def run(name, command, timeout=1800):
        print(f"Starting {name}; log: {output / (name + '.log')}", flush=True)
        start = time.monotonic()
        phase = {"name": name, "command": command, "log": name + ".log", "status": "FAIL", "seconds": 0}
        report["phases"].append(phase)
        try:
            with (output / phase["log"]).open("w") as log:
                result = subprocess.run(command, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, timeout=timeout)
            phase["returncode"] = result.returncode
            phase["status"] = "PASS" if result.returncode == 0 else "FAIL"
        except (OSError, subprocess.TimeoutExpired) as error:
            phase["error"] = str(error)
            phase["returncode"] = -1
        phase["seconds"] = round(time.monotonic() - start, 1)
        save()
        print(f"Finished {name}: {phase['status']}", flush=True)
        return phase

    try:
        report["xcode"] = capture(["xcodebuild", "-version"])
        report["git_commit"] = capture(["git", "rev-parse", "HEAD"])
        report["git_status"] = capture(["git", "status", "--short"])
        paths = capture(["git", "ls-files", "-co", "--exclude-standard"]).splitlines()
        fingerprint = hashlib.sha256()
        for name in sorted(set(paths)):
            path = ROOT / name
            if path.is_file() and path.suffix in {".swift", ".py", ".sh", ".pbxproj", ".xcscheme", ".json", ".plist"}:
                fingerprint.update(name.encode() + b"\0" + path.read_bytes())
        report["source_sha256"] = fingerprint.hexdigest()
        report["devices"] = [] if args.core_only else (args.device or default_devices())
        run("runner-self-tests", [sys.executable, "-m", "unittest", "discover", "-s", "Tests/release", "-p", "test_*.py"])
        xml = output / "core.xml"
        core = run("core", ["xcrun", "swift", "test", "--disable-swift-testing", "--scratch-path",
                            os.environ.get("PATCO_CHECK_BUILD", "/tmp/PATCORegressionBuild")])
        try:
            write_core_xml(output / "core.log", xml)
            core["tests"] = summary = core_summary(xml)
            core["status"] = verdict(core["returncode"], summary["total"], summary["failed"], summary["unexpected_skips"])
            if summary["total"] < 145:
                core.update(status="FAIL", error="Expected at least 145 core tests; discovery may be incomplete")
        except (OSError, ET.ParseError, ValueError) as error:
            core.update(status="FAIL", error="Missing/invalid test report: " + str(error))
        save()
        if not args.core_only:
            common = ["xcodebuild", "-project", "NextPATCOTrain.xcodeproj", "-scheme", "NextPATCOTrain"]
            run("release-build", common + ["-configuration", "Release", "-destination", "generic/platform=iOS",
                "-derivedDataPath", "/tmp/patco-release-gate-device", "CODE_SIGNING_ALLOWED=NO", "build"])
            for index, device in enumerate(report["devices"]):
                name = f"ui-{index + 1}"
                bundle = output / (name + ".xcresult")
                phase = run(name, common + ["-configuration", "Debug", "-destination", "id=" + device,
                    "-derivedDataPath", os.environ.get("PATCO_UI_BUILD", "/tmp/patco-release-gate-ui"),
                    "-resultBundlePath", str(bundle), "-enableCodeCoverage", "YES",
                    "-parallel-testing-enabled", "NO", "CODE_SIGNING_ALLOWED=NO", "test"])
                try:
                    summary = json.loads(capture(["xcrun", "xcresulttool", "get", "test-results", "summary",
                                                  "--path", str(bundle), "--format", "json"]))
                    phase["tests"] = summary
                    phase["status"] = verdict(phase["returncode"], summary["totalTestCount"],
                                              summary["failedTests"], summary["skippedTests"])
                    if summary["totalTestCount"] < 30:
                        phase.update(status="FAIL", error="Expected all 30 UI tests; discovery may be incomplete")
                except (OSError, subprocess.CalledProcessError, ValueError, KeyError) as error:
                    phase.update(status="FAIL", error="Cannot verify UI result: " + str(error))
                save()
    except (OSError, subprocess.CalledProcessError, ValueError, RuntimeError) as error:
        report["phases"].append({"name": "setup", "status": "FAIL", "seconds": 0, "log": "none", "error": str(error)})
    except KeyboardInterrupt:
        report["phases"].append({"name": "interrupted", "status": "FAIL", "seconds": 0, "log": "none"})
    finally:
        save(complete=True)
    print(f"{report['automated_status']}: {output / 'report.md'}", flush=True)
    return {"PASS": 0, "FAIL": 1, "REVIEW": 2}[report["automated_status"]]


if __name__ == "__main__":
    sys.exit(main())
