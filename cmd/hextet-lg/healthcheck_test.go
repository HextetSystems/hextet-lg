package main

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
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
