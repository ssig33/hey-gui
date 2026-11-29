package main

import "testing"

func TestIsAttachmentOnly(t *testing.T) {
	tests := []struct {
		name string
		body string
		want bool
	}{
		{"empty", "", true},
		{"whitespace only", " \n\t\n", true},
		{"single placeholder", "📎 attachment", true},
		{"placeholder with surrounding space", "\n  📎 attachment  \n", true},
		{"several placeholders with blank lines", "📎 a.pdf\n\n📎 b.png\n", true},
		{"placeholder then text", "📎 attachment\nHello", false},
		{"text then placeholder", "Hello\n📎 attachment", false},
		{"placeholder not at line start", "See 📎 attachment", false},
		{"plain text", "Hello", false},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := isAttachmentOnly(tt.body); got != tt.want {
				t.Errorf("isAttachmentOnly(%q) = %v, want %v", tt.body, got, tt.want)
			}
		})
	}
}

func TestHasHTMLEmail(t *testing.T) {
	tests := []struct {
		name    string
		entries []entry
		want    bool
	}{
		{"no entries", nil, false},
		{"all plain", []entry{{Body: "Hi"}, {Body: "Thanks"}}, false},
		{"one attachment-only among plain", []entry{{Body: "Hi"}, {Body: "📎 attachment"}}, true},
		{"empty body", []entry{{Body: ""}}, true},
		{"placeholder mixed with text", []entry{{Body: "📎 attachment\nHi"}}, false},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := hasHTMLEmail(tt.entries); got != tt.want {
				t.Errorf("hasHTMLEmail() = %v, want %v", got, tt.want)
			}
		})
	}
}

func TestLooksLikeMarkdown(t *testing.T) {
	tests := []struct {
		name string
		s    string
		want bool
	}{
		{"plain text", "Hello there.\nSee you tomorrow.", false},
		{"empty", "", false},
		{"link", "Read [the docs](https://example.com).", true},
		{"heading", "# Title\nBody", true},
		{"hash without space", "#hashtag", false},
		{"bullet list", "Items:\n- one\n- two", true},
		{"dash without text", "-- \nSignature", false},
		{"numbered list", "1. first\n2) second", true},
		{"quote", "> quoted", true},
		{"bold", "This is **important**.", true},
		{"lone asterisks", "5 * 3 * 2", false},
		{"code fence", "```\ncode\n```", true},
		{"escaped character", `price \* 2`, true},
		{"indented four spaces is not a list", "    - code", false},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := looksLikeMarkdown(tt.s); got != tt.want {
				t.Errorf("looksLikeMarkdown(%q) = %v, want %v", tt.s, got, tt.want)
			}
		})
	}
}
