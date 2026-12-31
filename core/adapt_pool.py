"""Install IRSPEEDY hooks in a disposable copy of the pinned Throne selector."""
import hashlib
from pathlib import Path
import sys


def pinned(path, digest):
    # throneproj/sing-box 7d5e7e22a5df. Recheck all call sites on updates.
    original = path.read_bytes()
    if hashlib.sha256(original).hexdigest() != digest:
        raise ValueError(f"Review updated Throne {path.name} before packaging")
    return original.decode()


def edit(body, old, new, count=1):
    if body.count(old) != count:
        raise ValueError(f"Unexpected Throne hook: {old!r}")
    return body.replace(old, new)


def adapt(root):
    group = root / "protocol/group"
    source = group / "autoselector.go"
    passive = group / "autoselector_passive.go"
    stall = group / "autoselector_stall.go"
    body = pinned(source, "8bd2ac056d48fe6fc61454fa24b47f7f4b00ce8449c11d64a5d775d71b0810ee")
    flows = pinned(passive, "60e1f0f72c80bc815b5732cc155eb4b6f97963718571f2c71e1930083bfc62fa")
    checks = pinned(stall, "74983fe7e9a519974e323d8f3d82cd26b4a0330b88b64880f4583d6add48e413")

    anchor = "\t_, err := timeRequest(ctx, &client, link)"
    hook = """\t// IRSPEEDY 2026-12-31. Preserve the member transport and TLS verification.
\tif link == probeURL {
\t\treturn measureRoutes(ctx, &client, []string{link, backupURL}, true)
\t}
"""
    body = edit(body, anchor, hook + anchor)
    anchor = "func RegisterAutoSelector(registry *outbound.Registry) {"
    body = edit(body, anchor, anchor + '\n\toutbound.Register[struct{}](registry, "irspeedy-main", newMainBridge)')
    anchor = "type AutoSelector struct {"
    body = edit(body, anchor, anchor + "\n\tevidence poolEvidence")
    anchor = "func (s *AutoSelector) initializeMembers() error {"
    body = edit(body, anchor, anchor + """
	if s.Tag() == "pool" {
		s.evidence.slots = make(chan struct{}, 4)
	}""")
    # shutdown can win the race with a canceled initial round. Do not
    # register the ticker after shutdown has removed its callback.
    anchor = "\ts.pauseCallback = pause.RegisterTicker(s.pause, ticker, s.interval, nil)"
    body = edit(body, anchor, """	if s.ctx.Err() != nil {
		s.access.Unlock()
		return
	}
""" + anchor)
    # Keep upstream ranking intact. Signal a generation change on watch,
    # priority and batch successes, as well as local network loss/change.
    body = edit(body, "health.clearCooldown()", "s.mainProbePassed(health, now)", 3)
    body = edit(body, "s.suspended = true", "s.suspended = true\n\ts.evidence.generation.Add(1)")
    anchor = "if s.started && s.observeNetworkLocked(index, environment) {"
    body = edit(body, anchor, anchor + """
		if s.Tag() == "pool" {
			s.invalidateMainLocked(now)
		}""")
    # Share recovery capacity with normal selector tests. An interrupted
    # attempt must never arrive in the health ring as a failed probe.
    anchor = "func (s *AutoSelector) probe(detour adapter.Outbound) (time.Duration, error) {"
    body = edit(body, anchor, anchor + """
	release, ok := s.AcquireMainPoolProbe(s.ctx)
	if !ok {
		return rttFailed, context.Canceled
	}
	defer release()""")
    body = edit(body, "\n\tvalue, err := s.probe(detour)", """
	value, err := s.probe(detour)
	if err == context.Canceled {
		return
	}""", 2)
    anchor = "\t\t\ts.probesInFlight--\n\t\t\ts.access.Unlock()"
    body = edit(body, anchor, anchor + """
			if err == context.Canceled {
				return
			}""")
    # Use verified origins for the selector's existing stall checks too.
    # An HTTP-to-HTTPS redirect would otherwise end the load before any data.
    checks = edit(checks, '"http://', '"https://', 2)
    checks = edit(checks, "\tstalled := s.stallTest(detour)", """
	release, ok := s.AcquireMainPoolProbe(s.ctx)
	if !ok {
		s.access.Lock()
		s.stallChecking = false
		s.access.Unlock()
		return
	}
	stalled := s.stallTest(detour)
	release()""")
    # Retain Throne's first-byte and per-site scoring. Count continuing
    # replies separately and reject stale negative outcomes from old flows.
    flows = edit(flows, "func (f *passiveFlow) read(int64) {", """func (f *passiveFlow) read(n int64) {
	if n <= 0 {
		return
	}
	f.selector.ObserveMainReply()""")
    flows = edit(flows, "firstByte time.Duration, failed bool) {",
                 "firstByte time.Duration, failed bool, opened ...time.Time) {")
    flows = edit(flows, "if !failed {\n\t\thealth.passive.noteAnswered", """if failed && len(opened) > 0 && opened[0].Before(health.networkAt) {
		return
	}
	if !failed {
		health.passive.noteAnswered""")
    flows = edit(flows, "f.selector.notePassive(f.tag, f.site, 0, true)",
                 "f.selector.notePassive(f.tag, f.site, 0, true, f.openedAt)", 2)

    implementation = Path(__file__).with_name("latency.go").read_text()
    with (group / "irspeedy_latency.go").open("x") as output:
        output.write(edit(implementation, "package main\n", "package group\n"))
    for name in ("bridge", "selector_patch", "selector_patch_test"):
        with (group / f"irspeedy_{name}.go").open("x") as output:
            output.write(Path(__file__).with_name(f"{name}.go.in").read_text())
    source.write_text(body)
    passive.write_text(flows)
    stall.write_text(checks)


def adapt_gateway(root):
    # throneproj/sing 2c474626c5c6. Only the disposable macOS source copy.
    source = root / "common/control/gateway_bsd.go"
    pinned(source, "97172a866c0287622038ec89c49e19aa6e8e6f19d923107f36ed903f7be4a847")
    source.write_text(Path(__file__).with_name("gateway_darwin.go.in").read_text())


if __name__ == "__main__":
    adapt(Path(sys.argv[1]))
    adapt_gateway(Path(sys.argv[2]))
