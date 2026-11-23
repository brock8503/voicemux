#!/usr/bin/env python3
"""Sync the Remux tool catalog to an ElevenLabs Conversational AI agent.

Usage:
    python3 -I scripts/sync_agent_tools.py <agent_id> [--full-control] [--apply] [--snapshot PATH]

Reads the exported client-tool JSON (default: RemuxAppTests/Agent/Fixtures/agent-tools.snapshot.json,
or agent-tools.full-control.snapshot.json with --full-control; regenerate both with
REMUX_UPDATE_AGENT_TOOL_SNAPSHOT=1 on RemuxToolSchemaExportTests). The API key comes only from the
ELEVENLABS_API_KEY environment variable and is never printed. The default is a dry run that prints
the added (+), changed (~), removed (-) and unchanged (=) client tools by name; --apply writes.

Where client tools live (checked against https://elevenlabs.io/docs/api-reference/agents/update and
.../tools/create + .../tools/list): the agent's inline `conversation_config.agent.prompt.tools` is
DEPRECATED ("use tool_ids instead"), so this script manages workspace tool resources:
    GET   /v1/convai/agents/{agent_id}         -> conversation_config.agent.prompt.{tool_ids,tools}
    GET   /v1/convai/tools?types=client        -> {tools: [{id, tool_config}], has_more, next_cursor}
    POST  /v1/convai/tools   {tool_config}     -> {id, ...}
    PATCH /v1/convai/tools/{tool_id} {tool_config}
    PATCH /v1/convai/agents/{agent_id} {conversation_config: {agent: {prompt: {tool_ids, tools}}}}
ASSUMPTIONS not confirmed by the docs pages read: the `xi-api-key` auth header, GET agent returning
the same conversation_config shape as the PATCH response, and PATCH /v1/convai/tools/{id} taking
{tool_config}. Legacy inline copies of catalog tools are migrated to workspace tools.

Preservation rule: only `type: client` tools whose names are in CATALOG_NAMES (the union of every
catalog tool name, including the full-control `tmux` tool) are ever touched. Webhook, system, MCP and
any client tool with another name are left exactly as they are. Removal only detaches a tool from the
agent's tool_ids (or drops the inline copy); workspace tool resources are never deleted.
"""
import argparse
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

API_BASE = "https://api.elevenlabs.io"
FIXTURES = os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir,
                        "RemuxAppTests", "Agent", "Fixtures")
DEFAULT_SNAPSHOT = os.path.join(FIXTURES, "agent-tools.snapshot.json")
FULL_CONTROL_SNAPSHOT = os.path.join(FIXTURES, "agent-tools.full-control.snapshot.json")

# Every tool name in RemuxToolCatalog (26, including full-control `tmux`).
CATALOG_NAMES = frozenset("""
list_servers list_sessions get_screen_state read_pane list_agents get_settings
open_session switch_session focus_window focus_pane zoom_pane go_home open_herdr_workspace
type_text send_keys run_command new_window split_pane rename_window run_shortcut update_settings
close_pane close_window kill_session disconnect tmux
""".split())


