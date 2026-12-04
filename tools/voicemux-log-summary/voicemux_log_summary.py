#!/usr/bin/env python3
"""Turn a VoiceMux Export Logs file into a triage summary.

Usage:
  voicemux-log-summary EXPORT [--since TIME] [--category NAME[,NAME...]]

EXPORT is the .txt or .zip that Settings > Export Logs shares. The summary lists:
  - launches: version, build and GhosttyKit, from each launch line
  - warnings and errors by category and event: count, first and last time, error domains and codes
  - reconnects: each attempt from the Reconnects section, the transport close before it, and what became of
    the scroll anchor (found, fell back to the bottom, skipped), with the distance it moved; identical lines
    within an attempt are shown once with a count
  - redraw.settled: count, p50, p90 and max duration_ms, how they ended (quiet, cap, input), by cause
  - pane.resized lines with mismatch=true
  - dictation: each start, its step timings, the phases it went through and any failure with its error
  - MetricKit payloads in a .zip: crashes (exception, signal, termination) and hangs (duration)

Options:
  --since TIME      Only lines at or after TIME, an ISO 8601 prefix such as 2026-12-04 or 2026-12-04T12:30.
  --category NAMES  Only lines in these categories (app, ssh, tmux, reconnect, terminal, dictation, agent,
                    audio, settings, ui), comma separated or repeated. Reconnect attempts count as reconnect.
"""

import argparse
import json
import re
import sys
import zipfile
from collections import OrderedDict, defaultdict
from datetime import datetime, timezone

LINE = re.compile(r"^(\d{4}-\d\d-\d\dT[\d:.]+Z) (debug|info|warning|error) (\w+) (\S+)(?: (.*))?$")
RECONNECT_LINE = re.compile(r"^(\d{4}-\d\d-\d\dT[\d:.]+Z) (\S+)(?: (.*))?$")
FIELD = re.compile(r'([A-Za-z0-9_.]+)=("(?:[^"\\]|\\.)*"|\S*)')
SECTION = re.compile(r"^== (.+) ==$")
DICTATION_FAILURES = {"start.failed", "capture.failed", "capture.startFailed", "start.timedOut", "failed",
                      "prepare.failed"}
ANCHOR_WINDOW_SECONDS = 60


class Entry:
    __slots__ = ("time", "level", "category", "event", "fields")

    def __init__(self, time, level, category, event, fields):
        self.time = time
        self.level = level
        self.category = category
        self.event = event
        self.fields = fields


def parse_fields(text):
    fields = OrderedDict()
    for key, value in FIELD.findall(text or ""):
        if len(value) >= 2 and value[0] == '"' and value[-1] == '"':
            value = value[1:-1].replace('\\"', '"')
        fields[key] = value
    return fields


def seconds(time):
    """`time`, an export's UTC timestamp, as seconds since the epoch."""
    moment = datetime.strptime(time, "%Y-%m-%dT%H:%M:%S.%fZ")
    return moment.replace(tzinfo=timezone.utc).timestamp()


class Export:
    def __init__(self):
        self.header = OrderedDict()
        self.entries = []
        self.reconnects = []
        self.metrickit = []
        self.unparsed = 0


def read_export(path):
    """The export's text and MetricKit payloads, from a .txt or a .zip."""
    if zipfile.is_zipfile(path):
        text, payloads = "", []
        with zipfile.ZipFile(path) as archive:
            for name in sorted(archive.namelist()):
                base = name.rsplit("/", 1)[-1]
                if base.endswith(".txt") and base.startswith("VoiceMux-logs"):
                    text = archive.read(name).decode("utf-8", "replace")
                elif base.endswith(".json"):
                    try:
                        payloads.append((base, json.loads(archive.read(name))))
                    except ValueError:
                        payloads.append((base, None))
        return text, payloads
    with open(path, encoding="utf-8", errors="replace") as handle:
        return handle.read(), []


