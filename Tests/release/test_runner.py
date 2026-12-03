import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch
import json
from run import core_summary, verdict, overall_status, write_core_xml, main, default_devices


class ReportTests(unittest.TestCase):
    def testBootedOldPhoneDoesNotExcludeNewestRuntime(self):
        inventory = {"devices": {
            "com.apple.CoreSimulator.SimRuntime.iOS-18-5": [
                {"name": "iPhone 16e - PATCO Release", "udid": "older", "state": "Booted"}],
            "com.apple.CoreSimulator.SimRuntime.iOS-27-2": [
                {"name": "iPhone 18 Pro - PATCO Release", "udid": "newer", "state": "Shutdown"}]
        }}
        with patch("run.capture", return_value=json.dumps(inventory)):
            self.assertEqual(default_devices(), ["newer", "older"])

    def testInterruptedCommandStillWritesFailedReport(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "interrupted"
            with patch("sys.argv", ["run.py", "--core-only", "--output", str(output)]), \
                 patch("run.capture", return_value=""), \
                 patch("run.subprocess.run", side_effect=KeyboardInterrupt), \
                 patch("builtins.print"):
                self.assertEqual(main(), 1)
            report = json.loads((output / "report.json").read_text())
            self.assertEqual(report["automated_status"], "FAIL")
            self.assertTrue((output / "report.md").exists())

    def testSerialResultsPreserveSkipsAndRejectTruncatedLogs(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "core.log"
            xml = Path(directory) / "core.xml"
            records = "Test Case '-[Suite ok]' passed (0.1 seconds).\nTest Case '-[Suite unavailable]' skipped (0.0 seconds).\n"
            log.write_text(records + "Executed 2 tests, with 1 test skipped and 0 failures\n")
            write_core_xml(log, xml)
            self.assertEqual(core_summary(xml)["unexpected_skips"], ["unavailable"])
            log.write_text(records + "Executed 3 tests, with 1 test skipped and 0 failures\n")
            with self.assertRaises(ValueError):
                write_core_xml(log, xml)

    def testIncompleteOrPartialRunsCannotReportReleasePass(self):
        self.assertEqual(overall_status(["PASS"], False, False), "RUNNING")
        self.assertEqual(overall_status(["PASS"], True, True), "REVIEW")
        self.assertEqual(overall_status(["PASS", "FAIL"], True, False), "FAIL")
        self.assertEqual(overall_status([], True, False), "FAIL")
        self.assertEqual(overall_status(["PASS"], True, False), "PASS")

    def testNoTestsOrFailedCommandCannotPass(self):
        self.assertEqual(verdict(0, 0, 0, 0), "FAIL")
        self.assertEqual(verdict(65, 30, 0, 0), "FAIL")
        self.assertEqual(verdict(0, 30, 1, 0), "FAIL")
        self.assertEqual(verdict(0, 30, 0, 1), "REVIEW")
        self.assertEqual(verdict(0, 30, 0, 0), "PASS")

    def testOnlyExplicitLiveNetworkSkipIsOptional(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "tests.xml"
            path.write_text('<testsuites><testsuite><testcase name="testLiveScheduleVerificationWhenRequested"><skipped/></testcase><testcase name="journey"><skipped/></testcase><testcase name="arrival"><failure/></testcase></testsuite></testsuites>')
            summary = core_summary(path)
            self.assertEqual(summary["total"], 3)
            self.assertEqual(summary["failed"], ["arrival"])
            self.assertEqual(summary["unexpected_skips"], ["journey"])