def api_request(method, path, body=None):
    key = os.environ.get("ELEVENLABS_API_KEY", "")
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(API_BASE + path, data=data, method=method, headers={
        "xi-api-key": key, "Content-Type": "application/json", "Accept": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            payload = response.read()
    except urllib.error.HTTPError as error:
        detail = error.read().decode(errors="replace")[:500]
        raise SystemExit("ElevenLabs API %s %s failed: HTTP %d %s" % (method, path, error.code, detail))
    except urllib.error.URLError as error:
        raise SystemExit("ElevenLabs API %s %s failed: %s" % (method, path, error.reason))
    return json.loads(payload) if payload else {}


def is_catalog_client(config):
    return isinstance(config, dict) and config.get("type") == "client" and config.get("name") in CATALOG_NAMES


def strip_nulls(value):
    if isinstance(value, dict):
        return {k: strip_nulls(v) for k, v in value.items() if v is not None}
    if isinstance(value, list):
        return [strip_nulls(v) for v in value]
    return value


def same_tool(desired, actual):
    """Desired fields must match; server-added top-level defaults are ignored."""
    for key, value in desired.items():
        if key == "parameters":
            if strip_nulls(actual.get(key)) != strip_nulls(value):
                return False
        elif actual.get(key) != value:
            return False
    return True


def list_workspace_client_tools():
    tools, cursor = {}, None
    while True:
        query = {"types": "client", "page_size": "100"}
        if cursor:
            query["cursor"] = cursor
        page = api_request("GET", "/v1/convai/tools?" + urllib.parse.urlencode(query))
        for item in page.get("tools", []):
            tools[item["id"]] = item.get("tool_config", {})
        cursor = page.get("next_cursor")
        if not page.get("has_more") or not cursor:
            return tools


def load_snapshot(path):
    with open(path) as handle:
        tools = json.load(handle)
    names = [t["name"] for t in tools]
    if len(set(names)) != len(names):
        raise SystemExit("snapshot has duplicate tool names")
    unknown = set(names) - CATALOG_NAMES
    if unknown:
        raise SystemExit("snapshot tools missing from CATALOG_NAMES: %s" % ", ".join(sorted(unknown)))
    return tools


def plan_sync(agent_id, desired):
    """Returns (report lines, tool writes, agent prompt patch or None)."""
    agent = api_request("GET", "/v1/convai/agents/%s" % agent_id)
    prompt = agent.get("conversation_config", {}).get("agent", {}).get("prompt", {})
    tool_ids = list(prompt.get("tool_ids") or [])
    inline = list(prompt.get("tools") or [])
    workspace = list_workspace_client_tools()

    attached = {workspace[i]["name"]: i for i in tool_ids if i in workspace and is_catalog_client(workspace[i])}
    inline_catalog = {t["name"]: t for t in inline if is_catalog_client(t)}
    by_name = {c["name"]: i for i, c in workspace.items() if is_catalog_client(c)}
    desired_by_name = {t["name"]: t for t in desired}

    lines, writes = [], []  # writes: ("post", name, config) | ("patch", id, config)
    new_ids = []  # (name) to attach after POST, or existing ids
    attach = []   # entries: ("id", tool_id) or ("new", name)
    for name, config in desired_by_name.items():
        if name in attached:
            tool_id = attached[name]
            if name in inline_catalog:
                lines.append("~ %s (drop legacy inline copy)" % name)
            if same_tool(config, workspace[tool_id]):
                if name not in inline_catalog:
                    lines.append("= %s" % name)
            else:
                lines.append("~ %s" % name)
                writes.append(("patch", tool_id, config))
        elif name in by_name:
            tool_id = by_name[name]
            lines.append("+ %s (attach existing workspace tool%s)" % (
                name, " and migrate inline copy" if name in inline_catalog else ""))
            if not same_tool(config, workspace[tool_id]):
                writes.append(("patch", tool_id, config))
            attach.append(("id", tool_id))
        else:
            lines.append("+ %s%s" % (name, " (migrate inline copy to workspace tool)" if name in inline_catalog else ""))
            writes.append(("post", name, config))
            attach.append(("new", name))

    removed_ids = set()
    for name, tool_id in attached.items():
        if name not in desired_by_name:
            lines.append("- %s (detach from agent)" % name)
            removed_ids.add(tool_id)
    for name in inline_catalog:
        if name not in desired_by_name:
            lines.append("- %s (drop legacy inline copy)" % name)

    remaining_inline = [t for t in inline if not is_catalog_client(t)]
    inline_changed = len(remaining_inline) != len(inline)
    kept_ids = [i for i in tool_ids if i not in removed_ids]
    ids_changed = bool(removed_ids) or bool(attach)
    patch = None
    if ids_changed or inline_changed:
        patch = {"kept_ids": kept_ids, "attach": attach,
                 "inline": remaining_inline if inline_changed else None}
    return lines, writes, patch


def apply_plan(agent_id, writes, patch):
    created = {}
    for kind, target, config in writes:
        if kind == "patch":
            api_request("PATCH", "/v1/convai/tools/%s" % target, {"tool_config": config})
        else:
            created[target] = api_request("POST", "/v1/convai/tools", {"tool_config": config})["id"]
    if patch is None:
        return
    ids = patch["kept_ids"] + [created[v] if kind == "new" else v for kind, v in patch["attach"]]
    prompt = {"tool_ids": ids}
    if patch["inline"] is not None:
        prompt["tools"] = patch["inline"]
    api_request("PATCH", "/v1/convai/agents/%s" % agent_id,
                {"conversation_config": {"agent": {"prompt": prompt}}})


def main(argv=None):
    parser = argparse.ArgumentParser(description="Sync Remux client tools to an ElevenLabs agent.")
    parser.add_argument("agent_id")
    parser.add_argument("--full-control", action="store_true", help="include the full-control tmux tool")
    parser.add_argument("--apply", action="store_true", help="write changes (default is a dry run)")
    parser.add_argument("--snapshot", help="path to the exported tool JSON")
    args = parser.parse_args(argv)

    if not os.environ.get("ELEVENLABS_API_KEY"):
        print("error: ELEVENLABS_API_KEY is not set in the environment", file=sys.stderr)
        return 2
    path = args.snapshot or (FULL_CONTROL_SNAPSHOT if args.full_control else DEFAULT_SNAPSHOT)
    desired = load_snapshot(path)
    lines, writes, patch = plan_sync(args.agent_id, desired)
    print("Agent %s, %d catalog tools from %s" % (args.agent_id, len(desired), os.path.basename(path)))
    print("\n".join(lines) if lines else "(no catalog tools)")
    if not writes and patch is None:
        print("Agent is in sync.")
        return 0
    if not args.apply:
        print("(dry run, pass --apply to write)")
        return 0
    apply_plan(args.agent_id, writes, patch)
    print("Applied.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
