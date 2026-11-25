package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"net/http"
	"net/url"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

var errNotLoggedIn = errors.New("not logged in")

var (
	httpClient = &http.Client{Timeout: 60 * time.Second}
	userAgent  = fmt.Sprintf("HeyGUIGo/0.0.1 (%s %s)", runtime.GOOS, runtime.GOARCH)
)

type httpError struct {
	code int
	path string
}

func (e *httpError) Error() string {
	return T("HEY returned HTTP %d: %s", e.code, e.path)
}

func errorText(err error) string {
	if errors.Is(err, errNotLoggedIn) {
		return T("Not signed in.")
	}
	return err.Error()
}

// heyClient calls the HEY API with an OAuth access token, refreshing it before it expires.
type heyClient struct {
	mu    sync.Mutex
	creds *credentials
}

func (c *heyClient) token() (string, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.creds == nil {
		return "", errNotLoggedIn
	}
	if time.Until(c.creds.ExpiresAt) < 5*time.Minute {
		fresh, err := requestToken(url.Values{
			"grant_type":    {"refresh_token"},
			"refresh_token": {c.creds.RefreshToken},
		})
		if err != nil {
			if errors.Is(err, errNotLoggedIn) {
				deleteCredentials()
				c.creds = nil
			}
			return "", err
		}
		if fresh.RefreshToken == "" {
			fresh.RefreshToken = c.creds.RefreshToken
		}
		c.creds = fresh
		saveCredentials(fresh)
	}
	return c.creds.AccessToken, nil
}

// do sends a request, retrying 429 and 503 with exponential backoff up to attempts times.
func (c *heyClient) do(method, path string, body []byte, attempts int) ([]byte, http.Header, error) {
	for attempt := 0; ; attempt++ {
		token, err := c.token()
		if err != nil {
			return nil, nil, err
		}
		req, err := http.NewRequest(method, heyBaseURL+path, bytes.NewReader(body))
		if err != nil {
			return nil, nil, err
		}
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Accept", "application/json")
		req.Header.Set("User-Agent", userAgent)
		if body != nil {
			req.Header.Set("Content-Type", "application/json")
		}
		resp, err := httpClient.Do(req)
		if err != nil {
			return nil, nil, err
		}
		data, err := io.ReadAll(resp.Body)
		resp.Body.Close()
		if err != nil {
			return nil, nil, err
		}
		switch code := resp.StatusCode; {
		case code == http.StatusUnauthorized:
			return nil, nil, errNotLoggedIn
		case (code == http.StatusTooManyRequests || code == http.StatusServiceUnavailable) && attempt+1 < attempts:
			time.Sleep(time.Second << attempt)
			continue
		case code >= 300:
			return nil, nil, &httpError{code: code, path: path}
		}
		return data, resp.Header, nil
	}
}

func (c *heyClient) get(path string) ([]byte, http.Header, error) {
	return c.do(http.MethodGet, path, nil, 3)
}

// maxPages bounds every paged listing, as the hey CLI does for --all.
const maxPages = 101

// imboxPage returns one page of the Imbox and the cursor of the next, empty at the end.
func (c *heyClient) imboxPage(cursor string) ([]posting, string, error) {
	path := "/imbox.json"
	if cursor != "" {
		path += "?page=" + url.QueryEscape(cursor)
	}
	data, _, err := c.get(path)
	if err != nil {
		return nil, "", err
	}
	return parseBox(data)
}

// parseBox decodes a box. Some responses nest the box under a "box" key.
func parseBox(data []byte) ([]posting, string, error) {
	type box struct {
		Postings []posting `json:"postings"`
		Next     string    `json:"next_history_url"`
	}
	var b struct {
		box
		Box *box `json:"box"`
	}
	if err := json.Unmarshal(data, &b); err != nil {
		return nil, "", err
	}
	if b.Box != nil {
		b.box = *b.Box
	}
	for i := range b.Postings {
		b.Postings[i].TopicID = topicIDOf(b.Postings[i])
	}
	cursor := ""
	if u, err := url.Parse(b.Next); err == nil && b.Next != "" {
		cursor = u.Query().Get("page")
	}
	return b.Postings, cursor, nil
}

// cachedImbox is how the Imbox is kept on disk.
type cachedImbox struct {
	Postings []posting `json:"postings"`
}

func parsePostings(data []byte) ([]posting, error) {
	var c cachedImbox
	err := json.Unmarshal(data, &c)
	return c.Postings, err
}

// topicIDOf reads the thread a posting opens out of its URL: app_url, or app_bundle_url
// for a bundle. It is 0 when neither names a topic.
func topicIDOf(p posting) int64 {
	if id := topicIDIn(p.AppURL); id != 0 {
		return id
	}
	return topicIDIn(p.AppBundleURL)
}

