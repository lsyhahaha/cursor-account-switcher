package main

import (
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
)

func TestProfileIsolation(t *testing.T) {
	root := t.TempDir()
	run := func(values url.Values) error {
		req := httptest.NewRequest("POST", "/", strings.NewReader(values.Encode()))
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		if err := req.ParseForm(); err != nil {
			t.Fatal(err)
		}
		return handle(root, req)
	}
	for _, product := range []string{"cursor", "codex"} {
		args := url.Values{"action": {"add"}, "product": {product}, "email": {"a@example.test"}}
		if err := run(args); err != nil {
			t.Fatal(err)
		}
		if err := run(args); err == nil {
			t.Fatal("duplicate accepted")
		}
	}
	profiles, err := readProfiles(root)
	if err != nil || len(profiles) != 2 || profiles[0].ID == profiles[1].ID {
		t.Fatalf("profiles not isolated: %v", err)
	}
	if err := run(url.Values{"action": {"open"}, "product": {"cursor"}, "id": {"../default"}}); err == nil {
		t.Fatal("accepted invalid profile path")
	}
}
