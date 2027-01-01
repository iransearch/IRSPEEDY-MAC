#!/usr/bin/env python3
"""Deterministic source map. Edges point from a consumer to its dependency."""

import argparse
import ast
import fnmatch
import hashlib
import json
import posixpath
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = Path("docs/codegraph")
SCOPES = ("lib", "test", "native", "core", "ci", "tools", ".github/workflows")
SKIP = {".git", ".dart_tool", "__pycache__", "build", "dist", "vendor", "windows", "generated"}
LISTED = {".dart", ".swift", ".go", ".m", ".h", ".sh", ".py", ".yml", ".yaml", ".plist", ".mod", ".sum"}
DECLARATIONS = {
    ".dart": [
        r"^\s*(?:(?:abstract|base|final|sealed|interface) )*(class|mixin|enum|typedef|extension)\s+(\w+)",
        r"^(?:  )?(?:(?:static|external) )*(?!return |throw |await |new |const |final )"
        r"\w+(?:<[\w?<>.,(){} ]+>)?\??\s+(?:(get|set)\s+(\w+)|()(\w+)\s*\()",
    ],
    ".swift": [r"^\s*(?:(?:private|fileprivate|final|public|override|static|internal|open|class) )*"
               r"(func|class|protocol|enum|struct|extension|actor)\s+(\w+)", r"^(let|var)\s+(\w+)"],
    ".go": [r"^(func|type|var|const) (?:\([^)]+\) )?(\w+)"],
    ".m": [r"^(?:static )?(?:const )?\w+\s+\**()(\w+)\("],
    ".sh": [r"^()(\w+)\(\)\s*\{"],
}
CHANNEL = re.compile(r"""\b(?:Flutter)?MethodChannel\s*\(\s*(?:name:\s*)?["']([^"']+)["']""")
REFERENCE = re.compile(r"(?<![\w/.-])(?:[\w.-]+/)*[\w.*-]+\.(?:dart|sh|py|go(?:\.in)?|m|h|swift|plist|ya?ml)\b")


def sources(root):
    paths = [root / "pubspec.yaml"]
    for folder in SCOPES:
        base = root / folder
        if base.is_symlink():
            continue
        paths.extend(p for p in base.rglob("*") if p.suffix in LISTED or p.name.endswith(".go.in"))
    for path in sorted(paths):
        name = path.relative_to(root)
        if path.is_file() and not path.is_symlink() and SKIP.isdisjoint(name.parts):
            yield name.as_posix(), path.read_bytes()


def declarations(name, text):
    ext = ".go" if name.endswith(".go.in") else Path(name).suffix
    if ext == ".py":
        for node in ast.walk(ast.parse(text, filename=name)):
            if isinstance(node, (ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)):
                yield node.lineno, "class" if isinstance(node, ast.ClassDef) else "function", node.name
        return
    for line, raw in enumerate(text.splitlines(), 1):
        for pattern in DECLARATIONS.get(ext, []):
            found = re.match(pattern, raw)
            if found:
                kind, symbol = [s for s in found.groups() if s is not None]
                if symbol not in {"if", "while", "for", "switch", "catch"}:
                    yield line, kind or "function", symbol
                break


def imports(name, text):
    ext = ".go" if name.endswith(".go.in") else Path(name).suffix
    if ext == ".py":
        for node in ast.walk(ast.parse(text, filename=name)):
            if isinstance(node, ast.Import):
                for alias in node.names:
                    yield node.lineno, "import", alias.name
            elif isinstance(node, ast.ImportFrom) and node.module:
                yield node.lineno, "import", node.module
        return
    block = False
    for line, raw in enumerate(text.splitlines(), 1):
        item = raw.strip()
        if ext == ".dart":
            m = re.match(r"""(import|export|part)\s+["'](.+?)["']""", item)
            if m:
                yield line, m[1], m[2]
        elif ext == ".swift":
            m = re.match(r"(?:@\w+ )?import (\w+)", item)
            if m:
                yield line, "import", m[1]
        elif ext == ".m":
            m = re.match(r'#(?:import|include)\s+[<"]([^>"]+)', item)
            if m:
                yield line, "import", m[1]
        elif ext == ".go":
            if item == "import (":
                block = True
            elif item == ")":
                block = False
            elif block or item.startswith("import "):
                m = re.search(r'"([^"]+)"', item)
                if m and not item.startswith("//"):
                    yield line, "import", m[1]


