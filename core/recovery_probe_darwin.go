// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"crypto/tls"
	"net"
	"strings"
	"syscall"
)

// netmon supplies the current physical default. Limit probes to active
// Ethernet/Wi-Fi devices and numeric IPs so neither a TUN route nor the
// in-tunnel DNS path can prove that the underlying network is available.
func physicalInternet(ctx context.Context, iface string) bool {
	device, err := net.InterfaceByName(iface)
	if err != nil || device.Index <= 0 || !strings.HasPrefix(iface, "en") ||
		device.Flags&net.FlagUp == 0 || device.Flags&(net.FlagLoopback|net.FlagPointToPoint) != 0 {
		return false
	}
	addrs, err := device.Addrs()
	if err != nil {
		return false
	}
	v4, v6 := false, false
	for _, addr := range addrs {
		if ip, ok := addr.(*net.IPNet); ok && ip.IP.IsGlobalUnicast() {
			if ip.IP.To4() != nil {
				v4 = true
			} else {
				v6 = true
			}
		}
	}
	if !v4 && !v6 {
		return false
	}
	dialer := net.Dialer{Control: func(network, _ string, raw syscall.RawConn) error {
		level, option := syscall.IPPROTO_IP, syscall.IP_BOUND_IF
		if network == "tcp6" {
			level, option = syscall.IPPROTO_IPV6, syscall.IPV6_BOUND_IF
		}
		var bindErr error
		if err := raw.Control(func(fd uintptr) {
			bindErr = syscall.SetsockoptInt(int(fd), level, option, device.Index)
		}); err != nil {
			return err
		}
		return bindErr // Never retry with an unbound socket.
	}}
	return probePair(ctx, func(ctx context.Context, i int) probeVerdict {
		host := [2]string{"one.one.one.one", "dns.google"}[i]
		address := [2]string{"1.1.1.1", "8.8.8.8"}[i]
		if !v4 {
			address = [2]string{"2606:4700:4700::1111", "2001:4860:4860::8888"}[i]
		}
		raw, err := dialer.DialContext(ctx, "tcp", net.JoinHostPort(address, "443"))
		if err != nil {
			return probeUnknown
		}
		defer raw.Close()
		conn := tls.Client(raw, &tls.Config{ServerName: host, MinVersion: tls.VersionTLS12})
		if conn.HandshakeContext(ctx) != nil || ctx.Err() != nil {
			return probeUnknown
		}
		current, err := net.InterfaceByName(iface)
		if err != nil || current.Index != device.Index || current.Flags&net.FlagUp == 0 {
			return probeUnknown
		}
		return probeHealthy
	}) == probeHealthy
}
