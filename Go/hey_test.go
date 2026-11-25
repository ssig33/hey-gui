package main

import (
	"strings"
	"testing"
)

func TestParseBox(t *testing.T) {
	data := []byte(`{"next_history_url":"https://app.hey.com/imbox.json?page=abc%3D","postings":[
		{"id":11,"kind":"topic","name":"Hello","seen":true,"visible_entry_count":2,
		 "app_url":"https://app.hey.com/topics/101",
		 "creator":{"name":"Alice","email_address":"alice@example.com"}},
		{"id":12,"kind":"bundle","name":"Unread","seen":false,
		 "app_url":"https://app.hey.com/contacts/5","app_bundle_url":"https://app.hey.com/topics/102"},
		{"id":13,"kind":"bundle","app_url":"https://app.hey.com/contacts/6",
		 "app_bundle_url":"https://app.hey.com/postings/13/bundles/unseen"}
	]}`)
	ps, cursor, err := parseBox(data)
	if err != nil {
		t.Fatal(err)
	}
	if cursor != "abc=" {
		t.Errorf("cursor = %q, want the page parameter of next_history_url", cursor)
	}
	if len(ps) != 3 {
		t.Fatalf("got %d postings, want 3", len(ps))
	}
	if ps[0].TopicID != 101 || ps[0].Creator == nil || ps[0].Creator.Email != "alice@example.com" {
		t.Errorf("first posting decoded wrong: %+v", ps[0])
	}
	if ps[1].TopicID != 102 {
		t.Errorf("a bundle should take its topic from app_bundle_url, got %d", ps[1].TopicID)
	}
	if ps[2].TopicID != 0 {
		t.Errorf("a bundle of several threads opens no topic, got %d", ps[2].TopicID)
	}
	if ps[0].Seen == nil || !*ps[0].Seen || ps[1].Seen == nil || *ps[1].Seen {
		t.Errorf("seen decoded wrong: %v, %v", ps[0].Seen, ps[1].Seen)
	}
}

func TestParseBoxNestedUnderBox(t *testing.T) {
	ps, cursor, err := parseBox([]byte(`{"box":{"postings":[{"id":1,"app_url":"https://app.hey.com/topics/9"}]}}`))
	if err != nil {
		t.Fatal(err)
	}
	if len(ps) != 1 || ps[0].TopicID != 9 || cursor != "" {
		t.Errorf("got %+v, cursor %q", ps, cursor)
	}
}

func TestParseBoxRejectsBrokenJSON(t *testing.T) {
	if _, _, err := parseBox([]byte(`{"postings":`)); err == nil {
		t.Fatal("expected an error for truncated JSON")
	}
}

func TestTopicIDIn(t *testing.T) {
	tests := map[string]int64{
		"https://app.hey.com/topics/501":                501,
		"https://app.hey.com/topics/501#__entry_7":      501,
		"https://app.hey.com/topics/501/entries?page=2": 501,
		"https://app.hey.com/contacts/5":                0,
		"":                                              0,
	}
	for in, want := range tests {
		if got := topicIDIn(in); got != want {
			t.Errorf("topicIDIn(%q) = %d, want %d", in, got, want)
		}
	}
}

func TestNextPageFromLink(t *testing.T) {
	header := `<https://app.hey.com/topics/1/entries?page=eyJ%3D>; rel="next", <https://app.hey.com/topics/1/entries>; rel="first"`
	if got := nextPageFromLink(header); got != "eyJ=" {
		t.Errorf("got %q", got)
	}
	if got := nextPageFromLink(""); got != "" {
		t.Errorf("empty header gave %q", got)
	}
}

func TestRenderEntriesUsesHTML(t *testing.T) {
	entries := []entry{
		{ID: 1, HTML: messageHTML(`<p>Hi <b>there</b></p>`)},
		{ID: 2, Summary: "no body"},
	}
	renderEntries(entries)
	if r := entries[0].rendered; r == nil || r.plain || blocksText(r.blocks) != "Hi there" {
		t.Errorf("entry 1 should render from its HTML, got %+v", r)
	}
	if r := entries[1].rendered; r == nil || !r.plain || r.text != "no body" {
		t.Errorf("an entry without HTML should show its summary, got %+v", r)
	}
}

// blocksText joins the text of blocks, one block per line.
func blocksText(bs []block) string {
	lines := make([]string, len(bs))
	for i, b := range bs {
		var sb strings.Builder
		for _, s := range b.spans {
			sb.WriteString(s.text)
		}
		lines[i] = sb.String()
	}
	return strings.Join(lines, "\n")
}
