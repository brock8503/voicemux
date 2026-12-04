#!/usr/bin/env python3
"""Tests for voicemux_log_summary.py.

fixtures/simulator-export.txt is an Export Logs file the app wrote in the simulator: a session with two panes, a
connection the simulated server dropped and the reconnect that followed, and a dictation, with Detailed Logging on.
fixtures/supplement-export.txt holds lines in the same format for what the simulator doesn't produce: redraw
timings, a size mismatch, a failed dictation with its error chain, an anchor that fell back, repeated errors.
"""
import contextlib
import io
import json
import os
import sys
import tempfile
import unittest
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import voicemux_log_summary as summary  # noqa: E402


def fixture(name):
    return os.path.join(HERE, "fixtures", name)


def summarize(name, **options):
    text, payloads = summary.read_export(fixture(name))
    return summary.summarize(summary.parse(text, payloads), **options)


def section(text, title):
    """The lines of one section of a summary, without its title."""
    blocks = text.split("\n\n")
    for block in blocks:
        lines = block.splitlines()
        if lines and lines[0] == title:
            return lines[1:]
    raise AssertionError("no %s section in:\n%s" % (title, text))


class SimulatorExportTests(unittest.TestCase):
    def setUp(self):
        self.text = summarize("simulator-export.txt")

    def test_every_log_line_is_understood(self):
        text, _ = summary.read_export(fixture("simulator-export.txt"))
        export = summary.parse(text)
        self.assertEqual(export.unparsed, 0)
        self.assertGreater(len(export.entries), 700)
        self.assertEqual(export.header["App"], "0.1.0 (18)")

    def test_launches_are_listed_with_version_and_ghosttykit(self):
        launches = section(self.text, "Launches")
        self.assertIn("iPhone18,3-simulator", launches[0])
        self.assertEqual(sum(1 for line in launches if "0.1.0 (18)  GhosttyKit 1.3.2-dev release-fast" in line), 5)

    def test_the_reconnect_shows_its_cause_and_the_anchor_it_found(self):
        reconnects = section(self.text, "Reconnects")
        self.assertIn("source=transport_loss (closed transportClosed)", reconnects[0])
        self.assertIn("anchor.restored", reconnects[2])
        self.assertIn("-> found, moved -3", reconnects[2])
        self.assertEqual(reconnects[-1], "  anchor outcomes: found 1")

    def test_resizes_dictation_and_warnings(self):
        self.assertEqual(section(self.text, "Size mismatches (pane.resized mismatch=true)"), ["  0 of 71 resizes"])
        dictation = section(self.text, "Dictation")
        self.assertIn("phases: starting 8.366ms > recording 191.254ms > transcribing 3463.762ms", dictation[1])
        self.assertEqual(dictation[-1], "  1 runs, 0 failures")
        problems = section(self.text, "Warnings and errors")
        self.assertIn("transport.closed", problems[0])
        self.assertEqual(problems[1].strip(), "1x reason=transportClosed")


class SupplementExportTests(unittest.TestCase):
    def setUp(self):
        self.text = summarize("supplement-export.txt")

    def test_redraws_have_percentiles_and_endings_by_cause(self):
        self.assertEqual(section(self.text, "Redraws (redraw.settled)"), [
            "  all: 5, duration_ms p50 80 p90 500 max 500, ended cap 1, input 1, quiet 3",
            "  pane_switch: 2, duration_ms p50 80 p90 120 max 120, ended input 1, quiet 1",
            "  resize: 3, duration_ms p50 60 p90 500 max 500, ended cap 1, quiet 2",
        ])

    def test_only_mismatched_resizes_are_listed(self):
        self.assertEqual(section(self.text, "Size mismatches (pane.resized mismatch=true)"), [
            "  1 of 2 resizes",
            "  2026-12-04T16:00:11.000Z pane=1 surface_cells=41x61 tmux_cells=40x44 overscan_rows=17",
        ])

    def test_a_failed_dictation_shows_its_steps_and_error_chain(self):
        dictation = "\n".join(section(self.text, "Dictation"))
        self.assertIn("run 7 at 2026-12-04T16:01:00.000Z  FAILED", dictation)
        self.assertIn("capture.startFailed com.apple.coreaudio.avfaudio 561017449 <- NSOSStatusErrorDomain -50",
                      dictation)
        self.assertIn("steps: audio.firstBuffer 420.500ms", dictation)
        self.assertIn("2 runs, 3 failures", dictation)

    def test_anchor_outcomes_tell_found_from_fell_back_and_skipped(self):
        reconnects = section(self.text, "Reconnects")
        self.assertIn("source=keepalive_timeout (closed keepaliveTimeout)", reconnects[0])
        self.assertIn("-> fell back", reconnects[2])
        self.assertIn("-> skipped (not_viewport)", reconnects[3])
        self.assertIn("no anchor lines", reconnects[5])
        self.assertEqual(reconnects[-1], "  anchor outcomes: fell back 1, found 49, skipped 1")

    def test_repeated_identical_reconnect_lines_collapse_with_a_count(self):
        reconnects = section(self.text, "Reconnects")
        start = next(i for i, line in enumerate(reconnects) if line.startswith("  2026-12-04T16:09:00.010Z"))
        self.assertEqual(reconnects[start + 1:start + 5], [
            "      anchor.carried panes=1 scrolled=1",
            "      anchor.restored rows_above_bottom=40 findable=true found=true distance=0 history_rows=2000"
            "  -> found, moved 0",
            "      anchor.reapplied found=true distance=0 dropped_to_bottom=false  -> found, moved 0  (x47)",
            "      anchor.reapplied found=true distance=4 dropped_to_bottom=false  -> found, moved 4",
        ])

    def test_repeated_errors_are_counted_once_with_first_and_last_time(self):
        problems = section(self.text, "Warnings and errors")
        line = next(line for line in problems if "library.prewarmFailed" in line)
        self.assertIn("x2", line)
        self.assertIn("2026-12-04T16:06:30.000Z .. 2026-12-04T16:07:30.000Z", line)
        self.assertIn("      2x NIOCore.IOError 61", problems)

    def test_a_quoted_value_keeps_its_quotes_spaces_and_equals(self):
        text, _ = summary.read_export(fixture("supplement-export.txt"))
        resolved = [e for e in summary.parse(text).entries if e.event == "auth.resolved"]
        self.assertEqual(resolved[0].fields["server"], 'Build "Lab" = 2')
        self.assertEqual(resolved[0].fields["method"], "key")


