package main

import (
	"net/http"
	"net/http/httptest"
	"runtime"
	"runtime/pprof"
	"strings"
	"testing"
	"time"
)

func TestSoakPoolRetirement(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) }))
	defer server.Close()
	create := func() *poolRuntime {
		r, err := startPool(t.Context(), []object{{"type": "xray", "protocol": "freedom", "settings": object{}}}, server.URL, false, true)
		if err != nil {
			t.Fatal("start")
		}
		if !r.validate(t.Context(), []string{server.URL}) {
			t.Fatal("validation")
		}
		return r
	}
	// Baselines after initialisation, with no live fixture generation.
	sample := func(iteration int) (int, uint64) {
		server.CloseClientConnections()
		time.Sleep(650 * time.Millisecond)
		runtime.GC()
		var m runtime.MemStats
		runtime.ReadMemStats(&m)
		n := runtime.NumGoroutine()
		t.Logf("cycles=%d goroutines=%d heap=%d", iteration, n, m.HeapAlloc)
		return n, m.HeapAlloc
	}
	var threads int
	var heap uint64
	for i := 1; i <= 110; i++ {
		r := create()
		r.close()
		if i == 10 {
			threads, heap = sample(i)
		}
		if i == 35 || i == 60 || i == 85 || i == 110 {
			n, h := sample(i)
			if n > threads+8 || h > heap+8<<20 {
				var traces strings.Builder
				pprof.Lookup("goroutine").WriteTo(&traces, 1)
				for _, chunk := range strings.Split(traces.String(), "\n\n") {
					if len(chunk) > 0 && !strings.HasPrefix(chunk, "1 ") {
						for _, line := range strings.Split(chunk, "\n") {
							if strings.Contains(line, ".go:") {
								t.Log(strings.Split(line, "+0x")[0])
								break
							}
						}
					}
				}
				t.Fatal("unbounded growth")
			}
		}
	}
}
