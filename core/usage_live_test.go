package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os/exec"
	"strings"
	"testing"
	"time"

	"ThroneCore/internal/boxmain"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing/service"
)

// The source and destination of every transfer are loopback on a fresh macOS runner.
// Read counters through the same Throne router tracker used by the desktop.
func TestLocalUsageMeasurement(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		io.Copy(io.Discard, r.Body)
		http.StripPrefix("/", http.FileServer(http.Dir("shield"))).ServeHTTP(w, r)
	}))
	defer srv.Close()
	var ports reservations
	port, err := ports.allocate()
	if err != nil {
		t.Fatal(err)
	}
	cfg := object{"log": object{"disabled": true}, "inbounds": []object{{"type": "mixed", "tag": "local", "listen": loopback, "listen_port": port}},
		"outbounds": []object{{"type": "direct", "tag": "direct"}}, "route": object{"find_process": true, "final": "direct"}}
	data, err := json.Marshal(cfg)
	if err != nil {
		t.Fatal(err)
	}
	ports.release()
	m := new(meter)
	engine, cancel, err := boxmain.Create(data, func(ctx context.Context) {
		service.FromContext[adapter.Router](ctx).AppendTracker(m)
	})
	if err != nil {
		t.Fatal(err)
	}
	defer engine.CloseWithTimeout(cancel, 2*time.Second, func(...any) {}, false)
	host := fmt.Sprintf("%s:%d", loopback, port)
	proxy := "http://" + host
	python := "import http.client,sys; c=http.client.HTTPConnection('127.0.0.1',int(sys.argv[1]));c.request('GET',sys.argv[2]); assert c.getresponse().read()"
	for _, args := range [][]string{
		{"curl", "-q", "--noproxy", "", "--proxy", proxy, "-fsS", srv.URL + "/geosite-category-ads-all.srs"},
		{"python3", "-c", python, fmt.Sprint(port), srv.URL + "/geosite-malware.srs"},
		{"/usr/bin/ruby", "-rnet/http", "-e", "u=URI(ARGV[1]); w=Net::HTTP::Proxy('127.0.0.1',ARGV[0].to_i).new(u.host,u.port); w.get(u.path)", fmt.Sprint(port), srv.URL + "/geosite-phishing.srs"},
		{"perl", "-MIO::Socket::INET", "-e", `$s=IO::Socket::INET->new(PeerAddr=>$ARGV[0]) or die;print $s "GET $ARGV[1] HTTP/1.0\r\nHost: $ARGV[2]\r\n\r\n";while(<$s>){}`, host, srv.URL + "/geosite-google@ads.srs", strings.TrimPrefix(srv.URL, "http://")},
	} {
		ctx, stop := context.WithTimeout(t.Context(), 8*time.Second)
		err := exec.CommandContext(ctx, args[0], args[1:]...).Run()
		stop()
		if err != nil {
			t.Errorf("%s transfer: %v", args[0], err)
		}
	}
	frame := m.usage.frame()
	if len(frame) > 2000 || frame == "APPS {}" || m.report(0) != "STATS 0 0 0 0" {
		t.Fatal("counters")
	}
	t.Log("RUNNER_USAGE", strings.TrimPrefix(frame, "APPS "))
}
