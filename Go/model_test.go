package main

import (
	"slices"
	"testing"
	"time"
)

func day(d int) time.Time {
	return time.Date(2026, 11, d, 12, 0, 0, 0, time.UTC)
}

func testRow(id int64, subject, sender string, date time.Time) row {
	return newRow(id, id, subject, "", sender, "", date, 1, "", false)
}

func topicIDs(rows []row) []int64 {
	var ids []int64
	for _, r := range rows {
		ids = append(ids, r.topicID)
	}
	return ids
}

func TestRefilter(t *testing.T) {
	rows := []row{
		testRow(1, "Lunch", "Alice", day(2)),
		testRow(2, "Invoice", "Bob", day(3)),
		testRow(3, "Lunch again", "Carol", day(1)),
		testRow(4, "Report", "Alice", day(3)), // same date as 2
	}
	unread := map[int64]bool{2: true, 3: true}
	tests := []struct {
		name       string
		query      string
		unreadOnly bool
		newest     bool
		want       []int64
	}{
		{"newest first, equal dates keep their order", "", false, true, []int64{2, 4, 1, 3}},
		{"oldest first, equal dates keep their order", "", false, false, []int64{3, 1, 2, 4}},
		{"subject, ignoring case and surrounding spaces", "  LUNCH ", false, true, []int64{1, 3}},
		{"sender", "alice", false, true, []int64{4, 1}},
		{"blank query matches everything", "   ", false, true, []int64{2, 4, 1, 3}},
		{"no match", "nothing like this", false, true, nil},
		{"unread only", "", true, true, []int64{2, 3}},
		{"unread only with a query", "lunch", true, true, []int64{3}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			m := newModel(&config{UnreadOnly: tt.unreadOnly, NewestFirst: tt.newest}, nil)
			m.rows, m.unread, m.query = slices.Clone(rows), unread, tt.query
			m.refilter()
			if got := topicIDs(m.visible); !slices.Equal(got, tt.want) {
				t.Errorf("visible = %v, want %v", got, tt.want)
			}
			if got, want := topicIDs(m.rows), topicIDs(rows); !slices.Equal(got, want) {
				t.Errorf("refilter changed rows to %v, want %v", got, want)
			}
		})
	}
}

func TestRefilterServerResults(t *testing.T) {
	m := newModel(&config{NewestFirst: true}, nil)
	m.rows = []row{testRow(1, "Lunch", "Alice", day(1))}
	m.serverResults = []row{testRow(8, "Old", "Bob", day(1)), testRow(9, "New", "Bob", day(2))}
	m.hasServer = true
	m.query = "lunch" // the server has already matched it
	m.refilter()
	if got, want := topicIDs(m.visible), []int64{9, 8}; !slices.Equal(got, want) {
		t.Errorf("visible = %v, want the server results %v", got, want)
	}

	m.cfg.UnreadOnly = true
	m.unread = map[int64]bool{8: true}
	m.refilter()
	if got, want := topicIDs(m.visible), []int64{8}; !slices.Equal(got, want) {
		t.Errorf("visible with unread only = %v, want %v", got, want)
	}
	if got, want := topicIDs(m.serverResults), []int64{8, 9}; !slices.Equal(got, want) {
		t.Errorf("refilter changed serverResults to %v, want %v", got, want)
	}
}

func TestShouldPrefetch(t *testing.T) {
	since := day(10)
	tests := []struct {
		name   string
		date   time.Time
		unread bool
		want   bool
	}{
		{"old and seen", since.Add(-time.Second), false, false},
		{"old but unread", since.Add(-time.Second), true, true},
		{"seen, exactly at the limit", since, false, true},
		{"seen, after the limit", since.Add(time.Second), false, true},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			m := newModel(&config{}, nil)
			m.unread[1] = tt.unread
			if got := m.shouldPrefetch(testRow(1, "s", "a", tt.date), since); got != tt.want {
				t.Errorf("shouldPrefetch = %v, want %v", got, tt.want)
			}
		})
	}
}

// Without a client nothing is fetched, so the queue stays as enqueuePrefetch left it.
func TestEnqueuePrefetch(t *testing.T) {
	tests := []struct {
		name  string
		queue []int64
		ids   []int64
		front bool
		want  []int64
	}{
		{"to the back", []int64{1, 2}, []int64{3, 4}, false, []int64{1, 2, 3, 4}},
		{"to the front", []int64{1, 2}, []int64{3, 4}, true, []int64{3, 4, 1, 2}},
		{"queued ones move to the front", []int64{1, 2, 3}, []int64{3, 1}, true, []int64{3, 1, 2}},
		{"queued ones move to the back", []int64{1, 2, 3}, []int64{1}, false, []int64{2, 3, 1}},
		{"duplicates are queued once", nil, []int64{1, 2, 1}, false, []int64{1, 2}},
		{"up-to-date threads are skipped", []int64{1}, []int64{100, 2}, true, []int64{2, 1}},
		{"out-of-date threads are queued", []int64{1}, []int64{101}, true, []int64{101, 1}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			m := newModel(&config{}, nil)
			m.versions = map[int64]string{100: "new", 101: "new"}
			m.threads[100] = threadSnapshot{version: "new"}
			m.threads[101] = threadSnapshot{version: "old"}
			m.prefetchQueue = slices.Clone(tt.queue)
			m.enqueuePrefetch(tt.ids, tt.front)
			if !slices.Equal(m.prefetchQueue, tt.want) {
				t.Errorf("queue = %v, want %v", m.prefetchQueue, tt.want)
			}
		})
	}
}