def parse(text, payloads=()):
    export = Export()
    export.metrickit = list(payloads)
    section = None
    for raw in text.splitlines():
        line = raw.rstrip()
        match = SECTION.match(line)
        if match:
            section = match.group(1)
            continue
        if not line:
            continue
        if section is None:
            if ": " in line:
                key, value = line.split(": ", 1)
                export.header[key] = value
            continue
        if section in ("Log", "System log (this launch)"):
            match = LINE.match(line)
            if not match:
                export.unparsed += 1
                continue
            time, level, category, event, rest = match.groups()
            export.entries.append(Entry(time, level, category, event, parse_fields(rest)))
        elif section == "Reconnects":
            match = RECONNECT_LINE.match(line)
            if match:
                time, event, rest = match.groups()
                export.reconnects.append(Entry(time, "info", "reconnect", event, parse_fields(rest)))
    return export


def filtered(entries, since, categories):
    return [e for e in entries
            if (since is None or e.time >= since) and (not categories or e.category in categories)]


def percentile(values, fraction):
    ordered = sorted(values)
    if not ordered:
        return 0
    index = min(len(ordered) - 1, max(0, int(round(fraction * (len(ordered) - 1)))))
    return ordered[index]


def number(value):
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def show(value):
    return ("%d" % value) if float(value).is_integer() else ("%.1f" % value)


def error_text(fields):
    parts = []
    for prefix in ["error"] + ["underlying%d" % n for n in range(1, 4)]:
        domain = fields.get(prefix + "_domain")
        if domain:
            parts.append("%s %s" % (domain, fields.get(prefix + "_code", "?")))
    return " <- ".join(parts)


def launches_section(export, entries):
    out = ["Launches"]
    if export.header:
        out.append("  export: app %s, GhosttyKit %s, %s, %s, exported %s" % (
            export.header.get("App", "?"), export.header.get("GhosttyKit", "?"), export.header.get("System", "?"),
            export.header.get("Device", "?"), export.header.get("Exported", "?")))
    found = [e for e in entries if e.category == "app" and e.event == "launch"]
    for e in found:
        out.append("  %s  %s (%s)  GhosttyKit %s  %s" % (
            e.time, e.fields.get("version", "?"), e.fields.get("build", "?"), e.fields.get("ghosttykit", "?"),
            e.fields.get("system", "")))
    if not found:
        out.append("  none in range")
    return out


def problems_section(entries):
    out = ["Warnings and errors"]
    groups = OrderedDict()
    for e in entries:
        if e.level not in ("warning", "error"):
            continue
        group = groups.setdefault((e.level, e.category, e.event), {"count": 0, "first": e.time, "last": e.time,
                                                                   "errors": defaultdict(int)})
        group["count"] += 1
        group["last"] = e.time
        described = error_text(e.fields)
        if described:
            group["errors"][described] += 1
        elif "reason" in e.fields:
            group["errors"]["reason=" + e.fields["reason"]] += 1
    if not groups:
        out.append("  none")
    for (level, category, event), group in sorted(groups.items(), key=lambda item: (-item[1]["count"], item[0])):
        out.append("  %-7s %-9s %-24s x%-4d %s .. %s" % (level, category, event, group["count"], group["first"],
                                                          group["last"]))
        for described, count in sorted(group["errors"].items(), key=lambda item: -item[1])[:5]:
            out.append("      %dx %s" % (count, described))
    return out