def resolve(name, target, files, package):
    if name.endswith(".dart"):
        prefix = f"package:{package}/"
        if target.startswith(prefix):
            return "lib/" + target[len(prefix):]
        if ":" not in target:
            return posixpath.normpath(posixpath.join(posixpath.dirname(name), target))
    if name.endswith(".m") and target.endswith(".h"):
        path = posixpath.normpath(posixpath.join(posixpath.dirname(name), target))
        if path in files:
            return path
    if name.endswith(".py"):
        path = posixpath.join(posixpath.dirname(name), target.replace(".", "/") + ".py")
        if path in files:
            return path
    return None


def wiring(name, text, files, channels, go_functions):
    """Match literal references only. Build and IPC links have separate edge kinds."""
    if name.endswith(".dart"):
        for channel in CHANNEL.finditer(text):
            for target in channels.get(channel[1], []):
                yield text.count("\n", 0, channel.start()) + 1, "channel", target
    for number, line in enumerate(text.splitlines(), 1):
        if line.strip().startswith(("#", "//")):
            continue
        if name.endswith((".sh", ".yml", ".yaml")):
            line = line.replace('$here/"*', '$here/*').replace("$here/", posixpath.dirname(name) + "/")
            line = line.replace("native/$name.plist", "native/com.irspeedy.client.mac.tunnel.plist")
            for reference in REFERENCE.findall(line):
                for path in files:
                    if fnmatch.fnmatchcase(path, reference):
                        yield number, "build", path
            if re.search(r"\bflutter (?:build macos|test)\b", line):
                yield number, "build", "pubspec.yaml"
                if "build macos" in line:
                    yield number, "build", "lib/main.dart"
                else:
                    for case in files:
                        if case.startswith("test/") and case.endswith("_test.dart"):
                            yield number, "test", case
            m = re.search(r"unittest discover -s (\w+)", line)
            if m:
                for case in files:
                    if fnmatch.fnmatchcase(case, m[1] + "/test*.py"):
                        yield number, "test", case
        if name == "native/Daemon.swift" and re.search(r"\bIRSProxy(Acquire|Active|Restore)\(", line):
            yield number, "call", "core/proxy.m"
        if name == "core/proxy.m" and "IRSProxyOwner" in line:
            yield number, "call", "native/ProxyOwner.m"
        if name.endswith(".swift"):
            for kind in ("TrafficHistory", "TrafficDrawer", "FloatingHost"):
                target = "native/FloatingPanel.swift" if kind == "FloatingHost" else f"native/{kind}.swift"
                if target in files and name != target and re.search(r"\b" + kind + r"\(", line):
                    yield number, "call", target
            if re.search(r'run\(withEntrypoint: "(?:trafficMain|floatingMain)"\)', line) and "lib/main.dart" in files:
                yield number, "entrypoint", "lib/main.dart"
            for symbol, target in (("TunnelService", "native/TunnelService.swift"),
                                   ("MacInstallation", "native/UpdateKit.swift")):
                if target in files and re.search(r"\b" + symbol + r"\.", line):
                    yield number, "call", target
            if re.search(r"\b(?:TunnelPeer|peerRequirement|tunnelLabel)\b", line):
                yield number, "peer", "native/Peer.swift"
            if "NSXPCConnection(" in line and "tunnelLabel" in text:
                yield number, "xpc", "native/Daemon.swift"
            if "SMAppService.daemon(" in line and "tunnelLabel" in line:
                yield number, "service", "native/com.irspeedy.client.mac.tunnel.plist"
        if name.endswith((".go", ".go.in")):
            for function in re.findall(r"(?<![.\w])(\w+)\(", line):
                sibling = go_functions.get((posixpath.dirname(name), function))
                if sibling:
                    yield number, "call", sibling
        if name.endswith((".swift", ".dart", ".sh")) and re.search(r"""\bThroneCore["']""", line):
            yield number, "executable", "core/main.go"
        if name.endswith((".dart", ".sh")) and re.search(r"""\bProxyLease["']""", line):
            yield number, "executable", "core/proxy.m"


