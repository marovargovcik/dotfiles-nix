package main

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestGatewayStreamsAndCancels(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "deepseek"), []byte("fixture-upstream-key\n"), 0600); err != nil {
		t.Fatal(err)
	}
	key, err := readCredential(dir)
	if err != nil {
		t.Fatal(err)
	}

	canceled := make(chan struct{})
	mock := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost || r.RequestURI != "/anthropic/v1/messages" || r.Host != upstream {
			t.Errorf("unexpected upstream route: %s %s %s", r.Method, r.Host, r.RequestURI)
		}
		if r.Header.Get("X-Api-Key") != "fixture-upstream-key" || r.Header.Get("Anthropic-Version") != "2023-06-01" {
			t.Error("upstream is missing the credential or Anthropic headers")
		}
		for _, name := range []string{"Authorization", "Forwarded", "X-Forwarded-Host", "X-Original-Url", "Connection", "Anthropic-Beta"} {
			if r.Header.Get(name) != "" {
				t.Errorf("forwarded client header %s", name)
			}
		}
		body, err := io.ReadAll(r.Body)
		if string(body) != `{"stream":true}` || err != nil {
			t.Errorf("upstream did not receive request body: %v", err)
		}

		w.Header().Set("Content-Type", "text/event-stream")
		w.Header().Set("Connection", "X-Hop")
		w.Header().Set("X-Hop", "upstream-only")
		fmt.Fprint(w, "event: message_start\ndata: {}\n\n")
		w.(http.Flusher).Flush()
		<-r.Context().Done()
		close(canceled)
	}))
	defer mock.Close()

	local := testGateway(t, key, mock)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	req := messageRequest(t, ctx, local.URL+"/v1/messages?target=ignored")
	req.Header.Set("X-Api-Key", "fixture-client-key")
	req.Header.Set("Authorization", "Bearer fixture-client-token")
	req.Header.Set("Forwarded", "host=ignored")
	req.Header.Set("X-Forwarded-Host", "ignored")
	req.Header.Set("X-Original-Url", "/ignored")
	req.Header.Set("Connection", "Anthropic-Beta")
	req.Header.Set("Anthropic-Beta", "hop-by-hop")
	req.Header.Set("Anthropic-Version", "2023-06-01")
	response, err := local.Client().Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	if response.StatusCode != 200 || response.Header.Get("X-Hop") != "" || response.Header.Get("X-Api-Key") != "" {
		t.Fatalf("unexpected downstream status or headers: %d", response.StatusCode)
	}
	reader := bufio.NewReader(response.Body)
	for _, want := range []string{"event: message_start\n", "data: {}\n", "\n"} {
		line, err := reader.ReadString('\n')
		if line != want || err != nil {
			t.Fatalf("expected flushed SSE line %q, got %q (%v)", want, line, err)
		}
	}
	cancel()
	select {
	case <-canceled:
	case <-time.After(5 * time.Second):
		t.Fatal("client cancellation did not reach upstream")
	}
}

func TestGatewayRoutesAndStatus(t *testing.T) {
	mock := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path != "/anthropic/v1/messages":
			t.Error("unexpected request reached upstream")
			w.WriteHeader(http.StatusBadRequest)
		case r.Header.Get("Anthropic-Beta") == "test-redirect":
			http.Redirect(w, r, "https://example.invalid/", http.StatusTemporaryRedirect)
		default:
			w.WriteHeader(http.StatusTooManyRequests)
			fmt.Fprint(w, "upstream rate limit")
		}
	}))
	defer mock.Close()
	local := testGateway(t, "fixture-upstream-key", mock)

	for _, test := range []struct {
		path   string
		method string
		status int
	}{
		{"/v1/messages/count_tokens", http.MethodPost, 404},
		{"/v1/%6dessages", http.MethodPost, 404},
		{"/v1/models", http.MethodPost, 404},
		{"/v1/messages", http.MethodGet, 405},
	} {
		req := messageRequest(t, context.Background(), local.URL+test.path)
		req.Method = test.method
		response, err := local.Client().Do(req)
		if err != nil {
			t.Fatal(err)
		}
		response.Body.Close()
		if response.StatusCode != test.status {
			t.Errorf("%s %s: got %d, want %d", test.method, test.path, response.StatusCode, test.status)
		}
	}

	req := messageRequest(t, context.Background(), local.URL+"/v1/messages")
	response, err := local.Client().Do(req)
	if err != nil {
		t.Fatal(err)
	}
	body, err := io.ReadAll(response.Body)
	response.Body.Close()
	if response.StatusCode != 429 || string(body) != "upstream rate limit" || err != nil {
		t.Fatalf("upstream status or body was changed: %d %q (%v)", response.StatusCode, body, err)
	}

	req.Header.Set("Anthropic-Beta", "test-redirect")
	response, err = local.Client().Do(req)
	if err != nil {
		t.Fatal(err)
	}
	response.Body.Close()
	if response.StatusCode != 307 || response.Header.Get("Location") != "" {
		t.Fatal("upstream redirect did not retain status while removing target")
	}
}

func testGateway(t *testing.T, key string, mock *httptest.Server) *httptest.Server {
	t.Helper()
	transport := mock.Client().Transport.(*http.Transport).Clone()
	transport.TLSClientConfig.ServerName = "127.0.0.1"
	transport.DialContext = func(ctx context.Context, network, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, network, mock.Listener.Addr().String())
	}
	local := httptest.NewServer(gateway(key, transport))
	local.Client().Timeout = 5 * time.Second
	t.Cleanup(local.Close)
	t.Cleanup(transport.CloseIdleConnections)
	return local
}

func messageRequest(t *testing.T, ctx context.Context, target string) *http.Request {
	t.Helper()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, target, strings.NewReader(`{"stream":true}`))
	if err != nil {
		t.Fatal(err)
	}
	req.Host = listenAddr
	req.Header.Set("Content-Type", "application/json")
	return req
}