func topicIDIn(appURL string) int64 {
	i := strings.LastIndex(appURL, "/topics/")
	if i < 0 {
		return 0
	}
	s := appURL[i+len("/topics/"):]
	if j := strings.IndexAny(s, "/?#"); j >= 0 {
		s = s[:j]
	}
	id, _ := strconv.ParseInt(s, 10, 64)
	return id
}

// nextPageFromLink returns the page parameter of the rel="next" URL in a Link header.
func nextPageFromLink(header string) string {
	for _, part := range strings.Split(header, ",") {
		part = strings.TrimSpace(part)
		if !strings.Contains(part, `rel="next"`) {
			continue
		}
		start, end := strings.Index(part, "<"), strings.Index(part, ">")
		if start < 0 || end < start {
			continue
		}
		if u, err := url.Parse(part[start+1 : end]); err == nil {
			return u.Query().Get("page")
		}
	}
	return ""
}

// message is the part of GET /messages/{id} the thread view uses.
type message struct {
	Content   string `json:"content"`
	Addressed struct {
		Directly []contact `json:"directly"`
		Copied   []contact `json:"copied"`
	} `json:"addressed"`
}

// thread reads every entry of a thread, oldest first, with each message's body and
// recipients. Reading does not mark the thread as seen.
func (c *heyClient) thread(topicID int64) ([]entry, error) {
	var entries []entry
	cursor := ""
	for page := 0; page < maxPages; page++ {
		path := fmt.Sprintf("/topics/%d/entries", topicID)
		if cursor != "" {
			path += "?page=" + url.QueryEscape(cursor)
		}
		data, header, err := c.get(path)
		if err != nil {
			return nil, err
		}
		var list []entry
		if err := json.Unmarshal(data, &list); err != nil {
			return nil, err
		}
		entries = append(entries, list...)
		cursor = nextPageFromLink(header.Get("Link"))
		if cursor == "" || len(list) == 0 {
			break
		}
	}
	slices.Reverse(entries)

	errs := make([]error, len(entries))
	sem := make(chan struct{}, 4)
	var wg sync.WaitGroup
	for i := range entries {
		wg.Add(1)
		go func(e *entry, errp *error) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			data, _, err := c.get(fmt.Sprintf("/messages/%d", e.ID))
			var he *httpError
			if errors.As(err, &he) && he.code == http.StatusNotFound {
				// An entry can have no message; show what the entry itself carries.
				e.HTML = e.Content
				if e.HTML == "" {
					e.HTML = html.EscapeString(e.Summary)
				}
				return
			}
			var m message
			if err == nil {
				err = json.Unmarshal(data, &m)
			}
			if err != nil {
				*errp = err
				return
			}
			e.HTML = messageHTML(m.Content)
			if len(m.Addressed.Directly) > 0 || len(m.Addressed.Copied) > 0 {
				e.Recipients = &recipients{To: m.Addressed.Directly, Cc: m.Addressed.Copied}
			}
		}(&entries[i], &errs[i])
	}
	wg.Wait()
	if err := errors.Join(errs...); err != nil {
		return nil, err
	}
	for i := range entries {
		entries[i].Content = ""
	}
	return entries, nil
}

func (c *heyClient) search(query string) ([]searchHit, error) {
	data, _, err := c.get("/advanced_search.json?" + url.Values{"q": {query}, "refine[in]": {"imbox"}}.Encode())
	if err != nil {
		return nil, err
	}
	var result struct {
		Matches []searchHit `json:"matches"`
	}
	err = json.Unmarshal(data, &result)
	return result.Matches, err
}

func (c *heyClient) markSeen(postingID int64) error {
	body, _ := json.Marshal(map[string][]int64{"posting_ids": {postingID}})
	_, _, err := c.do(http.MethodPost, "/postings/seen.json", body, 2)
	return err
}

type contact struct {
	Name  string `json:"name"`
	Email string `json:"email_address"`
}

func (c *contact) display() string {
	switch {
	case c == nil:
		return "?"
	case c.Name != "" && c.Email != "":
		return c.Name + " <" + c.Email + ">"
	case c.Name != "":
		return c.Name
	case c.Email != "":
		return c.Email
	}
	return "?"
}

func joinContacts(cs []contact) string {
	parts := make([]string, len(cs))
	for i := range cs {
		parts[i] = cs[i].display()
	}
	return strings.Join(parts, ", ")
}

type posting struct {
	ID           int64    `json:"id"`
	TopicID      int64    `json:"topic_id"`
	Name         string   `json:"name"`
	Summary      string   `json:"summary"`
	Creator      *contact `json:"creator"`
	AltSender    string   `json:"alternative_sender_name"`
	ActiveAt     string   `json:"active_at"`
	Count        int      `json:"visible_entry_count"`
	AppURL       string   `json:"app_url"`
	AppBundleURL string   `json:"app_bundle_url"`
	Seen         *bool    `json:"seen"`
}