def reconnects_section(export, entries, since):
    out = ["Reconnects"]
    begins = [e for e in export.reconnects if e.event == "reconnect.begin" and (since is None or e.time >= since)]
    anchors = [e for e in entries if e.category == "reconnect"]
    closes = [e for e in entries if e.event == "transport.closed"]
    if not begins and not anchors:
        out.append("  none")
        return out
    if not begins:
        out.append("  no reconnect attempts in the Reconnects section (it holds this launch only)")
    tallies = defaultdict(int)
    for index, begin in enumerate(begins):
        start = seconds(begin.time)
        end = seconds(begins[index + 1].time) if index + 1 < len(begins) else start + ANCHOR_WINDOW_SECONDS
        end = min(end, start + ANCHOR_WINDOW_SECONDS)
        before = [c for c in closes if start - 5 <= seconds(c.time) <= start + 1]
        cause = ("closed %s" % before[-1].fields.get("reason", "?")) if before else "no close logged"
        out.append("  %s  session=%s source=%s (%s)" % (begin.time, begin.fields.get("session", "?"),
                                                        begin.fields.get("source", "?"), cause))
        window = [a for a in anchors if start <= seconds(a.time) < end]
        # Identical lines (an anchor reapplied at every redraw) collapse into the first, with a count.
        shown = OrderedDict()
        for a in window:
            outcome = anchor_outcome(a)
            if outcome:
                tallies[outcome.split(",")[0].split(" (")[0]] += 1
            text = "      %s %s%s" % (a.event, " ".join("%s=%s" % kv for kv in a.fields.items()),
                                      ("  -> " + outcome) if outcome else "")
            shown[text] = shown.get(text, 0) + 1
        for text, count in shown.items():
            out.append(text + ("  (x%d)" % count if count > 1 else ""))
        if not window:
            out.append("      no anchor lines")
    if not begins:
        shown = OrderedDict()
        for a in anchors:
            outcome = anchor_outcome(a)
            if outcome:
                tallies[outcome.split(",")[0].split(" (")[0]] += 1
            text = "%s %s" % (a.event, " ".join("%s=%s" % kv for kv in a.fields.items()))
            first, count = shown.get(text, (a.time, 0))
            shown[text] = (first, count + 1)
        for text, (first, count) in shown.items():
            out.append("  %s %s%s" % (first, text, "  (x%d)" % count if count > 1 else ""))
    if tallies:
        out.append("  anchor outcomes: " + ", ".join("%s %d" % kv for kv in sorted(tallies.items())))
    return out


def anchor_outcome(entry):
    if entry.event in ("anchor.restored", "anchor.reapplied"):
        if entry.fields.get("found") == "true":
            return "found, moved %s" % entry.fields.get("distance", "0")
        return "fell back"
    if entry.event == "anchor.skipped":
        return "skipped (%s)" % entry.fields.get("reason", "?")
    return None


def redraw_section(entries):
    out = ["Redraws (redraw.settled)"]
    settled = [e for e in entries if e.event == "redraw.settled"]
    if not settled:
        out.append("  none")
        return out

    def stats(group):
        durations = [d for d in (number(e.fields.get("duration_ms")) for e in group) if d is not None]
        endings = defaultdict(int)
        for e in group:
            endings[e.fields.get("ended", "?")] += 1
        return "%d, duration_ms p50 %s p90 %s max %s, ended %s" % (
            len(group), show(percentile(durations, 0.5)), show(percentile(durations, 0.9)),
            show(max(durations) if durations else 0), ", ".join("%s %d" % kv for kv in sorted(endings.items())))

    out.append("  all: " + stats(settled))
    causes = OrderedDict()
    for e in settled:
        causes.setdefault(e.fields.get("cause", "?"), []).append(e)
    for cause, group in sorted(causes.items()):
        out.append("  %s: %s" % (cause, stats(group)))
    return out


def mismatch_section(entries):
    out = ["Size mismatches (pane.resized mismatch=true)"]
    resized = [e for e in entries if e.event == "pane.resized"]
    found = [e for e in resized if e.fields.get("mismatch") == "true"]
    out.append("  %d of %d resizes" % (len(found), len(resized)))
    for e in found:
        out.append("  %s pane=%s surface_cells=%s tmux_cells=%s overscan_rows=%s" % (
            e.time, e.fields.get("pane", "?"), e.fields.get("surface_cells", "?"), e.fields.get("tmux_cells", "?"),
            e.fields.get("overscan_rows", "?")))
    return out


