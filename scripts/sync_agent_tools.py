#!/usr/bin/env python3
"""Sync the VoiceMux tool catalog to an ElevenLabs Conversational AI agent.

Usage:
    python3 -I scripts/sync_agent_tools.py <agent_id> [--full-control] [--apply] [--snapshot PATH]

Reads the exported client-tool JSON (default: VoiceMuxTests/Agent/Fixtures/agent-tools.snapshot.json,
or agent-tools.full-control.snapshot.json with --full-control; regenerate both with
VOICEMUX_UPDATE_AGENT_TOOL_SNAPSHOT=1 on VoiceMuxToolSchemaExportTests). The API key comes only from the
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

Preservation rule: only `type: client` tools whose names are in CATALOG_NAMES (read from the committed
agent-tools.names.json, the union of every catalog tool name including the full-control `tmux` tool,
kept in sync by a Swift test) are ever touched. Webhook, system, MCP and
any client tool with another name are left exactly as they are, except the RETIRED_NAMES the app removed,
which are detached. Removal only detaches a tool from the
agent's tool_ids (or drops the inline copy); workspace tool resources are never deleted.

Shared workspace tools: an unattached workspace client tool that already has a catalog name and already
matches the snapshot is attached as is. One that differs is only overwritten and attached with
--adopt-existing; otherwise it is reported and skipped, and the run never claims the agent is in sync. Two workspace
tools sharing a catalog name abort the run. Redirects are never followed (the API key is a header) and
the key is redacted from every error message. `tools` and `tool_ids` are never sent in one agent PATCH:
the new `tool_ids` go first, and only then are legacy inline copies dropped, so a failure between the
two leaves the agent with both copies rather than neither.
"""
import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

API_BASE = "https://api.elevenlabs.io"
FIXTURES = os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir,
                        "VoiceMuxTests", "Agent", "Fixtures")
DEFAULT_SNAPSHOT = os.path.join(FIXTURES, "agent-tools.snapshot.json")
FULL_CONTROL_SNAPSHOT = os.path.join(FIXTURES, "agent-tools.full-control.snapshot.json")

NAMES_FIXTURE = os.path.join(FIXTURES, "agent-tools.names.json")
AGENT_ID_PATTERN = re.compile(r"^[A-Za-z0-9_-]+$")


def load_catalog_names(path=NAMES_FIXTURE):
    try:
        with open(path) as handle:
            return frozenset(json.load(handle))
    except (OSError, ValueError) as error:
        raise SystemExit("cannot read catalog names from %s: %s" % (path, error))


# Tools the app has removed (Herdr went 2026-11-28): detached and their inline copies dropped, as a catalog tool
# the catalog no longer has, so the agent stops calling them. Mirrors ElevenLabsToolSync.retiredNames.
RETIRED_NAMES = frozenset(["list_agents", "open_herdr_workspace"])

