package main

import (
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/HextetSystems/hextet-lg/internal/config"
)

func TestHealthTargets(t *testing.T) {
	for listen, want := range map[string][]string{
		"0.0.0.0:8080":     {"http://127.0.0.1:8080/healthz"},
		"[::]:8080":        {"http://[::1]:8080/healthz", "http://127.0.0.1:8080/healthz"},
		":8080":            {"http://127.0.0.1:8080/healthz"},
		"127.0.0.1:7000":   {"http://127.0.0.1:7000/healthz"},
		"[2001:db8::1]:80": {"http://[2001:db8::1]:80/healthz"},
	} {
		got, err := healthTargets(listen, "/healthz")
		if err != nil || !reflect.DeepEqual(got, want) {
			t.Errorf("%s: got %v, %v; want %v", listen, got, err, want)
		}
	}
	if _, err := healthTargets("8080", "/healthz"); err == nil {
		t.Error("expected an error for a listen address without a port")
	}
}

func TestProbe(t *testing.T) {
	for name, tc := range map[string]struct {
		status int
		body   string
		ok     bool
	}{
		"ok":          {200, "ok\n", true},
		"unavailable": {503, "shutting down\n", false},
		"wrong body":  {200, "hello\n", false},
		"redirect":    {302, "", false},
	} {
		t.Run(name, func(t *testing.T) {
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if tc.status == 302 {
					w.Header().Set("Location", "/elsewhere")
				}
				w.WriteHeader(tc.status)
				_, _ = w.Write([]byte(tc.body))
			}))
			defer srv.Close()
			if err := probe(t.Context(), srv.URL); (err == nil) != tc.ok {
				t.Errorf("probe error = %v, want ok=%v", err, tc.ok)
			}
		})
	}
}

func TestRunHealthcheckConfig(t *testing.T) {
	dir := t.TempDir()
	if err := runHealthcheck([]string{"--config", filepath.Join(dir, "missing.yaml")}); err == nil {
		t.Error("expected an error for a missing configuration")
	}
	cfg := filepath.Join(dir, "c.yaml")
	if err := os.WriteFile(cfg, []byte("server:\n  listen: \"127.0.0.1:1\"\nbackends:\n  - {id: a, name: A, location: L, url: \"http://192.0.2.1:9099\", enabled: true}\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	err := runHealthcheck([]string{"--config", cfg})
	if err == nil || strings.Contains(err.Error(), "configuration") {
		t.Errorf("expected a connection failure for a closed port, got %v", err)
	}
	if err := runHealthcheck([]string{"--config", cfg, "extra"}); err == nil {
		t.Error("expected an error for unexpected arguments")
	}
}

func TestCheckBackends(t *testing.T) {
	up := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/summary" {
			t.Errorf("path = %q, want /summary", r.URL.Path)
		}
		_, _ = w.Write([]byte(`{"neighbors":[]}`))
	}))
	defer up.Close()
	delayed := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		<-r.Context().Done()
	}))
	defer delayed.Close()
	closed := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}))
	closedURL := closed.URL
	closed.Close()

	cfg := config.Config{
		LookingGlass: config.LookingGlass{QueryTimeout: 40 * time.Millisecond, MaxResponseBytes: 1 << 20},
		Backends: []config.Backend{
			{ID: "up-a", URL: up.URL, Enabled: true},
			{ID: "up-b", URL: up.URL, Enabled: true},
			{ID: "down", URL: closedURL, Enabled: true},
			{ID: "timeout", URL: delayed.URL, Enabled: true, QueryTimeout: 30 * time.Millisecond},
			{ID: "disabled", URL: "http://127.0.0.1:1", Enabled: false},
		},
	}
	got := checkBackends(cfg)
	if len(got) != 4 {
		t.Fatalf("got %d enabled backend results, want 4: %+v", len(got), got)
	}
	for _, id := range []string{"up-a", "up-b"} {
		if r := resultFor(t, got, id); !r.Reachable || r.Reason != "" {
			t.Errorf("%s result = %+v, want reachable", id, r)
		}
	}
	if r := resultFor(t, got, "down"); r.Reachable || r.Reason != "connection refused" {
		t.Errorf("down result = %+v, want connection refused", r)
	}
	if r := resultFor(t, got, "timeout"); r.Reachable || r.Reason != "timeout" {
		t.Errorf("timeout result = %+v, want timeout", r)
	}
}

func TestBackendFailureReasonDNSFailure(t *testing.T) {
	err := &url.Error{Op: "Get", URL: "http://backend.invalid/summary", Err: &net.DNSError{Err: "no such host", Name: "backend.invalid"}}
	if got := backendFailureReason(err); got != "DNS failure" {
		t.Errorf("reason = %q, want DNS failure", got)
	}
}

func TestSafeBackendURLRedactsSecrets(t *testing.T) {
	got := safeBackendURL("https://user:password@example.test:9443/api?token=secret#private")
	if want := "https://example.test:9443/api"; got != want {
		t.Errorf("safeBackendURL() = %q, want %q", got, want)
	}
}

func TestBackendHealthcheckJSONAndExitSemantics(t *testing.T) {
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusServiceUnavailable)
	}))
	defer backend.Close()
	app := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("ok\n"))
	}))
	defer app.Close()
	_, port, err := net.SplitHostPort(strings.TrimPrefix(app.URL, "http://"))
	if err != nil {
		t.Fatal(err)
	}
	cfg := config.Config{
		Server:       config.Server{Listen: net.JoinHostPort("127.0.0.1", port)},
		LookingGlass: config.LookingGlass{QueryTimeout: time.Second, MaxResponseBytes: 1 << 20},
		Backends:     []config.Backend{{ID: "local", URL: backend.URL, Enabled: true}},
	}
	var output strings.Builder
	if err := runBackendHealthcheck(cfg, false, &output); err != nil {
		t.Fatalf("healthy application should exit successfully when backend is down: %v", err)
	}
	var report healthReport
	if err := json.Unmarshal([]byte(output.String()), &report); err != nil {
		t.Fatalf("invalid JSON output %q: %v", output.String(), err)
	}
	if !report.ApplicationHealthy || len(report.Backends) != 1 || report.Backends[0].Reachable || report.Backends[0].Reason != "backend HTTP 503" {
		t.Errorf("report = %+v", report)
	}
}

func TestPlainHealthcheckIgnoresBackendState(t *testing.T) {
	app := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { _, _ = w.Write([]byte("ok\n")) }))
	defer app.Close()
	_, port, err := net.SplitHostPort(strings.TrimPrefix(app.URL, "http://"))
	if err != nil {
		t.Fatal(err)
	}
	cfg := filepath.Join(t.TempDir(), "config.yaml")
	contents := fmt.Sprintf("server:\n  listen: %q\nbackends:\n  - {id: a, name: A, location: L, url: \"http://127.0.0.1:1\", enabled: true}\n", net.JoinHostPort("127.0.0.1", port))
	if err := os.WriteFile(cfg, []byte(contents), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := runHealthcheck([]string{"--config", cfg}); err != nil {
		t.Fatalf("plain healthcheck should ignore backend failure: %v", err)
	}
}

func resultFor(t *testing.T, results []backendHealth, id string) backendHealth {
	t.Helper()
	for _, result := range results {
		if result.ID == id {
			return result
		}
	}
	t.Fatalf("no result for backend %q", id)
	return backendHealth{}
}
