package main

import (
	"context"
	"encoding/json"
	"errors"
	"os/exec"
	"runtime"
	"slices"
	"sort"
	"strings"
	"time"
)

type authState int

const (
	authChecking authState = iota
	authLoggedIn
	authLoggedOut
	authSigningIn
	authError
)

// model holds the app state. It is only touched on the UI goroutine; background
// work hands results back through post.
type model struct {
	post   func(func())
	cfg    *config
	client *heyClient

	auth         authState
	authErr      string
	cancelSignIn context.CancelFunc
	loading      bool
	reloading    bool
	loadErr      string
	generation   int

	rows          []row
	serverResults []row
	hasServer     bool
	searching     bool
	searchSeq     int
	query         string
	unread        map[int64]bool
	postingIDs    map[int64]int64
	visible       []row
	selected      int64

	// threads holds loaded threads, tagged with the list version they were fetched for.
	threads    map[int64]threadSnapshot
	threadErrs map[int64]string
	inFlight   map[int64]bool
	// versions of each thread in the list: change when a thread gets new entries.
	versions map[int64]string
	// shown is the thread whose body the thread pane shows. It follows the selection
	// once the selection settles, so holding j doesn't lay out every thread.
	shown int64

	prefetchQueue   []int64
	prefetchRunning int
}

type threadSnapshot struct {
	version string
	entries []entry
}

const prefetchLimit = 3

func newModel(cfg *config, post func(func())) *model {
	return &model{cfg: cfg, post: post, unread: map[int64]bool{}, postingIDs: map[int64]int64{},
		threads: map[int64]threadSnapshot{}, threadErrs: map[int64]string{}, inFlight: map[int64]bool{},
		versions: map[int64]string{}}
}

// reload fetches the Imbox again. Until it finishes, marking threads as seen is refused.
func (m *model) reload() {
	m.generation++
	gen := m.generation
	m.reloading = true
	if len(m.rows) == 0 {
		m.auth = authChecking
	}
	m.loadErr = ""
	m.threadErrs = map[int64]string{}
	m.prefetchQueue = nil
	showCached := len(m.rows) == 0
	go func() {
		var cached []posting
		if showCached {
			// Show the list from the last launch while checking login and fetching the latest one.
			if data := loadCachedImbox(); data != nil {
				if postings, err := parsePostings(data); err == nil && len(postings) > 0 {
					cached = postings
					m.post(func() {
						if gen == m.generation && len(m.rows) == 0 {
							m.auth = authLoggedIn
							m.setRows(postings)
						}
					})
				}
			}
		}
		creds := loadCredentials()
		m.post(func() {
			if gen != m.generation {
				return
			}
			if creds == nil {
				m.client = nil
				m.auth = authLoggedOut
				m.reloading = false
				return
			}
			if m.client == nil {
				m.client = &heyClient{creds: creds}
			}
			m.auth = authLoggedIn
			m.loading = len(m.rows) == 0
			if m.selected != 0 {
				m.selectionChanged()
			}
			go m.loadImbox(m.client, gen, cached)
		})
	}()
}