# Every tool name in VoiceMuxToolCatalog (26, including full-control `tmux`).
CATALOG_NAMES = load_catalog_names()


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """Refuse every redirect so the API key header is never forwarded elsewhere."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def build_opener():
    return urllib.request.build_opener(_NoRedirect)


def redact(text):
    key = os.environ.get("ELEVENLABS_API_KEY", "")
    return str(text).replace(key, "***") if key else str(text)


def api_request(method, path, body=None):
    key = os.environ.get("ELEVENLABS_API_KEY", "")
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(API_BASE + path, data=data, method=method, headers={
        "xi-api-key": key, "Content-Type": "application/json", "Accept": "application/json"})
    try:
        with build_opener().open(request, timeout=30) as response:
            payload = response.read()
    except urllib.error.HTTPError as error:
        detail = redact(error.read().decode(errors="replace")[:500])
        raise SystemExit("ElevenLabs API %s %s failed: HTTP %d %s" % (method, path, error.code, detail))
    except urllib.error.URLError as error:
        raise SystemExit("ElevenLabs API %s %s failed: %s" % (method, path, redact(error.reason)))
    return json.loads(payload) if payload else {}


def is_catalog_client(config):
    return isinstance(config, dict) and config.get("type") == "client" and config.get("name") in CATALOG_NAMES


def is_retired_client(config):
    return (isinstance(config, dict) and config.get("type") == "client" and config.get("name") in RETIRED_NAMES
            and config.get("name") not in CATALOG_NAMES)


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
    tools, cursor, seen = {}, None, set()
    while True:
        query = {"types": "client", "page_size": "100"}
        if cursor:
            query["cursor"] = cursor
        page = api_request("GET", "/v1/convai/tools?" + urllib.parse.urlencode(query))
        for item in page.get("tools", []):
            tools[item["id"]] = item.get("tool_config", {})
        cursor = page.get("next_cursor")
        if not page.get("has_more") or not cursor or cursor in seen:
            return tools
        seen.add(cursor)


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


def plan_sync(agent_id, desired, adopt_existing=False):
    """Returns (report lines, tool writes, agent prompt patch or None, skipped tool names)."""
    agent = api_request("GET", "/v1/convai/agents/%s" % agent_id)
    prompt = agent.get("conversation_config", {}).get("agent", {}).get("prompt", {})
    tool_ids = list(prompt.get("tool_ids") or [])
    inline = list(prompt.get("tools") or [])
    workspace = list_workspace_client_tools()

    attached = {workspace[i]["name"]: i for i in tool_ids if i in workspace and is_catalog_client(workspace[i])}
    inline_catalog = {t["name"]: t for t in inline if is_catalog_client(t) or is_retired_client(t)}
    retired = [(i, workspace[i]["name"]) for i in tool_ids if i in workspace and is_retired_client(workspace[i])]
    by_name = {}
    for tool_id, config in workspace.items():
        if not is_catalog_client(config):
            continue
        if config["name"] in by_name:
            raise SystemExit("two workspace tools are named %s (%s and %s); resolve the duplicate first" % (
                config["name"], by_name[config["name"]], tool_id))
        by_name[config["name"]] = tool_id
    desired_by_name = {t["name"]: t for t in desired}

    lines, writes = [], []  # writes: ("post", name, config) | ("patch", id, config)
    skipped = set()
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
        elif name in by_name and not adopt_existing and not same_tool(config, workspace[by_name[name]]):
            lines.append("! workspace tool %s (%s) exists but isn't attached; rerun with --adopt-existing to overwrite it"
                         % (name, by_name[name]))
            skipped.add(name)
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
    for tool_id, name in retired:
        lines.append("- %s (retired; detach from agent)" % name)
        removed_ids.add(tool_id)
    for name in inline_catalog:
        if name not in desired_by_name:
            lines.append("- %s (drop legacy inline copy)" % name)

    # Legacy inline copies go away only once their workspace replacement is in place.
    remaining_inline = [t for t in inline
                        if not (is_catalog_client(t) or is_retired_client(t)) or t["name"] in skipped]
    inline_changed = len(remaining_inline) != len(inline)
    kept_ids = [i for i in tool_ids if i not in removed_ids]
    ids_changed = bool(removed_ids) or bool(attach)
    patch = None
    if ids_changed or inline_changed:
        patch = {"kept_ids": kept_ids, "attach": attach, "changes_ids": ids_changed,
                 "inline": remaining_inline if inline_changed else None}
    return lines, writes, patch, sorted(skipped)


def apply_plan(agent_id, writes, patch, created=None):
    """Writes the plan. `created` (name -> new tool id) is filled as each POST succeeds, so a caller can
    report what exists if a later step fails."""
    created = {} if created is None else created
    for kind, target, config in writes:
        if kind == "patch":
            api_request("PATCH", "/v1/convai/tools/%s" % target, {"tool_config": config})
        else:
            created[target] = api_request("POST", "/v1/convai/tools", {"tool_config": config})["id"]
    if patch is None:
        return
    ids = patch["kept_ids"] + [created[v] if kind == "new" else v for kind, v in patch["attach"]]
    # Never send `tools` and `tool_ids` together. The ids go first, so the workspace replacements are
    # attached before any legacy inline copy is dropped.
    if patch["changes_ids"]:
        api_request("PATCH", "/v1/convai/agents/%s" % agent_id,
                    {"conversation_config": {"agent": {"prompt": {"tool_ids": ids}}}})
    if patch["inline"] is not None:
        api_request("PATCH", "/v1/convai/agents/%s" % agent_id,
                    {"conversation_config": {"agent": {"prompt": {"tools": patch["inline"]}}}})


def agent_id_arg(value):
    if not AGENT_ID_PATTERN.match(value):
        raise argparse.ArgumentTypeError("agent_id must match [A-Za-z0-9_-]+")
    return value


def main(argv=None):
    parser = argparse.ArgumentParser(description="Sync VoiceMux client tools to an ElevenLabs agent.")
    parser.add_argument("agent_id", type=agent_id_arg)
    parser.add_argument("--full-control", action="store_true", help="include the full-control tmux tool")
    parser.add_argument("--apply", action="store_true", help="write changes (default is a dry run)")
    parser.add_argument("--adopt-existing", action="store_true",
                        help="overwrite and attach unattached workspace tools that already use a catalog name")
    parser.add_argument("--snapshot", help="path to the exported tool JSON")
    args = parser.parse_args(argv)

    if not os.environ.get("ELEVENLABS_API_KEY"):
        print("error: ELEVENLABS_API_KEY is not set in the environment", file=sys.stderr)
        return 2
    path = args.snapshot or (FULL_CONTROL_SNAPSHOT if args.full_control else DEFAULT_SNAPSHOT)
    desired = load_snapshot(path)
    lines, writes, patch, skipped = plan_sync(args.agent_id, desired, args.adopt_existing)
    print("Agent %s, %d catalog tools from %s" % (args.agent_id, len(desired), os.path.basename(path)))
    print("\n".join(lines) if lines else "(no catalog tools)")
    skipped_note = ("Not in sync: skipped %s (unattached workspace tools that differ from the snapshot); "
                    "rerun with --adopt-existing to overwrite and attach them." % ", ".join(skipped)) if skipped else None
    if not writes and patch is None:
        print(skipped_note or "Agent is in sync.")
        return 0
    if not args.apply:
        print("(dry run, pass --apply to write)")
        if skipped_note:
            print(skipped_note)
        return 0
    created = {}
    try:
        apply_plan(args.agent_id, writes, patch, created)
    except BaseException:
        if created:
            print("apply failed part way; these workspace tools were created but may not be attached: %s. "
                  "Rerun with --adopt-existing to attach them without creating duplicates."
                  % ", ".join("%s (%s)" % (name, tool_id) for name, tool_id in sorted(created.items())),
                  file=sys.stderr)
        raise
    print("Applied.")
    if skipped_note:
        print(skipped_note)
    return 0


if __name__ == "__main__":
    sys.exit(main())
