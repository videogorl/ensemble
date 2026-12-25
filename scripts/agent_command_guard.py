#!/usr/bin/env python3
"""Claude Code PreToolUse hook: block shell commands that break Ensemble's build and simulator rules.

Reads the hook JSON on stdin. Exit 2 with a message blocks the command and tells the agent the fix.
"""

import json
import re
import shlex
import sys

INFO_FLAGS = {
    "-list", "-showBuildSettings", "-showdestinations", "-showsdks", "-showTestPlans",
    "-version", "-help", "-usage", "-license",
}
DEVICE_MCP_ACTIONS = {"launch", "openurl", "terminate", "io", "ui", "location", "status_bar", "push"}
WRAPPERS = {"time", "exec", "command", "nohup", "env", "caffeinate"}


def commands(text):
    """Yield the argument list of each simple command in a shell string."""
    separators = r"&&|\|\||[;|&\n()`]|\$\("
    tokens = re.compile(r"""'[^']*'|"(?:\\.|[^"\\])*"|\\.|""" + separators)
    parts = []
    start = 0
    for match in tokens.finditer(text):
        token = match.group()
        if re.fullmatch(separators, token):
            parts.append(text[start:match.start()])
            start = match.end()
        elif token.startswith('"') and re.search(r"\$\(|`", token):
            yield from commands(token[1:-1])
    parts.append(text[start:])
    for part in parts:
        try:
            words = shlex.split(part, comments=True)
        except ValueError:
            words = part.split()
        while words and (words[0] in WRAPPERS or re.match(r"^\w+=", words[0])):
            words = words[1:]
        if words:
            yield words


def polls_background_output(command):
    loop = re.search(r"\b(while|until)\b.*?\bdo\b.*?\bdone\b", command, re.DOTALL)
    return bool(loop and re.search(r"\bsleep\b", loop.group()) and re.search(r"/tasks/[\w-]+\.output", loop.group()))


def problem(command):
    if polls_background_output(command):
        return ("Don't poll a background task's output file. The task notifies you when it exits: do other work or end "
                "your turn (in T3, call t3_background_wait once with its task ID first).")
    for words in commands(command):
        name = words[0].rsplit("/", 1)[-1]
        args = words[1:]
        if name == "xcrun" and args and args[0] == "xcodebuild":
            name, args = "xcodebuild", args[1:]
        if name == "xcodebuild" and not INFO_FLAGS.intersection(args):
            return ("Run builds as `python3 scripts/build_serial.py <xcodebuild arguments>` so every "
                    "session shares one build lock. Don't wrap it in lockf.")
        if any(word.endswith("build_serial.py") for word in words) and "-project" in words:
            return "Build with `-workspace Ensemble.xcworkspace`, never `-project Ensemble.xcodeproj`."
        if name == "xcrun" and args[:1] == ["simctl"]:
            if "booted" in args and args[1:2] != ["list"]:
                return ("Target simulators by exact UDID, never `booted`: several simulators may be running. "
                        "Run `xcrun simctl list devices` for the UDID.")
            if args[1:3] == ["shutdown", "all"]:
                return "Never `simctl shutdown all`; shut down only the simulators you booted, by UDID."
            if args[1:2] and args[1] in DEVICE_MCP_ACTIONS:
                return (f"Drive simulators through Device MCP, not `simctl {args[1]}`: launch_app, open_url, "
                        "terminate_app, take_screenshot, set_location, set_status_bar. simctl stays fine for "
                        "boot, install, list, addmedia and keychain.")
    return None


def main():
    payload = json.load(sys.stdin)
    reason = problem(payload.get("tool_input", {}).get("command", ""))
    if reason:
        print(reason, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
