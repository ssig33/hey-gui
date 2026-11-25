package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const (
	heyBaseURL = "https://app.hey.com"
	// oauthClientID is the public OAuth client of the hey CLI. It has no client secret;
	// PKCE takes the secret's place.
	oauthClientID = "khMWSVDVSq78oyKA3KtxmYRv"
)

// credentials are the OAuth tokens, saved next to config.json.
type credentials struct {
	AccessToken  string    `json:"access_token"`
	RefreshToken string    `json:"refresh_token"`
	ExpiresAt    time.Time `json:"expires_at"`
}

func credentialsPath() string { return filepath.Join(filepath.Dir(configPath()), "credentials.json") }

func loadCredentials() *credentials {
	var c credentials
	data, err := os.ReadFile(credentialsPath())
	if err != nil || json.Unmarshal(data, &c) != nil || c.AccessToken == "" {
		return nil
	}
	return &c
}

func saveCredentials(c *credentials) {
	p := credentialsPath()
	_ = os.MkdirAll(filepath.Dir(p), 0o755)
	data, _ := json.MarshalIndent(c, "", "  ")
	_ = os.WriteFile(p, data, 0o600)
}

func deleteCredentials() {
	_ = os.Remove(credentialsPath())
}

// installID identifies this installation to HEY. It is generated once and kept across sign-outs.
func installID() string {
	p := filepath.Join(filepath.Dir(configPath()), "install_id")
	if data, err := os.ReadFile(p); err == nil {
		if id := strings.TrimSpace(string(data)); id != "" {
			return id
		}
	}
	id := newUUID()
	_ = os.MkdirAll(filepath.Dir(p), 0o755)
	_ = os.WriteFile(p, []byte(id+"\n"), 0o644)
	return id
}

// newUUID returns a random version-4 UUID in lowercase.
func newUUID() string {
	b := make([]byte, 16)
	_, _ = rand.Read(b)
	b[6] = b[6]&0x0f | 0x40
	b[8] = b[8]&0x3f | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:16])
}

func randomString(n int) string {
	b := make([]byte, n)
	_, _ = rand.Read(b)
	return base64.RawURLEncoding.EncodeToString(b)
}

// requestToken posts a grant to the token endpoint. A dead grant is errNotLoggedIn.
func requestToken(form url.Values) (*credentials, error) {
	form.Set("client_id", oauthClientID)
	form.Set("install_id", installID())
	req, err := http.NewRequest(http.MethodPost, heyBaseURL+"/oauth/tokens", strings.NewReader(form.Encode()))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.Header.Set("Accept", "application/json")
	req.Header.Set("User-Agent", userAgent)
	resp, err := httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, err
	}
	var body struct {
		AccessToken  string `json:"access_token"`
		RefreshToken string `json:"refresh_token"`
		ExpiresIn    int64  `json:"expires_in"`
		Error        string `json:"error"`
	}
	_ = json.Unmarshal(data, &body)
	switch {
	case resp.StatusCode == http.StatusOK && body.AccessToken != "":
		return &credentials{
			AccessToken:  body.AccessToken,
			RefreshToken: body.RefreshToken,
			ExpiresAt:    time.Now().Add(time.Duration(body.ExpiresIn) * time.Second),
		}, nil
	case resp.StatusCode >= 400 && resp.StatusCode < 500 && body.Error == "invalid_grant":
		return nil, errNotLoggedIn
	}
	return nil, &httpError{code: resp.StatusCode, path: "/oauth/tokens"}
}

// signIn runs the OAuth authorization code flow with PKCE: it opens HEY's authorization
// page in the browser and waits for the redirect to a loopback listener.
func signIn(ctx context.Context) (*credentials, error) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	redirect := fmt.Sprintf("http://127.0.0.1:%d/callback", ln.Addr().(*net.TCPAddr).Port)
	verifier := randomString(32)
	sum := sha256.Sum256([]byte(verifier))
	state := randomString(16)
	authURL := heyBaseURL + "/oauth/authorizations/new?" + url.Values{
		"client_id":             {oauthClientID},
		"grant_type":            {"authorization_code"},
		"redirect_uri":          {redirect},
		"state":                 {state},
		"code_challenge":        {base64.RawURLEncoding.EncodeToString(sum[:])},
		"code_challenge_method": {"S256"},
		"install_id":            {installID()},
	}.Encode()

	type result struct {
		code string
		err  error
	}
	results := make(chan result, 1)
	srv := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/callback" {
			http.NotFound(w, r)
			return
		}
		q := r.URL.Query()
		var res result
		switch {
		case q.Get("error") != "":
			res.err = errors.New(T("Sign-in failed: %s", q.Get("error")))
		case q.Get("state") != state || q.Get("code") == "":
			res.err = errors.New(T("Sign-in failed: %s", "invalid callback"))
		default:
			res.code = q.Get("code")
		}
		message := T("Signed in to HEY. You can close this tab.")
		if res.err != nil {
			message = res.err.Error()
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		fmt.Fprintf(w, "<!doctype html><html><head><meta charset=\"utf-8\"><title>HEY Imbox</title></head>"+
			"<body style=\"font-family: sans-serif; text-align: center; margin-top: 4em\"><p>%s</p></body></html>", html.EscapeString(message))
		select {
		case results <- res:
		default:
		}
	})}
	go func() { _ = srv.Serve(ln) }()
	defer func() {
		shutdown, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		_ = srv.Shutdown(shutdown)
	}()

	openURL(authURL)
	var res result
	select {
	case res = <-results:
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	if res.err != nil {
		return nil, res.err
	}
	return requestToken(url.Values{
		"grant_type":    {"authorization_code"},
		"code":          {res.code},
		"redirect_uri":  {redirect},
		"code_verifier": {verifier},
	})
}
