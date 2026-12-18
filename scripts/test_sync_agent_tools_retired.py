#!/usr/bin/env python3
"""Offline tests for the sync's retired tools (run by test_sync_agent_tools.py). The HTTP layer is stubbed."""
import unittest

from test_sync_agent_tools import FakeApi, SyncTests, agent, tool


class RetiredToolTests(unittest.TestCase):
    setUp = SyncTests.setUp
    run_main = SyncTests.run_main
    agent_patches = SyncTests.agent_patches

    def retired_scenario(self):
        workspace = {
            "tool_a": tool("list_servers"),
            "tool_herdr": tool("open_herdr_workspace"),
            "tool_herdr2": tool("open_herdr_workspace"),
            "tool_agents": tool("list_agents"),
            "tool_mine": tool("my_own_tool"),
        }
        ids = ["tool_a", "tool_herdr", "tool_herdr2", "tool_agents", "tool_mine"]
        return FakeApi(agent(ids, [tool("open_herdr_workspace", "legacy")]), workspace)

    def test_retired_tools_are_detached_and_others_kept(self):
        fake = self.retired_scenario()
        code, out, err = self.run_main(fake, ["--apply"])
        self.assertEqual(code, 0, err)
        self.assertIn("- open_herdr_workspace (retired; detach from agent)", out)
        self.assertIn("- list_agents (retired; detach from agent)", out)
        self.assertNotIn("my_own_tool", out)
        ids = [p["tool_ids"] for p in self.agent_patches(fake) if "tool_ids" in p][0]
        for gone in ("tool_herdr", "tool_herdr2", "tool_agents"):
            self.assertNotIn(gone, ids)
        self.assertIn("tool_mine", ids)
        self.assertIn("tool_a", ids)
        inline = [p["tools"] for p in self.agent_patches(fake) if "tools" in p][0]
        self.assertEqual(inline, [])
        self.assertFalse([c for c in fake.calls if c[0] == "DELETE"])

    def test_two_retired_workspace_tools_do_not_abort(self):
        fake = self.retired_scenario()
        code, out, err = self.run_main(fake, [])
        self.assertEqual(code, 0, err)
        self.assertEqual(fake.writes(), [])


if __name__ == "__main__":
    unittest.main()
