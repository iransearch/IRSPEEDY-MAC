// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"bufio"
	"context"
	"encoding/base64"
	"fmt"
	"net"
	"net/http"
	"net/netip"
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/log"
	proxyhttp "github.com/sagernet/sing-box/transport/http"
	"github.com/sagernet/sing/common/auth"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"github.com/sagernet/sing/protocol/socks"
	"github.com/sagernet/sing/protocol/socks/socks5"
)

func TestShareCommandsAndDisconnect(t *testing.T) {
	var control shareController
	for _, line := range []string{
		`SHARE {"user":"irspeedy","password":"testing-password","address":"0.0.0.0","port":10888}`,
		`SHARE {"user":"irspeedy","password":"testing-password","address":"127.0.0.1","port":10888}`,
		`SHARE {"user":"irspeedy","password":"testing-password","address":"192.168.3.2","port":10888,"unknown":true}`,
		`SHARE {"user":"irspeedy","password":"short","address":"192.168.3.2","port":10888}`,
		`SHARE {}{}`,
	} {
		if got := control.control(line); got != `SHARE {"enabled":false,"ok":false}` {
			t.Fatal("opened unsafe listener")
		}
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	session := &liveShare{ctx: ctx, cancel: cancel, listener: listener, clients: make(map[*sharedConn]struct{})}
	control.current = session
	client, server := net.Pipe()
	defer client.Close()
	defer server.Close()
	session.clients[&sharedConn{server, session}] = struct{}{}
	if control.control("UNSHARE") != `SHARE {"enabled":false,"ok":true}` || ctx.Err() == nil || len(session.clients) != 0 {
		t.Fatal("listener survived shutdown")
	}
	_ = client.SetDeadline(time.Now().Add(time.Second))
	if _, err := client.Read(make([]byte, 1)); err == nil {
		t.Fatal("active connection was not closed")
	}
}

type shareSpy struct {
	adapter.Router
	calls chan adapter.InboundContext
}

func (r *shareSpy) RouteConnectionEx(_ context.Context, conn net.Conn, meta adapter.InboundContext, _ N.CloseHandlerFunc) {
	r.calls <- meta
	_ = conn.Close()
}

func TestShareHTTPAuthentication(t *testing.T) {
	users := auth.NewAuthenticator([]auth.User{{Username: "irspeedy", Password: "local-test-only-user"}})
	spy := &shareSpy{calls: make(chan adapter.InboundContext, 2)}
	session := &liveShare{
		users: users, router: spy, ctx: t.Context(),
		server: proxyhttp.NewServer(proxyhttp.ServerOptions{Authenticator: users, Logger: log.NewNOPFactory().NewLogger("share-test"), HTTP1: true}),
		lease:  lanLease{addr: netip.MustParseAddr("192.168.8.1"), subnet: netip.MustParsePrefix("192.168.8.0/24")},
	}
	source := M.Socksaddr{Addr: netip.MustParseAddr("192.168.8.9"), Port: 42000}
	for _, tc := range []struct {
		password string
		status   int
	}{{"wrong", 407}, {"local-test-only-user", 200}} {
		client, server := net.Pipe()
		defer client.Close()
		defer server.Close()
		_ = client.SetDeadline(time.Now().Add(4 * time.Second))
		go session.handle(&sharedConn{server, session}, source)
		basic := base64.StdEncoding.EncodeToString([]byte("irspeedy:" + tc.password))
		if _, err := fmt.Fprintf(client, "CONNECT example.org:443 HTTP/1.1\r\nHost: example.org:443\r\nProxy-Authorization: Basic %s\r\nX-Forwarded-For: 1.1.1.1\r\n\r\n", basic); err != nil {
			t.Fatal(err)
		}
		reply, err := http.ReadResponse(bufio.NewReader(client), &http.Request{Method: http.MethodConnect})
		if err != nil || reply.StatusCode != tc.status {
			t.Fatal("unexpected proxy authentication result")
		}
		// CONNECT returns 200 just before the handoff. Keep the successful
		// socket open until the router has received it.
		if tc.status == 407 {
			_ = client.Close()
			if len(spy.calls) > 0 {
				t.Fatal("bad credentials reached router")
			}
		}
	}
	select {
	case route := <-spy.calls:
		if route.User != "irspeedy" || route.Source != source || route.Inbound != "lan" {
			t.Fatal("untrusted client information reached router")
		}
	case <-time.After(3 * time.Second):
		t.Fatal("valid proxy connection missing")
	}
	client, server := net.Pipe()
	defer client.Close()
	defer server.Close()
	_ = client.SetDeadline(time.Now().Add(4 * time.Second))
	go session.handle(&sharedConn{server, session}, source)
	if _, err := socks.ClientHandshake5(client, socks5.CommandUDPAssociate, M.Socksaddr{}, "irspeedy", "local-test-only-user"); err == nil {
		t.Fatal("unexpected SOCKS UDP listener")
	}
}
