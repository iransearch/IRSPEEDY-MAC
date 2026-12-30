"""Use our 204 measurement inside a disposable copy of the pinned selector."""
import hashlib
from pathlib import Path
import sys


def adapt(root):
    group = root / "protocol/group"
    source = group / "autoselector.go"
    original = source.read_bytes()
    # throneproj/sing-box 7d5e7e22a5df. Recheck the transport and call sites
    # on updates. The dialer here is the exact member under evaluation.
    if hashlib.sha256(original).hexdigest() != "8bd2ac056d48fe6fc61454fa24b47f7f4b00ce8449c11d64a5d775d71b0810ee":
        raise ValueError("Review updated Throne selector before packaging")
    anchor = "\t_, err := timeRequest(ctx, &client, link)"
    hook = """\t// IRSPEEDY 2026-12-31. Preserve the member transport and TLS verification.
\tif link == probeURL {
\t\treturn measureRoutes(ctx, &client, []string{link, backupURL}, true)
\t}
"""
    body = original.decode()
    implementation = Path(__file__).with_name("latency.go").read_text()
    if body.count(anchor) != 1 or implementation.count("package main\n") != 1:
        raise ValueError("Unexpected probe source")
    with (group / "irspeedy_latency.go").open("x") as output:
        output.write(implementation.replace("package main\n", "package group\n"))
    source.write_text(body.replace(anchor, hook + anchor))


if __name__ == "__main__":
    adapt(Path(sys.argv[1]))