// selectionModel returns a model listing the given topics in order, with selected selected.
func selectionModel(ids []int64, selected int64) *model {
	m := newModel(&config{}, func(func()) {})
	for _, id := range ids {
		m.visible = append(m.visible, testRow(id, "", "", day(1)))
	}
	m.selected = selected
	return m
}

func TestMove(t *testing.T) {
	tests := []struct {
		name     string
		ids      []int64
		selected int64
		delta    int
		want     int64
	}{
		{"empty list", nil, 0, 1, 0},
		{"down with no selection selects the first", []int64{1, 2, 3}, 0, 1, 1},
		{"up with no selection selects the last", []int64{1, 2, 3}, 0, -1, 3},
		{"a selection not in the list counts as none", []int64{1, 2, 3}, 9, 1, 1},
		{"down", []int64{1, 2, 3}, 2, 1, 3},
		{"up", []int64{1, 2, 3}, 2, -1, 1},
		{"down at the last row stays", []int64{1, 2, 3}, 3, 1, 3},
		{"up at the first row stays", []int64{1, 2, 3}, 1, -1, 1},
		{"a long step down stops at the last row", []int64{1, 2, 3}, 1, 5, 3},
		{"a long step up stops at the first row", []int64{1, 2, 3}, 3, -5, 1},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			m := selectionModel(tt.ids, tt.selected)
			m.move(tt.delta)
			if m.selected != tt.want {
				t.Errorf("selected = %d, want %d", m.selected, tt.want)
			}
		})
	}
}

func TestSelectIndex(t *testing.T) {
	tests := []struct {
		name string
		i    int
		want int64
	}{
		{"first", 0, 1},
		{"last", 2, 3},
		{"before the first", -1, 2},
		{"after the last", 3, 2},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			m := selectionModel([]int64{1, 2, 3}, 2)
			m.selectIndex(tt.i)
			if m.selected != tt.want {
				t.Errorf("selected = %d, want %d", m.selected, tt.want)
			}
		})
	}
}

func TestMarkSeenAndAdvance(t *testing.T) {
	tests := []struct {
		name      string
		ids       []int64
		selected  int64
		reloading bool
		want      int64
	}{
		{"first moves to the next", []int64{1, 2, 3}, 1, false, 2},
		{"middle moves to the next", []int64{1, 2, 3}, 2, false, 3},
		{"last moves to the previous", []int64{1, 2, 3}, 3, false, 2},
		{"the only row stays", []int64{1}, 1, false, 1},
		{"no selection does nothing", []int64{1, 2, 3}, 0, false, 0},
		{"does nothing while reloading", []int64{1, 2, 3}, 2, true, 2},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			m := selectionModel(tt.ids, tt.selected)
			m.reloading = tt.reloading
			m.markSeenAndAdvance()
			if m.selected != tt.want {
				t.Errorf("selected = %d, want %d", m.selected, tt.want)
			}
		})
	}
}

func TestSearchDoneIgnoresReplacedSearches(t *testing.T) {
	hit := func(id int64) searchHit {
		var h searchHit
		h.Topic.ID = id
		return h
	}
	m := newModel(&config{}, func(func()) {})
	m.query = "new"
	m.searchSeq = 2 // search 1 was for "old"; search 2 for "new" is running
	m.searching = true

	m.searchDone(1, "old", []searchHit{hit(1)}, nil)
	if !m.searching || m.hasServer {
		t.Errorf("after the replaced search: searching = %v, hasServer = %v; want true, false", m.searching, m.hasServer)
	}

	m.searchDone(2, "new", []searchHit{hit(2), hit(2), hit(3)}, nil)
	if m.searching || !m.hasServer {
		t.Errorf("after the current search: searching = %v, hasServer = %v; want false, true", m.searching, m.hasServer)
	}
	if got, want := topicIDs(m.serverResults), []int64{2, 3}; !slices.Equal(got, want) {
		t.Errorf("serverResults = %v, want %v", got, want)
	}
}

func TestSearchDoneAfterQueryEdit(t *testing.T) {
	m := newModel(&config{}, func(func()) {})
	m.query = "edited"
	m.searchSeq = 1
	m.searching = true
	m.searchDone(1, "before", nil, nil)
	if m.searching || m.hasServer {
		t.Errorf("searching = %v, hasServer = %v; want both false", m.searching, m.hasServer)
	}
}