def generate(root):
    data = dict(sources(root))
    files = {path: raw.decode("utf-8") for path, raw in data.items()}
    package = re.search(r"^name:\s*(\w+)", files.get("pubspec.yaml", ""), re.M)
    channels, go_functions = {}, {}
    for name, text in files.items():
        if name.endswith(".swift"):
            for channel in CHANNEL.finditer(text):
                channels.setdefault(channel[1], []).append(name)
        if name.endswith((".go", ".go.in")):
            for function in re.findall(r"^func (\w+)\(", text, re.M):
                go_functions[posixpath.dirname(name), function] = name
    nodes, edges, external = [], set(), set()
    for name, text in files.items():
        symbols = [{"line": n, "kind": kind, "name": label}
                   for n, kind, label in sorted(declarations(name, text))]
        nodes.append({"path": name, "sha256": hashlib.sha256(data[name]).hexdigest(), "symbols": symbols})
        for line, kind, target in imports(name, text):
            linked = resolve(name, target, files, package[1] if package else "")
            if linked is None:
                external.add((name, line, kind, target))
            elif linked in files:
                edges.add((name, line, kind, linked))
            else:
                raise ValueError(f"{name}:{line} references missing source {linked}")
        for line, kind, target in wiring(name, text, files, channels, go_functions):
            if name != target and target in files:
                edges.add((name, line, kind, target))

    def records(items):
        return [{"from": name, "line": line, "kind": kind, "to": target}
                for name, line, kind, target in sorted(items)]

    return {"schema": 1, "files": nodes, "edges": records(edges), "external": records(external)}


def impact(graph, path):
    if path not in {f["path"] for f in graph["files"]}:
        raise ValueError(f"Unknown source file {path}")
    reached = {path}
    while True:
        consumers = {edge["from"] for edge in graph["edges"] if edge["to"] in reached}
        if consumers <= reached:
            return sorted(reached - {path})
        reached.update(consumers)


def diagram(graph):
    runtime = ("lib/", "core/", "native/")
    links = sorted({(edge["from"], edge["to"], edge["kind"]) for edge in graph["edges"]
                    if edge["from"].startswith(runtime) and edge["kind"] not in {"build", "test"}
                    and not edge["from"].endswith((".sh", "_test.go", "_test.go.in"))})
    if not links:
        return []
    paths = sorted({path for src, dst, _ in links for path in (src, dst)})
    ids = {path: f"node{index}" for index, path in enumerate(paths)}
    nodes = [f'  {key}["{Path(path).name}"]' for path, key in ids.items()]
    arrows = [f"  {ids[src]} -->|{label}| {ids[dst]}" for src, dst, label in links]
    return ["## Application dependencies", "", "```mermaid", "flowchart TD", *nodes, *arrows, "```", ""]


def overview(graph):
    lines = ["# IRSPEEDY for Mac source map", "",
             "Generated by `python3 tools/graph.py`. Each row links to the source line that uses a dependency.",
             "The manifest lists SHA-256 hashes, declarations and external imports. Static matching covers "
             "literal imports, build paths and known IPC entry points. It can miss dynamic references.", "",
             "Run `python3 tools/graph.py --impact lib/account.dart` to list direct and indirect consumers.", "",
             *diagram(graph), "## Source references", "",
             "| Consumer | Relationship | Dependency |", "| --- | --- | --- |"]
    for edge in graph["edges"]:
        src, dst, n = edge["from"], edge["to"], edge["line"]
        lines.append(f"| [{src}#{n}](../../{src}#L{n}) | {edge['kind']} | [{dst}](../../{dst}) |")
    lines.extend(["", "## Indexed files", "", "| Source | Declarations |", "| --- | ---: |"])
    for node in graph["files"]:
        path = node["path"]
        lines.append(f"| [{path}](../../{path}) | {len(node['symbols'])} |")
    return "\n".join(lines) + "\n"


def write(root, graph, check=False):
    versions = {"manifest.json": json.dumps(graph, indent=2, ensure_ascii=False) + "\n",
                "overview.md": overview(graph)}
    stale = []
    for name, expected in versions.items():
        destination = root / OUT / name
        if check:
            if not destination.is_file() or destination.read_bytes() != expected.encode():
                stale.append(name)
        else:
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(expected.encode())
    if stale:
        raise ValueError(f"Stale code graph ({', '.join(stale)}). Run python3 tools/graph.py")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true", help="Fail if the checked-in graph is stale")
    mode.add_argument("--impact", metavar="PATH", help="List transitive consumers of a source file")
    args = parser.parse_args()
    graph = generate(ROOT)
    if args.impact:
        for path in impact(graph, args.impact):
            print(path)
    else:
        write(ROOT, graph, args.check)
        print(f"{len(graph['files'])} files and {len(graph['edges'])} local references")


if __name__ == "__main__":
    try:
        main()
    except ValueError as exc:
        sys.exit(str(exc))
