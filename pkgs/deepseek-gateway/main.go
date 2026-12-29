package main

import (
	"fmt"
	"io"
	"log"
	"mime"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const (
	listenAddr = "127.0.0.1:18765"
	upstream   = "api.deepseek.com"
)

func gateway(key string, transport http.RoundTripper) http.Handler {
	proxy := &httputil.ReverseProxy{
		Transport: transport,
		// Avoid printing upstream errors or client-controlled fields to the journal.
		ErrorLog: log.New(io.Discard, "", 0),
		Rewrite: func(req *httputil.ProxyRequest) {
			req.Out.URL = &url.URL{
				Scheme: "https",
				Host:   upstream,
				Path:   "/anthropic/v1/messages",
			}
			req.Out.Host = upstream
			headers := make(http.Header)
			for _, name := range []string{"Accept", "Anthropic-Beta", "Anthropic-Version", "Content-Type"} {
				for _, value := range req.Out.Header.Values(name) {
					headers.Add(name, value)
				}
			}
			headers.Set("X-Api-Key", key)
			req.Out.Header = headers
			req.Out.Trailer = nil
		},
		ModifyResponse: func(response *http.Response) error {
			if response.StatusCode == http.StatusSwitchingProtocols {
				return fmt.Errorf("unexpected upstream protocol switch")
			}
			if response.StatusCode >= 300 && response.StatusCode < 400 {
				// Return the upstream status without handing a redirect to the client.
				response.Header.Del("Location")
			}
			return nil
		},
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Host != listenAddr || r.URL.IsAbs() || r.Header.Get("Origin") != "" {
			http.Error(w, "Forbidden", http.StatusForbidden)
			return
		}
		if r.URL.EscapedPath() != "/v1/messages" {
			http.NotFound(w, r)
			return
		}
		if r.Method != http.MethodPost {
			w.Header().Set("Allow", http.MethodPost)
			http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
			return
		}
		contentType, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
		if err != nil || contentType != "application/json" {
			http.Error(w, "Expected application/json", http.StatusUnsupportedMediaType)
			return
		}
		proxy.ServeHTTP(w, r)
	})
}

func readCredential(dir string) (string, error) {
	if !filepath.IsAbs(dir) {
		return "", fmt.Errorf("missing systemd credentials directory")
	}
	data, err := os.ReadFile(filepath.Join(dir, "deepseek"))
	if err != nil {
		return "", fmt.Errorf("cannot read the deepseek credential")
	}
	key := strings.TrimSpace(string(data))
	if key == "" || strings.ContainsFunc(key, func(c rune) bool { return c <= ' ' || c > '~' }) {
		return "", fmt.Errorf("invalid deepseek credential")
	}
	return key, nil
}

func main() {
	key, err := readCredential(os.Getenv("CREDENTIALS_DIRECTORY"))
	if err != nil {
		log.Fatal(err)
	}
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.Proxy = nil
	// Keep SSE uncompressed so it can be flushed as events arrive.
	transport.DisableCompression = true
	server := &http.Server{
		Addr:              listenAddr,
		Handler:           gateway(key, transport),
		ReadHeaderTimeout: 5 * time.Second,
		IdleTimeout:       time.Minute,
		ErrorLog:          log.New(io.Discard, "", 0),
	}
	if err := server.ListenAndServe(); err != nil {
		log.Fatal(err)
	}
}
