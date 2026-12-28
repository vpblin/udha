import json
import subprocess
import sys
import tempfile
from pathlib import Path

script = Path("Udha.AIDesktop/Sessions/AttentionAgent.swift").read_text().split('#"""')[1].split('"""#')[0]
with tempfile.TemporaryDirectory() as folder:
    box = Path(folder)
    for enabled in (False, True):
        if enabled:
            (box/"project.enabled").touch()
        calls = [{"id":1,"method":"initialize"},{"id":2,"method":"tools/list"}]
        stdin = "".join(json.dumps(call)+"\n" for call in calls)
        output = subprocess.check_output([sys.executable, "-c", script,folder], input=stdin,text=True)
        hello, tools = [json.loads(line)["result"] for line in output.splitlines()]
        names = {tool["name"] for tool in tools["tools"]}
        if enabled:
            props = {t["name"]: t["inputSchema"]["properties"] for t in tools["tools"]}
            assert {"offset","expand","topic"} <= props["project_context"].keys()
            for name in ("project_live","project_search"):
                assert {"offset","expand"} <= props[name].keys()
            assert {"files","checks","blockers","next"} <= props["project_checkpoint"].keys()
        assert ("project_context" in hello["instructions"]) == enabled
        assert {name for name in names if name.startswith("project_")} == (
            {"project_context","project_checkpoint","project_suggest","project_live","project_search"} if enabled else set())
print("MCP discovery checks passed")
