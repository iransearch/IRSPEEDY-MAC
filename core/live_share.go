// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"strconv"
	"strings"
	"sync"
	"time"

	"ThroneCore/internal/boxmain"
	"github.com/sagernet/sing-box/adapter"
	proxyhttp "github.com/sagernet/sing-box/transport/http"
	"github.com/sagernet/sing/common/auth"
	"github.com/sagernet/sing/common/control"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"github.com/sagernet/sing/protocol/socks"
)

// Only the monitor owns this controller. Starting or stopping a listener
// does not modify the active TUN, system proxy, server pools or rules.
type shareController struct {
	engine  *boxmain.Box
	current *liveShare
}

func (s *shareController) response(ok bool) string {
	return fmt.Sprintf(`SHARE {"enabled":%t,"ok":%t}`, s.current != nil, ok)
}

func (s *shareController) control(line string) string {
	s.stop()
	if line == "UNSHARE" {
		return s.response(true)
	}
	var config sharing
	decoder := json.NewDecoder(strings.NewReader(strings.TrimPrefix(line, "SHARE ")))
	decoder.DisallowUnknownFields()
	if !strings.HasPrefix(line, "SHARE ") || decoder.Decode(&config) != nil || decoder.Decode(new(any)) != io.EOF {
		return s.response(false)
	}
	return s.response(s.start(config) == nil)
}

func (s *shareController) start(config sharing) error {
	if config.Port < 1024 || config.Port > 65535 || config.User != "irspeedy" || !sharePassword.MatchString(config.Password) {
		return failed
	}
	lease, err := lookupLAN(config.Address, false)
	if err != nil || s.current != nil || s.engine == nil {
		return failed
	}
	ctx, cancel := context.WithCancel(s.engine.Context())
	// Both address binding and IP_BOUND_IF must succeed. Never fall back to
	// a wildcard or another interface, even across a network transition.
	listen := net.ListenConfig{Control: control.BindToInterface(nil, lease.name, lease.index)}
	listener, err := listen.Listen(ctx, "tcp4", net.JoinHostPort(config.Address, strconv.Itoa(config.Port)))
	if err != nil {
		cancel()
		return failed
	}
	users := auth.NewAuthenticator([]auth.User{{Username: config.User, Password: config.Password}})
	server := proxyhttp.NewServer(proxyhttp.ServerOptions{
		Authenticator: users, Logger: s.engine.LogFactory().NewLogger("share"),
		HTTP1: true, UDP: false,
	})
	live := &liveShare{ctx: ctx, cancel: cancel, listener: listener, lease: lease,
		users: users, server: server, router: s.engine.Router(), clients: make(map[*sharedConn]struct{})}
	s.current = live
	go live.accept()
	return nil
}

func (s *shareController) live() bool {
	l := s.current
	return l == nil || l.ctx.Err() == nil && l.lease.live(false)
}

func (s *shareController) stop() {
	l := s.current
	if l == nil {
		return
	}
	s.current = nil
	l.cancel()
	_ = l.listener.Close()
	// Close all existing connections, including unauthenticated handshakes,
	// before acknowledgement. No accepted socket can join after cancel().
	l.mu.Lock()
	for c := range l.clients {
		_ = c.Conn.Close()
		delete(l.clients, c)
	}
	l.mu.Unlock()
}

type liveShare struct {
	ctx      context.Context
	cancel   context.CancelFunc
	listener net.Listener
	lease    lanLease
	users    *auth.Authenticator
	server   *proxyhttp.Server
	router   adapter.Router
	mu       sync.Mutex
	clients  map[*sharedConn]struct{}
}

type sharedConn struct {
	net.Conn
	owner *liveShare
}

func (c *sharedConn) Close() error {
	c.owner.mu.Lock()
	delete(c.owner.clients, c)
	c.owner.mu.Unlock()
	return c.Conn.Close()
}

func (l *liveShare) accept() {
	defer l.cancel()
	for {
		raw, err := l.listener.Accept()
		if err != nil {
			return
		}
		source := M.SocksaddrFromNet(raw.RemoteAddr()).Unwrap()
		if !l.lease.client(source.Addr) {
			_ = raw.Close()
			continue
		}
		c := &sharedConn{raw, l}
		l.mu.Lock()
		allow := len(l.clients) < 64 && l.ctx.Err() == nil
		if allow {
			l.clients[c] = struct{}{}
		}
		l.mu.Unlock()
		if !allow {
			_ = raw.Close()
			continue
		}
		go l.handle(c, source)
	}
}

// SOCKS5 must never create a second, unauthenticated UDP listener. Limit
// sharing to TCP destinations exactly as for HTTP CONNECT.
type rejectDatagram struct{}

func (rejectDatagram) ListenPacket(net.ListenConfig, context.Context, string, string) (net.PacketConn, error) {
	return nil, failed
}

func (l *liveShare) handle(conn *sharedConn, source M.Socksaddr) {
	if conn.SetDeadline(time.Now().Add(12*time.Second)) != nil {
		_ = conn.Close()
		return
	}
	reader := proxyhttp.NewReader(conn)
	first, err := reader.Peek(1)
	if err != nil {
		_ = conn.Close()
		return
	}
	route := func(ctx context.Context, c net.Conn, meta adapter.InboundContext, closeHandler N.CloseHandlerFunc) {
		user, ok := auth.UserFromContext[string](ctx)
		if !ok || user != "irspeedy" || l.ctx.Err() != nil || !l.lease.client(source.Addr) || conn.SetDeadline(time.Time{}) != nil {
			_ = c.Close()
			if closeHandler != nil {
				closeHandler(failed)
			}
			return
		}
		// Never trust a client-supplied forwarding header as the client IP.
		meta.Source = source
		meta.User = user
		meta.Inbound = "lan"
		meta.InboundType = "mixed"
		l.router.RouteConnectionEx(ctx, c, meta, closeHandler)
	}
	denyPacket := func(_ context.Context, c N.PacketConn, _ adapter.InboundContext, closeHandler N.CloseHandlerFunc) {
		_ = c.Close()
		if closeHandler != nil {
			closeHandler(failed)
		}
	}
	handler := adapter.NewUpstreamHandler(adapter.InboundContext{Source: source}, route, denyPacket)
	if first[0] == 5 {
		// Do not print upstream errors: authentication failures may contain
		// sensitive input. The router owns the socket on success.
		if socks.HandleConnectionEx(l.ctx, conn, reader.Reader, l.users, handler, rejectDatagram{}, 0, source, nil) != nil {
			_ = conn.Close()
		}
		return
	}
	l.server.ServeConnection(l.ctx, conn, reader, handler, source, nil)
}
