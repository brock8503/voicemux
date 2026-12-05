"""Builds the changelog the app shows in Settings > About > What's New.

Every TestFlight build is an annotated tag testflight/<build_number> at the commit it was built from; the tag's
message is that build's notes, one "- " bullet per line. The build being made now gets the subjects of the commits
since the last such tag that touch the app's code (VoiceMuxApp/), newest first. The TestFlight job writes the
JSON into the app's resources before it archives, then tags the build with --notes-output's text once the upload
succeeds. Run it locally to preview:

    tools/generate-changelog/generate-changelog --build-number 999999 --output /tmp/Changelog.json
"""

import argparse
import datetime
import json
import os
import subprocess
import sys

TAG_PREFIX = "testflight/"
APP_PATH = "VoiceMuxApp/"
# A first run with no tag at all would list the whole history; this many subjects is plenty.
MAX_NOTES = 200


def git(repo, *args):
    return subprocess.run(
        ["git", "-C", repo, *args], check=True, capture_output=True, text=True
    ).stdout


def tagged_builds(repo):
    """The tagged builds, newest (highest build number) first, each with its date, commit and notes."""
    fields = "%(refname:strip=2)%00%(taggerdate:iso8601-strict)%00%(*objectname)%00%(objectname)%00%(contents)%00%01"
    out = git(repo, "for-each-ref", "--format=" + fields, "refs/tags/" + TAG_PREFIX)
    builds = []
    for record in out.split("\x01"):
        record = record.lstrip("\n")
        if not record:
            continue
        name, date, peeled, sha, contents = (record.split("\x00") + [""] * 5)[:5]
        number = name[len(TAG_PREFIX):]
        if not number.isdigit() or not peeled:
            # Not a build number, or a lightweight tag with no notes of its own.
            continue
        builds.append({
            "build": number,
            "date": date,
            "commit": peeled,
            "notes": notes_from_message(contents),
        })
    builds.sort(key=lambda b: int(b["build"]), reverse=True)
    return builds


def notes_from_message(message):
    notes = []
    for line in message.splitlines():
        line = line.strip()
        if line.startswith("- "):
            notes.append(line[2:].strip())
        elif line.startswith("-----BEGIN"):
            # A signed tag's signature follows the message.
            break
    return [n for n in notes if n]


def last_tag_reachable(repo, head):
    """The newest testflight tag that head contains, or None."""
    try:
        return git(repo, "describe", "--tags", "--abbrev=0", "--match", TAG_PREFIX + "*", head).strip() or None
    except subprocess.CalledProcessError:
        return None


def new_notes(repo, head, since):
    """Subjects of the commits after `since` up to head that touch the app's code, newest first."""
    span = head if since is None else since + ".." + head
    out = git(repo, "log", "--no-merges", "--format=%s", span, "--", APP_PATH)
    subjects = [s.strip() for s in out.splitlines() if s.strip()]
    return subjects[:MAX_NOTES]


def changelog(repo, head, build_number, now):
    builds = [b for b in tagged_builds(repo) if b["build"] != build_number]
    since = last_tag_reachable(repo, head)
    current = {
        "build": build_number,
        "date": now,
        "commit": git(repo, "rev-parse", head).strip(),
        "notes": new_notes(repo, head, since),
    }
    return {"version": 1, "builds": [current] + builds}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--build-number", required=True, help="the build being made")
    parser.add_argument("--output", required=True, help="where to write the JSON")
    parser.add_argument("--notes-output", help="also write this build's notes as a tag message")
    parser.add_argument("--repo", default=os.getcwd(), help="the repository (default: the current directory)")
    parser.add_argument("--head", default="HEAD", help="the commit being built (default: HEAD)")
    args = parser.parse_args(argv)
    if not args.build_number.isdigit():
        parser.error("--build-number must be digits")

    now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat()
    log = changelog(args.repo, args.head, args.build_number, now)
    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
    with open(args.output, "w", encoding="utf-8") as f:
        json.dump(log, f, ensure_ascii=False, indent=1)
        f.write("\n")
    if args.notes_output:
        notes = log["builds"][0]["notes"]
        with open(args.notes_output, "w", encoding="utf-8") as f:
            f.write("TestFlight build %s\n\n" % args.build_number)
            f.write("".join("- %s\n" % n for n in notes) or "- No app changes.\n")
    print("%d builds, %d notes for build %s" % (len(log["builds"]), len(log["builds"][0]["notes"]), args.build_number))
    return 0


if __name__ == "__main__":
    sys.exit(main())