def dictation_section(entries):
    out = ["Dictation"]
    runs = OrderedDict()
    loose = []
    for e in entries:
        if e.category != "dictation":
            continue
        run_id = e.fields.get("id")
        if run_id is None:
            loose.append(e)
            continue
        runs.setdefault(run_id, []).append(e)
    if not runs and not loose:
        out.append("  none")
        return out
    # A run's id moves on as it ends, so a run of only `phase=idle` is the end of the one before it.
    runs = OrderedDict((run_id, group) for run_id, group in runs.items()
                       if any(e.event != "phase" or e.fields.get("phase") != "idle" for e in group))
    failures = 0
    for run_id, group in runs.items():
        steps = ["%s %sms" % (e.fields.get("step", "?"), e.fields.get("elapsed_ms", "?"))
                 for e in group if e.event in ("start.step", "capture.step")]
        phases = ["%s%s" % (e.fields.get("phase", "?"),
                            (" %sms" % e.fields["elapsed_ms"]) if "elapsed_ms" in e.fields else "")
                  for e in group if e.event == "phase"]
        failed = [e for e in group if e.event in DICTATION_FAILURES]
        failures += len(failed)
        out.append("  run %s at %s%s" % (run_id, group[0].time, "  FAILED" if failed else ""))
        if steps:
            out.append("      steps: " + ", ".join(steps))
        if phases:
            out.append("      phases: " + " > ".join(phases))
        for e in failed:
            out.append("      %s %s step=%s %s" % (e.level, e.event, e.fields.get("step", "-"), error_text(e.fields)))
    for e in loose:
        if e.event in DICTATION_FAILURES or e.level in ("warning", "error"):
            failures += 1
            out.append("  %s %s %s %s" % (e.time, e.level, e.event, error_text(e.fields)))
        elif e.event == "capture.step":
            out.append("  %s capture %s %sms" % (e.time, e.fields.get("step", "?"), e.fields.get("elapsed_ms", "?")))
    out.append("  %d runs, %d failures" % (len(runs), failures))
    return out


def metrickit_section(export):
    out = ["MetricKit"]
    if not export.metrickit:
        out.append("  no payloads (they come in a .zip export)")
        return out
    for name, payload in export.metrickit:
        if payload is None:
            out.append("  %s: not JSON" % name)
            continue
        crashes = payload.get("crashDiagnostics") or []
        hangs = payload.get("hangDiagnostics") or []
        out.append("  %s: %d crashes, %d hangs, %s .. %s" % (
            name, len(crashes), len(hangs), payload.get("timeStampBegin", "?"), payload.get("timeStampEnd", "?")))
        for crash in crashes:
            meta = crash.get("diagnosticMetaData", {})
            out.append("      crash: exception %s signal %s code %s, %s, build %s %s" % (
                meta.get("exceptionType", "?"), meta.get("signal", "?"), meta.get("exceptionCode", "?"),
                meta.get("terminationReason", "no termination reason"), meta.get("appVersion", "?"),
                meta.get("appBuildVersion", "?")))
        for hang in hangs:
            meta = hang.get("diagnosticMetaData", {})
            out.append("      hang: %s, build %s %s" % (meta.get("hangDuration", "?"), meta.get("appVersion", "?"),
                                                       meta.get("appBuildVersion", "?")))
    return out


def summarize(export, since=None, categories=None):
    categories = set(categories or [])
    entries = filtered(export.entries, since, categories)
    reconnect_export = export
    if categories and "reconnect" not in categories:
        reconnect_export = Export()
    sections = [
        launches_section(export, entries),
        problems_section(entries),
        reconnects_section(reconnect_export, entries, since),
        redraw_section(entries),
        mismatch_section(entries),
        dictation_section(entries),
        metrickit_section(export),
    ]
    scope = "%d lines" % len(entries)
    if since:
        scope += " since %s" % since
    if categories:
        scope += " in %s" % ", ".join(sorted(categories))
    if export.unparsed:
        scope += ", %d lines not understood" % export.unparsed
    return "\n\n".join(["VoiceMux log summary (%s)" % scope] + ["\n".join(s) for s in sections]) + "\n"


def main(argv=None):
    parser = argparse.ArgumentParser(
        prog="voicemux-log-summary", description=__doc__.split("\n\n", 1)[1],
        formatter_class=argparse.RawDescriptionHelpFormatter, usage=argparse.SUPPRESS, add_help=True)
    parser.add_argument("export", help=argparse.SUPPRESS)
    parser.add_argument("--since", help=argparse.SUPPRESS)
    parser.add_argument("--category", action="append", default=[], help=argparse.SUPPRESS)
    args = parser.parse_args(argv)
    categories = [name.strip() for value in args.category for name in value.split(",") if name.strip()]
    try:
        text, payloads = read_export(args.export)
    except OSError as error:
        print("voicemux-log-summary: %s" % error, file=sys.stderr)
        return 1
    sys.stdout.write(summarize(parse(text, payloads), since=args.since, categories=categories))
    return 0


if __name__ == "__main__":
    sys.exit(main())