// signIn opens HEY's sign-in page in the browser and reloads once it redirects back.
func (m *model) signIn() {
	if m.auth == authSigningIn {
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	m.cancelSignIn = cancel
	m.auth = authSigningIn
	m.authErr = ""
	go func() {
		creds, err := signIn(ctx)
		if err == nil {
			saveCredentials(creds)
		}
		m.post(func() {
			cancel()
			m.cancelSignIn = nil
			switch {
			case errors.Is(err, context.Canceled):
				m.auth = authLoggedOut
			case err != nil:
				m.auth = authError
				m.authErr = errorText(err)
			default:
				m.client = &heyClient{creds: creds}
				m.reload()
			}
		})
	}()
}

func (m *model) cancelSigningIn() {
	if m.cancelSignIn != nil {
		m.cancelSignIn()
	}
}

// failed records an error from the API. One that says the sign-in is gone asks to sign in again.
func (m *model) failed(err error) {
	if errors.Is(err, errNotLoggedIn) {
		m.client = nil
		m.auth = authLoggedOut
		return
	}
	m.loadErr = errorText(err)
}

// loadImbox reads the Imbox a page at a time. It shows the list once 100 postings have
// arrived, keeping cached postings older than those until the rest arrives.
func (m *model) loadImbox(client *heyClient, gen int, cached []posting) {
	var all []posting
	shown := false
	cursor := ""
	for page := 0; page < maxPages; page++ {
		postings, next, err := client.imboxPage(cursor)
		if err != nil {
			m.post(func() {
				if gen != m.generation {
					return
				}
				m.loading = false
				m.reloading = false
				m.failed(err)
			})
			return
		}
		all = append(all, postings...)
		if next == "" || len(postings) == 0 {
			break
		}
		cursor = next
		if !shown && len(all) >= 100 {
			shown = true
			m.showFirst(gen, slices.Clone(all), cached)
		}
	}
	data, _ := json.Marshal(cachedImbox{Postings: all})
	m.post(func() {
		if gen != m.generation {
			return
		}
		m.loading = false
		m.reloading = false
		m.setRows(all)
		m.prefetchList()
		keep := map[int64]bool{}
		for _, r := range m.rows {
			keep[r.topicID] = true
		}
		go func() {
			saveCachedImbox(data)
			pruneCachedThreads(keep)
		}()
	})
}

func (m *model) showFirst(gen int, first, cached []posting) {
	m.post(func() {
		if gen != m.generation {
			return
		}
		m.loading = false
		ids := map[int64]bool{}
		for _, p := range first {
			ids[p.TopicID] = true
		}
		merged := first
		for _, p := range cached {
			if !ids[p.TopicID] {
				merged = append(merged, p)
			}
		}
		m.setRows(merged)
		m.prefetchList()
	})
}

func (m *model) setRows(postings []posting) {
	seen := map[int64]bool{}
	m.rows = m.rows[:0:0]
	m.unread = map[int64]bool{}
	m.postingIDs = map[int64]int64{}
	m.versions = map[int64]string{}
	for _, p := range postings {
		r, ok := rowFromPosting(p)
		if !ok || seen[r.topicID] {
			continue
		}
		seen[r.topicID] = true
		m.rows = append(m.rows, r)
		m.postingIDs[r.topicID] = r.postingID
		m.versions[r.topicID] = r.version()
		if r.unread {
			m.unread[r.topicID] = true
		}
	}
	m.refilter()
	if m.indexOf(m.selected) < 0 && len(m.visible) > 0 {
		m.selected = m.visible[0].topicID
		m.selectionChanged()
	}
}

func (m *model) refilter() {
	var list []row
	if m.hasServer {
		list = append(list, m.serverResults...)
	} else {
		q := strings.ToLower(strings.TrimSpace(m.query))
		for _, r := range m.rows {
			if q == "" || strings.Contains(r.searchText, q) {
				list = append(list, r)
			}
		}
	}
	if m.cfg.UnreadOnly {
		filtered := list[:0]
		for _, r := range list {
			if m.unread[r.topicID] {
				filtered = append(filtered, r)
			}
		}
		list = filtered
	}
	newest := m.cfg.NewestFirst
	sort.SliceStable(list, func(i, j int) bool {
		if newest {
			return list[i].date.After(list[j].date)
		}
		return list[i].date.Before(list[j].date)
	})
	m.visible = list
}

func (m *model) indexOf(topicID int64) int {
	for i, r := range m.visible {
		if r.topicID == topicID {
			return i
		}
	}
	return -1
}

func (m *model) selectedRow() (row, bool) {
	if i := m.indexOf(m.selected); i >= 0 {
		return m.visible[i], true
	}
	return row{}, false
}

// isFresh reports whether the loaded thread matches the current list.
func (m *model) isFresh(topicID int64) bool {
	t, ok := m.threads[topicID]
	return ok && t.version != "" && t.version == m.versions[topicID]
}

// fetchThread loads the latest version of a thread: from the disk cache if it matches the
// current list, otherwise from HEY. Concurrent requests for the same topic share one call.
func (m *model) fetchThread(topicID int64, prefetch bool) {
	if m.isFresh(topicID) || m.inFlight[topicID] || m.client == nil {
		if prefetch {
			m.prefetchDone()
		}
		return
	}
	m.inFlight[topicID] = true
	client, version := m.client, m.versions[topicID]
	go func() {
		var entries []entry
		var err error
		if t, ok := loadCachedThread(topicID); ok && version != "" && t.Version == version {
			entries = t.Entries
		} else {
			entries, err = client.thread(topicID)
			if err == nil {
				saveCachedThread(topicID, cachedThread{Version: version, Entries: entries})
			}
		}
		renderEntries(entries)
		m.post(func() {
			delete(m.inFlight, topicID)
			if err != nil {
				m.threadErrs[topicID] = errorText(err)
			} else {
				delete(m.threadErrs, topicID)
				m.threads[topicID] = threadSnapshot{version, entries}
			}
			if prefetch {
				m.prefetchDone()
			}
		})
	}()
}

// prefetchNeighbors loads the threads around the given one ahead of the rest of the queue.
func (m *model) prefetchNeighbors(topicID int64) {
	i := m.indexOf(topicID)
	if i < 0 {
		return
	}
	since := prefetchSince()
	var ids []int64
	for _, d := range []int{1, 2, 3, 4, 5, -1, -2} {
		if j := i + d; j >= 0 && j < len(m.visible) && m.shouldPrefetch(m.visible[j], since) {
			ids = append(ids, m.visible[j].topicID)
		}
	}
	m.enqueuePrefetch(ids, true)
}

// prefetchList loads unread threads and threads active since yesterday in the background.
func (m *model) prefetchList() {
	since := prefetchSince()
	var ids []int64
	for _, r := range m.visible {
		if m.shouldPrefetch(r, since) {
			ids = append(ids, r.topicID)
		}
	}
	m.enqueuePrefetch(ids, false)
}

// prefetchSince is the start of yesterday in local time.
func prefetchSince() time.Time {
	y, mo, d := time.Now().Date()
	return time.Date(y, mo, d-1, 0, 0, 0, 0, time.Local)
}

// shouldPrefetch reports whether a thread is loaded ahead of time: it is unread, or it was
// active since `since`.
func (m *model) shouldPrefetch(r row, since time.Time) bool {
	return m.unread[r.topicID] || !r.date.Before(since)
}

func (m *model) enqueuePrefetch(ids []int64, front bool) {
	add := map[int64]bool{}
	var list []int64
	for _, id := range ids {
		if !add[id] && !m.isFresh(id) {
			add[id] = true
			list = append(list, id)
		}
	}
	rest := m.prefetchQueue[:0:0]
	for _, id := range m.prefetchQueue {
		if !add[id] {
			rest = append(rest, id)
		}
	}
	if front {
		m.prefetchQueue = append(list, rest...)
	} else {
		m.prefetchQueue = append(rest, list...)
	}
	m.pumpPrefetch()
}

func (m *model) pumpPrefetch() {
	for m.prefetchRunning < prefetchLimit && m.client != nil && len(m.prefetchQueue) > 0 {
		id := m.prefetchQueue[0]
		m.prefetchQueue = m.prefetchQueue[1:]
		if m.isFresh(id) || m.inFlight[id] {
			continue
		}
		m.prefetchRunning++
		m.fetchThread(id, true)
	}
}

func (m *model) prefetchDone() {
	m.prefetchRunning--
	m.pumpPrefetch()
}

// selectionChanged shows the selected thread once the selection settles, so pressing j
// repeatedly doesn't lay out or load every thread along the way.
func (m *model) selectionChanged() {
	id := m.selected
	time.AfterFunc(70*time.Millisecond, func() {
		m.post(func() {
			if m.selected != id {
				return
			}
			m.shown = id
			m.prefetchNeighbors(id)
			if m.isFresh(id) {
				return
			}
			if _, ok := m.threads[id]; ok {
				m.fetchThread(id, false)
				return
			}
			// Show the disk copy, even if out of date, while fetching the latest.
			go func() {
				t, ok := loadCachedThread(id)
				renderEntries(t.Entries)
				m.post(func() {
					if _, loaded := m.threads[id]; ok && !loaded {
						m.threads[id] = threadSnapshot{t.Version, t.Entries}
					}
					m.fetchThread(id, false)
				})
			}()
		})
	})
}

func (m *model) setQuery(q string) {
	if q == m.query {
		return
	}
	m.query = q
	m.refilter()
}

func (m *model) searchServer() {
	q := strings.TrimSpace(m.query)
	if q == "" || m.client == nil {
		return
	}
	m.searchSeq++
	seq := m.searchSeq
	m.searching = true
	client := m.client
	go func() {
		hits, err := client.search(q)
		m.post(func() { m.searchDone(seq, q, hits, err) })
	}()
}

// searchDone applies the result of search seq for q. Results of a search that
// a newer one has replaced are dropped, so they cannot end the newer one's
// progress indicator.
func (m *model) searchDone(seq int, q string, hits []searchHit, err error) {
	if seq != m.searchSeq {
		return
	}
	m.searching = false
	if strings.TrimSpace(m.query) != q {
		return
	}
	if err != nil {
		m.failed(err)
		return
	}
	seen := map[int64]bool{}
	m.serverResults = nil
	for _, h := range hits {
		if !seen[h.Topic.ID] {
			seen[h.Topic.ID] = true
			m.serverResults = append(m.serverResults, rowFromHit(h))
		}
	}
	m.hasServer = true
	m.refilter()
	if len(m.visible) > 0 {
		m.selected = m.visible[0].topicID
		m.selectionChanged()
	}
}

func (m *model) clearSearch() {
	m.query = ""
	m.hasServer = false
	m.serverResults = nil
	m.refilter()
}

func (m *model) move(delta int) {
	if len(m.visible) == 0 {
		return
	}
	i := m.indexOf(m.selected)
	if i < 0 {
		if delta > 0 {
			i = -1
		} else {
			i = len(m.visible)
		}
	}
	i = min(max(i+delta, 0), len(m.visible)-1)
	m.selectIndex(i)
}

func (m *model) selectIndex(i int) {
	if i < 0 || i >= len(m.visible) || m.visible[i].topicID == m.selected {
		return
	}
	m.selected = m.visible[i].topicID
	m.selectionChanged()
}

func (m *model) toggleSort() {
	m.cfg.NewestFirst = !m.cfg.NewestFirst
	m.cfg.save()
	m.refilter()
}

func (m *model) toggleUnreadOnly() {
	m.cfg.UnreadOnly = !m.cfg.UnreadOnly
	m.cfg.save()
	m.refilter()
}

// markSeenAndAdvance marks the selected thread as seen and moves to the next one.
func (m *model) markSeenAndAdvance() {
	if m.reloading {
		return
	}
	i := m.indexOf(m.selected)
	if i < 0 {
		return
	}
	r := m.visible[i]
	var next int64
	if i+1 < len(m.visible) {
		next = m.visible[i+1].topicID
	} else if i > 0 {
		next = m.visible[i-1].topicID
	}
	postingID := r.postingID
	if postingID == 0 {
		postingID = m.postingIDs[r.topicID]
	}
	if m.unread[r.topicID] && postingID != 0 && m.client != nil {
		delete(m.unread, r.topicID)
		m.refilter()
		client := m.client
		go func() {
			if err := client.markSeen(postingID); err != nil {
				m.post(func() {
					m.unread[r.topicID] = true
					m.refilter()
					m.loadErr = T("Couldn't mark as seen: %s", errorText(err))
				})
			}
		}()
	}
	if next != 0 {
		m.selected = next
		m.selectionChanged()
	}
}

func openURL(url string) {
	if url != "" {
		opener := "open"
		if runtime.GOOS == "linux" {
			opener = "xdg-open"
		}
		_ = exec.Command(opener, url).Start()
	}
}

// renderEntries converts each entry's body for display.
func renderEntries(entries []entry) {
	for i := range entries {
		entries[i].rendered = renderBody(&entries[i])
	}
}
