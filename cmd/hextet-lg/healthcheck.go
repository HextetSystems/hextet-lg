package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"time"

	"github.com/HextetSystems/hextet-lg/internal/config"
)

// runHealthcheck implements `hextet-lg healthcheck [--config path] [--ready]`,
// the container health check. The image has no shell or wget, so the binary
// probes its own public listener over loopback: /healthz by default (liveness,
// the same check as before) or /readyz with --ready. It exits 0 only on HTTP
// 200 with the body "ok".
func runHealthcheck(args []string) error {
	fs := flag.NewFlagSet("healthcheck", flag.ContinueOnError)
	configPath := fs.String("config", "/etc/hextet-lg/config.yaml", "path to YAML configuration")
	ready := fs.Bool("ready", false, "probe /readyz instead of /healthz")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if fs.NArg() != 0 {
		return fmt.Errorf("unexpected arguments: %v", fs.Args())
	}
	cfg, err := config.Load(*configPath)
	if err != nil {
		return err
	}
	path := "/healthz"
	if *ready {
		path = "/readyz"
	}
	targets, err := healthTargets(cfg.Server.Listen, path)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2500*time.Millisecond)
	defer cancel()
	var errs []error
	for _, t := range targets {
		if err := probe(ctx, t); err != nil {
			errs = append(errs, err)
			continue
		}
		return nil
	}
	return errors.Join(errs...)
}

// healthTargets returns loopback URLs to try, in order, for a listen address.
// A specific address is probed as is. A wildcard or empty host is probed on
// the loopback of its family; "::" also falls back to 127.0.0.1 because a
// container without IPv6 binds the wildcard on IPv4 only.
func healthTargets(listen, path string) ([]string, error) {
	host, port, err := net.SplitHostPort(listen)
	if err != nil {
		return nil, fmt.Errorf("parse listen address: %w", err)
	}
	hosts := []string{host}
	if ip := net.ParseIP(host); host == "" || (ip != nil && ip.IsUnspecified()) {
		hosts = []string{"127.0.0.1"}
		if ip != nil && ip.To4() == nil {
			hosts = []string{"::1", "127.0.0.1"}
		}
	}
	out := make([]string, len(hosts))
	for i, h := range hosts {
		out[i] = "http://" + net.JoinHostPort(h, port) + path
	}
	return out, nil
}

func probe(ctx context.Context, target string) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
	if err != nil {
		return err
	}
	// Never follow redirects, and ignore proxy variables: this is a local probe.
	client := &http.Client{
		Transport:     &http.Transport{Proxy: nil},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 16))
	if err != nil {
		return err
	}
	if resp.StatusCode != http.StatusOK || string(body) != "ok\n" {
		return fmt.Errorf("unhealthy: HTTP %d", resp.StatusCode)
	}
	return nil
}

func exitHealthcheck(args []string) {
	if err := runHealthcheck(args); err != nil {
		fmt.Fprintf(os.Stderr, "healthcheck failed: %v\n", err)
		os.Exit(1)
	}
}