class OptionsTests(unittest.TestCase):
    def run_main(self, *argv):
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            self.assertEqual(summary.main(list(argv)), 0)
        return output.getvalue()

    def test_since_drops_earlier_lines(self):
        text = self.run_main(fixture("supplement-export.txt"), "--since", "2026-12-04T16:05")
        self.assertIn("since 2026-12-04T16:05", text.splitlines()[0])
        self.assertEqual(section(text, "Redraws (redraw.settled)"), ["  none"])
        self.assertNotIn("run 7", text)
        self.assertIn("source=keepalive_timeout", text)

    def test_category_keeps_only_those_lines(self):
        text = self.run_main(fixture("supplement-export.txt"), "--category", "dictation,terminal")
        problems = "\n".join(section(text, "Warnings and errors"))
        self.assertIn("capture.startFailed", problems)
        self.assertNotIn("transport.closed", problems)
        self.assertEqual(section(text, "Reconnects"), ["  none"])
        self.assertIn("resize: 3", text)

    def test_a_zip_export_summarizes_its_metrickit_payloads(self):
        with open(fixture("supplement-export.txt"), encoding="utf-8") as handle:
            export_text = handle.read()
        payload = {
            "timeStampBegin": "2026-12-03 16:00:00", "timeStampEnd": "2026-12-04 16:00:00",
            "crashDiagnostics": [{"diagnosticMetaData": {
                "exceptionType": 1, "signal": 11, "exceptionCode": 0, "appVersion": "1.4",
                "appBuildVersion": "485966", "terminationReason": "Namespace SIGNAL, Code 11"}}],
            "hangDiagnostics": [{"diagnosticMetaData": {"hangDuration": "2.5 sec", "appVersion": "1.4",
                                                         "appBuildVersion": "485966"}}],
        }
        with tempfile.TemporaryDirectory() as directory:
            path = os.path.join(directory, "VoiceMux-logs-2026-12-04-162000.zip")
            with zipfile.ZipFile(path, "w") as archive:
                archive.writestr("VoiceMux-logs-2026-12-04-162000/VoiceMux-logs-2026-12-04-162000.txt", export_text)
                archive.writestr("VoiceMux-logs-2026-12-04-162000/metrickit-20261204-a1b2c3d4.json",
                                 json.dumps(payload))
            text = self.run_main(path)
        self.assertEqual(section(text, "MetricKit"), [
            "  metrickit-20261204-a1b2c3d4.json: 1 crashes, 1 hangs, 2026-12-03 16:00:00 .. 2026-12-04 16:00:00",
            "      crash: exception 1 signal 11 code 0, Namespace SIGNAL, Code 11, build 1.4 485966",
            "      hang: 2.5 sec, build 1.4 485966",
        ])
        self.assertIn("resize: 3", text)

    def test_a_missing_file_is_an_error_not_a_traceback(self):
        errors = io.StringIO()
        with contextlib.redirect_stderr(errors):
            self.assertEqual(summary.main([fixture("no-such-export.txt")]), 1)
        self.assertIn("voicemux-log-summary:", errors.getvalue())


if __name__ == "__main__":
    unittest.main()