type recipients struct {
	To []contact `json:"to"`
	Cc []contact `json:"cc"`
}

type entry struct {
	ID         int64       `json:"id"`
	CreatedAt  string      `json:"created_at"`
	Creator    *contact    `json:"creator"`
	AltSender  string      `json:"alternative_sender_name"`
	Kind       string      `json:"kind"`
	Summary    string      `json:"summary"`
	Recipients *recipients `json:"recipients,omitempty"`
	AppURL     string      `json:"app_url"`
	// Content is what the entries list carries, used only when the entry has no message.
	Content string `json:"content,omitempty"`
	// HTML is the body, with Trix attachments expanded.
	HTML string `json:"html"`
	// rendered is the body converted for display, built off the UI goroutine.
	rendered *renderedBody
}

func (e *entry) sender() string {
	if e.AltSender != "" && (e.Creator == nil || e.AltSender != e.Creator.Name) {
		c := contact{Name: e.AltSender}
		if e.Creator != nil {
			c.Email = e.Creator.Email
		}
		return c.display()
	}
	return e.Creator.display()
}

type searchHit struct {
	PostingID int64 `json:"posting_id"`
	Topic     struct {
		ID        int64  `json:"id"`
		Name      string `json:"name"`
		UpdatedAt string `json:"updated_at"`
		AppURL    string `json:"app_url"`
	} `json:"topic"`
	Entries []struct {
		AltSender string   `json:"alternative_sender_name"`
		Creator   *contact `json:"creator"`
		AppURL    string   `json:"app_url"`
	} `json:"entries"`
}

// row is one line of the list, with display and filter values precomputed.
type row struct {
	topicID    int64
	postingID  int64 // 0 for search results; looked up from the list instead
	subject    string
	summary    string
	sender     string
	date       time.Time
	count      int
	appURL     string
	unread     bool
	searchText string
}

// version changes when the thread gets new entries; used to tell whether a cached thread is current.
func (r row) version() string {
	return fmt.Sprintf("%d-%d", r.date.Unix(), r.count)
}

func newRow(topicID, postingID int64, subject, summary, sender, email string, date time.Time, count int, appURL string, unread bool) row {
	if subject == "" {
		subject = T("(No subject)")
	}
	if count == 0 {
		count = 1
	}
	return row{
		topicID: topicID, postingID: postingID, subject: subject, summary: summary, sender: sender,
		date: date, count: count, appURL: appURL, unread: unread,
		searchText: strings.ToLower(strings.Join([]string{subject, summary, sender, email}, "\n")),
	}
}

// senderAndEmail picks the list's sender name: the alternative sender name, else the
// creator's name, else the creator's email.
func senderAndEmail(alt string, c *contact) (sender, email string) {
	sender = alt
	if c != nil {
		email = c.Email
		if sender == "" {
			sender = c.Name
		}
	}
	if sender == "" {
		sender = email
	}
	return sender, email
}

func rowFromPosting(p posting) (row, bool) {
	if p.TopicID == 0 {
		return row{}, false
	}
	sender, email := senderAndEmail(p.AltSender, p.Creator)
	unread := p.Seen == nil || !*p.Seen
	appURL := p.AppURL
	if topicIDIn(appURL) == 0 {
		appURL = fmt.Sprintf("%s/topics/%d", heyBaseURL, p.TopicID)
	}
	return newRow(p.TopicID, p.ID, p.Name, p.Summary, sender, email, parseTime(p.ActiveAt), p.Count, appURL, unread), true
}

func rowFromHit(h searchHit) row {
	sender, email, appURL := "", "", h.Topic.AppURL
	if appURL == "" {
		appURL = fmt.Sprintf("%s/topics/%d", heyBaseURL, h.Topic.ID)
	}
	if len(h.Entries) > 0 {
		e := h.Entries[0]
		sender, email = senderAndEmail(e.AltSender, e.Creator)
		if e.AppURL != "" {
			appURL = e.AppURL
		}
	}
	return newRow(h.Topic.ID, 0, h.Topic.Name, "", sender, email, parseTime(h.Topic.UpdatedAt), len(h.Entries), appURL, false)
}

func parseTime(s string) time.Time {
	if t, err := time.Parse(time.RFC3339Nano, s); err == nil {
		return t.Local()
	}
	return time.Time{}
}

func shortDate(t time.Time) string {
	if t.IsZero() {
		return ""
	}
	if t.Year() == time.Now().Year() {
		return t.Format("01/02 15:04")
	}
	return t.Format("06/01/02")
}

func longDate(t time.Time) string {
	if t.IsZero() {
		return ""
	}
	return fmt.Sprintf("%s (%s) %s", t.Format("2006/01/02"), T(t.Format("Mon")), t.Format("15:04"))
}
