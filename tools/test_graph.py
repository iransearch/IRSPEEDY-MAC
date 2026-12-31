import tempfile
import unittest
from pathlib import Path

import graph


class GraphTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        self.put("pubspec.yaml", "name: example\n")
        self.put("lib/main.dart", "import 'api.dart';\nvoid main() {\n  request();\n}\n")
        self.put("lib/api.dart", "import 'dart:io';\nvoid request() {}\n")
        self.put("test/main_test.dart", "import 'package:example/main.dart';\n")

    def put(self, name, data):
        file = self.root / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(data)

    def test_import_line_symbols_and_transitive_impact(self):
        model = graph.generate(self.root)
        self.assertIn({"from": "lib/main.dart", "line": 1, "kind": "import", "to": "lib/api.dart"},
                      model["edges"])
        main = next(f for f in model["files"] if f["path"] == "lib/main.dart")
        self.assertEqual(main["symbols"], [{"line": 2, "kind": "function", "name": "main"}])
        self.assertEqual(graph.impact(model, "lib/api.dart"), ["lib/main.dart", "test/main_test.dart"])
        self.assertEqual(model["external"][0]["to"], "dart:io")

    def test_bridges_helpers_and_build_inputs(self):
        self.put("lib/api.dart", "const channel = MethodChannel('example');")
        self.put("native/MainFlutterWindow.swift",
                 'import Cocoa\nlet ipc = FlutterMethodChannel(name: "example",\n'
                 ' binaryMessenger: controller.engine.binaryMessenger)\nvar session: TunnelPeer?\n')
        self.put("native/Peer.swift", "protocol TunnelPeer {}")
        self.put("core/main.go", 'package main\nimport (\n "net"\n)\nfunc main(){ start() }')
        self.put("core/profiles.go", "package main\nfunc start() {}")
        self.put("core/proxy.m", "#import <Foundation/Foundation.h>\nint main(void) {}")
        self.put("core/build.sh", 'cp "$here/"*.go "$here/proxy.m" .')
        model = graph.generate(self.root)
        edges = {(link["kind"], link["to"], link["line"]) for link in model["edges"]}
        self.assertIn(("channel", "native/MainFlutterWindow.swift", 1), edges)
        self.assertIn(("peer", "native/Peer.swift", 4), edges)
        self.assertIn(("call", "core/profiles.go", 5), edges)
        self.assertIn(("build", "core/main.go", 1), edges)
        self.assertIn(("build", "core/proxy.m", 1), edges)
        self.assertIn("net", {ext["to"] for ext in model["external"]})

    def test_selector_templates_are_hashed_as_go_sources(self):
        self.put("core/bridge.go.in", 'package group\nimport "context"\nfunc install() {}')
        self.put("core/build.sh", 'cp "$here/"*.go.in .')
        model = graph.generate(self.root)
        self.assertIn("core/build.sh", graph.impact(model, "core/bridge.go.in"))
        node = next(f for f in model["files"] if f["path"] == "core/bridge.go.in")
        self.assertEqual(node["symbols"][0]["name"], "install")
        self.assertIn("context", {ext["to"] for ext in model["external"]})

    def test_window_installation_and_background_service(self):
        self.put("native/MainFlutterWindow.swift", "MacInstallation.prepare()\nTunnelService.prepare()\n")
        self.put("native/UpdateKit.swift", "enum MacInstallation {}")
        self.put("native/TunnelService.swift", "enum TunnelService {}")
        self.put("ci/test_tunnel_service.swift", "TunnelService.prepare()")
        model = graph.generate(self.root)
        self.assertEqual(graph.impact(model, "native/UpdateKit.swift"), ["native/MainFlutterWindow.swift"])
        self.assertEqual(graph.impact(model, "native/TunnelService.swift"),
                         ["ci/test_tunnel_service.swift", "native/MainFlutterWindow.swift"])

    def test_stale_content_and_generated_exclusions(self):
        original = graph.generate(self.root)
        graph.write(self.root, original)
        for file in ("windows/src/main.dart", ".git/config.py", "lib/build/output.dart", "macos/App.swift"):
            self.put(file, "ignored")
        graph.write(self.root, graph.generate(self.root), check=True)
        self.put("lib/api.dart", "import 'dart:io';\nvoid request() { /* changed */ }\n")
        with self.assertRaisesRegex(ValueError, "Stale"):
            graph.write(self.root, graph.generate(self.root), check=True)
        graph.write(self.root, original, check=True)

    def test_broken_local_import_and_unknown_path(self):
        with self.assertRaisesRegex(ValueError, "Unknown"):
            graph.impact(graph.generate(self.root), "windows/App.cs")
        self.put("lib/main.dart", "import 'missing.dart';")
        with self.assertRaisesRegex(ValueError, "lib/main.dart:1"):
            graph.generate(self.root)


if __name__ == "__main__":
    unittest.main()
