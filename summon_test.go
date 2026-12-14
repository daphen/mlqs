package main

import (
	"encoding/json"
	"net"
	"sort"
	"testing"
	"time"

	"mlqs/internal/config"
)

type ipcClient struct {
	conn   net.Conn
	events chan map[string]any
}

func dialDaemon(t *testing.T, d *daemon) *ipcClient {
	t.Helper()
	client, server := net.Pipe()
	go d.serve(server)
	c := &ipcClient{conn: client, events: make(chan map[string]any, 64)}
	go func() {
		dec := json.NewDecoder(client)
		for {
			var e map[string]any
			if dec.Decode(&e) != nil {
				close(c.events)
				return
			}
			c.events <- e
		}
	}()
	t.Cleanup(func() { client.Close() })
	return c
}

func (c *ipcClient) send(t *testing.T, cmd command) {
	t.Helper()
	if err := json.NewEncoder(c.conn).Encode(cmd); err != nil {
		t.Fatal(err)
	}
}

func (c *ipcClient) await(t *testing.T, typ string) map[string]any {
	t.Helper()
	timeout := time.After(3 * time.Second)
	for {
		select {
		case e, ok := <-c.events:
			if !ok {
				t.Fatalf("connection closed waiting for %s", typ)
			}
			if e["type"] == typ {
				return e
			}
		case <-timeout:
			t.Fatalf("no %s", typ)
		}
	}
}

func (c *ipcClient) summon(t *testing.T, ui bool) int {
	t.Helper()
	c.send(t, command{Type: "summonui", UI: ui})
	return int(c.await(t, "summonack")["clients"].(float64))
}

func TestSummonCountsOnlyUIWindows(t *testing.T) {
	d := &daemon{cfg: &config.Config{}, conns: map[net.Conn]struct{}{}}

	// running UI: requests folders on connect, like every UI does
	running := dialDaemon(t, d)
	running.send(t, command{Type: "folders", Account: "work"})
	running.await(t, "toast")

	// launcher probes (ensure-ping, an open summon probe) are not windows
	ping := dialDaemon(t, d)
	ping.send(t, command{Type: "ping"})
	ping.await(t, "pong")
	if n := dialDaemon(t, d).summon(t, false); n != 1 {
		t.Fatalf("launcher summon counted %d windows, want 1", n)
	}
	running.await(t, "summon")

	// a second manual launch finds the running UI, summons it, and should quit
	if n := dialDaemon(t, d).summon(t, true); n != 1 {
		t.Fatalf("duplicate UI saw %d windows, want 1", n)
	}
	running.await(t, "summon")
}

func TestStartingUIIgnoresProbesAndClosedWindows(t *testing.T) {
	d := &daemon{cfg: &config.Config{}, conns: map[net.Conn]struct{}{}}
	gone := dialDaemon(t, d)
	gone.send(t, command{Type: "folders", Account: "work"})
	gone.await(t, "toast")
	gone.conn.Close()
	waitConns(t, d, 0)

	// mlqs-client polls summonui while its cold-started UI connects
	probe := dialDaemon(t, d)
	probe.send(t, command{Type: "ping"})
	probe.await(t, "pong")
	ui := dialDaemon(t, d)
	if n := ui.summon(t, true); n != 0 {
		t.Fatalf("cold UI saw %d windows beside probes, want 0", n)
	}
	// a zero-account UI never requests folders, yet the launcher must see it
	if n := dialDaemon(t, d).summon(t, false); n != 1 {
		t.Fatalf("launcher saw %d windows after UI start, want 1", n)
	}
}

func TestSimultaneousUIStartsKeepExactlyOne(t *testing.T) {
	for i := 0; i < 20; i++ {
		d := &daemon{cfg: &config.Config{}, conns: map[net.Conn]struct{}{}}
		a, b := dialDaemon(t, d), dialDaemon(t, d)
		a.await(t, "rules")
		b.await(t, "rules")
		got := make(chan int, 2)
		for _, c := range []*ipcClient{a, b} {
			go func(c *ipcClient) {
				json.NewEncoder(c.conn).Encode(command{Type: "summonui", UI: true})
			}(c)
		}
		for _, c := range []*ipcClient{a, b} {
			got <- int(c.await(t, "summonack")["clients"].(float64))
		}
		acks := []int{<-got, <-got}
		sort.Ints(acks)
		if acks[0] != 0 || acks[1] != 1 {
			t.Fatalf("simultaneous starts acked %v, want exactly one survivor [0 1]", acks)
		}
	}
}

func waitConns(t *testing.T, d *daemon, want int) {
	t.Helper()
	for i := 0; i < 100; i++ {
		d.mu.Lock()
		n, uis := len(d.conns), len(d.uis)
		d.mu.Unlock()
		if n == want && uis <= want {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("daemon did not drop closed connections")
}
