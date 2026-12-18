package main

import (
	"strings"
	"testing"
)

func TestMessageHTMLExpandsTrixAttachments(t *testing.T) {
	content := `<p>Intro</p>` +
		`<figure data-trix-attachment="{&quot;contentType&quot;:&quot;text/html&quot;,&quot;content&quot;:&quot;&lt;p&gt;Inner &lt;i&gt;mail&lt;/i&gt;&lt;/p&gt;&quot;}"></figure>` +
		`<shadow-content><template><p>From template</p></template></shadow-content>`
	got := messageHTML(content)
	for _, want := range []string{"<p>Intro</p>", "<p>Inner <i>mail</i></p>", "<p>From template</p>"} {
		if !strings.Contains(got, want) {
			t.Errorf("messageHTML = %q; missing %q", got, want)
		}
	}
	for _, unwanted := range []string{"<figure", "<shadow-content", "<template"} {
		if strings.Contains(got, unwanted) {
			t.Errorf("messageHTML = %q; should not contain %q", got, unwanted)
		}
	}
}

func TestMessageHTMLActionTextImage(t *testing.T) {
	got := messageHTML(`<action-text-attachment content-type="image/png" url="https://example.com/a.png"></action-text-attachment>`)
	if got != `<img src="https://example.com/a.png" alt=""/>` {
		t.Errorf("messageHTML = %q", got)
	}
}

func TestAttachmentHTML(t *testing.T) {
	tests := []struct {
		name, contentType, content, url, want string
	}{
		{"html content is used as is", "text/html; charset=utf-8", "<p>x</p>", "", "<p>x</p>"},
		{"image becomes img with escaped url", "image/jpeg", "", `https://e.com/a"b.jpg`, `<img src="https://e.com/a&#34;b.jpg" alt="">`},
		{"image without url is dropped", "image/png", "", "", ""},
		{"other types are dropped", "application/pdf", "", "https://e.com/a.pdf", ""},
	}
	for _, tt := range tests {
		if got := attachmentHTML(tt.contentType, tt.content, tt.url); got != tt.want {
			t.Errorf("%s: got %q, want %q", tt.name, got, tt.want)
		}
	}
}

func TestHTMLBlocks(t *testing.T) {
	src := `<h3>Title</h3>
<div style="display: none">preheader</div>
<style>p { color: red }</style>
<p>Hello
   <a href="https://example.com">world</a> <a href="mailto:a@example.com">mail</a></p>
<ol><li>one</li><li>two</li></ol>
<pre>  keep   spaces</pre>`
	bs := htmlBlocks(src)
	if got, want := blocksText(bs), "Title\nHello world mail\none\ntwo\n  keep   spaces"; got != want {
		t.Fatalf("text = %q, want %q", got, want)
	}
	if bs[0].kind != blockHeading || bs[0].level != 3 {
		t.Errorf("first block = %+v, want heading level 3", bs[0])
	}
	var links []string
	for _, s := range bs[1].spans {
		if s.link != "" {
			links = append(links, s.link)
		}
	}
	if len(links) != 1 || links[0] != "https://example.com" {
		t.Errorf("links = %v; mailto links should not be clickable", links)
	}
	if bs[2].marker != "1." || bs[3].marker != "2." || bs[2].indent != 1 {
		t.Errorf("list blocks = %+v, %+v", bs[2], bs[3])
	}
	if bs[4].kind != blockCode {
		t.Errorf("pre block kind = %v, want code", bs[4].kind)
	}
}

func TestHTMLBlocksLargeDivIsHeading(t *testing.T) {
	tests := []struct {
		size string
		want blockKind
	}{
		{"9px", blockPara},
		{"19px", blockPara},
		{"20px", blockHeading},
		{"24px", blockHeading},
		{"120px", blockHeading},
		{"1.5em", blockPara},
	}
	for _, tt := range tests {
		bs := htmlBlocks(`<div style="font-size: ` + tt.size + `">Text</div>`)
		if len(bs) != 1 || bs[0].kind != tt.want {
			t.Errorf("font-size %s: blocks = %+v, want one block of kind %v", tt.size, bs, tt.want)
		}
	}
}

func TestHTMLBlocksHiddenStyles(t *testing.T) {
	tests := []struct {
		style  string
		hidden bool
	}{
		{"display: none", true},
		{"visibility:hidden", true},
		{"max-height: 0", true},
		{"max-height:0px; overflow: hidden", true},
		{"font-size: 0;", true},
		{"font-size:0 !important", true},
		{"max-height: 0.5em", false},
		{"font-size: 0.875em", false},
		{"font-size: 0.9rem; color: gray", false},
	}
	for _, tt := range tests {
		got := blocksText(htmlBlocks(`<p>Before</p><div style="` + tt.style + `">Text</div>`))
		if hidden := got == "Before"; hidden != tt.hidden {
			t.Errorf("style %q: text = %q, hidden = %v, want %v", tt.style, got, hidden, tt.hidden)
		}
	}
}
