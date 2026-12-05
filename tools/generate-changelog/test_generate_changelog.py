"""Tests for generate_changelog against a throwaway repository with tags."""

import json
import os
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import generate_changelog  # noqa: E402


class FixtureRepo:
    def __init__(self):
        self.dir = tempfile.TemporaryDirectory()
        self.path = self.dir.name
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.email", "test@example.com")
        self.git("config", "user.name", "Test")
        self.git("config", "tag.gpgSign", "false")
        self.git("config", "commit.gpgSign", "false")

    def git(self, *args):
        env = dict(os.environ, GIT_COMMITTER_DATE="2026-12-01T10:00:00Z", GIT_AUTHOR_DATE="2026-12-01T10:00:00Z")
        return subprocess.run(["git", "-C", self.path, *args], check=True, capture_output=True, text=True,
                              env=env).stdout

    def commit(self, path, subject):
        full = os.path.join(self.path, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "a") as f:
            f.write(subject + "\n")
        self.git("add", path)
        self.git("commit", "-q", "-m", subject)

    def tag(self, build, notes):
        message = "TestFlight build %s\n\n" % build + "".join("- %s\n" % n for n in notes)
        self.git("tag", "-a", "testflight/%s" % build, "-m", message)


class ChangelogTests(unittest.TestCase):
    def setUp(self):
        self.repo = FixtureRepo()
        r = self.repo
        r.commit("VoiceMuxApp/a.swift", "Add the first screen")
        r.tag(100, ["Add the first screen"])
        r.commit("VoiceMuxApp/b.swift", "Fix the second screen")
        r.commit("VoiceMuxTests/b.swift", "Test the second screen")
        r.commit("tools/x.py", "Add a tool")
        r.commit(".github/workflows/ci.yml", "Run the tool in CI")
        r.tag(200, ["Fix the second screen"])
        r.commit("VoiceMuxApp/c.swift", "Show the third screen")
        r.commit("VoiceMuxApp/d.swift", "Say what the fourth does")
        r.commit("README.md", "Describe it")

    def tearDown(self):
        self.repo.dir.cleanup()

    def log(self, build="300"):
        return generate_changelog.changelog(self.repo.path, "HEAD", build, "2026-12-05T00:00:00+00:00")

    def test_this_build_lists_app_commits_since_the_last_tag_newest_first(self):
        current = self.log()["builds"][0]
        self.assertEqual(current["build"], "300")
        self.assertEqual(current["notes"], ["Say what the fourth does", "Show the third screen"])
        self.assertEqual(current["commit"], self.repo.git("rev-parse", "HEAD").strip())

    def test_tagged_builds_follow_newest_first_with_their_notes(self):
        builds = self.log()["builds"]
        self.assertEqual([b["build"] for b in builds], ["300", "200", "100"])
        self.assertEqual(builds[1]["notes"], ["Fix the second screen"])
        self.assertEqual(builds[2]["notes"], ["Add the first screen"])
        self.assertTrue(builds[1]["date"].startswith("2026-12-01"))

    def test_build_numbers_order_numerically(self):
        self.repo.tag(1000, ["Later"])
        self.repo.commit("VoiceMuxApp/e.swift", "After the big one")
        builds = self.log("1001")["builds"]
        self.assertEqual([b["build"] for b in builds], ["1001", "1000", "200", "100"])
        self.assertEqual(builds[0]["notes"], ["After the big one"])

    def test_tests_tools_and_ci_are_left_out(self):
        notes = [n for b in self.log()["builds"] for n in b["notes"]]
        for left_out in ["Test the second screen", "Add a tool", "Run the tool in CI", "Describe it"]:
            self.assertNotIn(left_out, notes)

    def test_lightweight_and_non_numeric_tags_are_ignored(self):
        self.repo.git("tag", "testflight/999")
        self.repo.git("tag", "-a", "testflight/latest", "-m", "- nope")
        self.assertEqual([b["build"] for b in self.log()["builds"]], ["300", "200", "100"])

    def test_a_rebuild_of_a_tagged_number_is_not_listed_twice(self):
        builds = self.log("200")["builds"]
        self.assertEqual([b["build"] for b in builds], ["200", "100"])

    def test_main_writes_the_json_and_the_tag_message(self):
        out = os.path.join(self.repo.path, "out", "Changelog.json")
        notes = os.path.join(self.repo.path, "notes.txt")
        status = generate_changelog.main(["--build-number", "300", "--output", out, "--notes-output", notes,
                                          "--repo", self.repo.path])
        self.assertEqual(status, 0)
        with open(out) as f:
            log = json.load(f)
        self.assertEqual(log["version"], 1)
        self.assertEqual(log["builds"][0]["build"], "300")
        with open(notes) as f:
            message = f.read()
        self.assertEqual(message, "TestFlight build 300\n\n- Say what the fourth does\n- Show the third screen\n")
        # The message reads back as the same notes once it is a tag.
        self.assertEqual(generate_changelog.notes_from_message(message), log["builds"][0]["notes"])


if __name__ == "__main__":
    unittest.main()
