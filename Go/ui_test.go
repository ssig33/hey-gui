package main

import (
	"image"
	"testing"
	"time"

	"gioui.org/io/input"
	"gioui.org/io/key"
	"gioui.org/layout"
	"gioui.org/op"
	"gioui.org/unit"
	"gioui.org/widget/material"
)

// testUI draws frames of a ui without a window, feeding it events through a router.
type testUI struct {
	u      *ui
	router input.Router
}

func newTestUI() *testUI {
	cfg := &config{}
	m := newModel(cfg, func(func()) {})
	m.auth = authLoggedIn
	tu := &testUI{u: newUI(nil, material.NewTheme(), m, cfg)}
	tu.frame()
	return tu
}

// frame draws a frame, running cmds before the ui handles its events.
func (tu *testUI) frame(cmds ...input.Command) {
	gtx := layout.Context{
		Ops:         new(op.Ops),
		Source:      tu.router.Source(),
		Constraints: layout.Exact(image.Pt(1000, 700)),
		Metric:      unit.Metric{PxPerDp: 1, PxPerSp: 1},
		Now:         time.Now(),
	}
	for _, c := range cmds {
		gtx.Execute(c)
	}
	tu.u.frame(gtx)
	tu.router.Frame(gtx.Ops)
}

func (tu *testUI) press(name key.Name) {
	tu.router.Queue(key.Event{Name: name, State: key.Press})
	tu.frame()
}

func TestEscapeClosesTextSizeMenuFirst(t *testing.T) {
	for _, focused := range []bool{false, true} {
		name := "list focused"
		if focused {
			name = "search focused"
		}
		t.Run(name, func(t *testing.T) {
			tu := newTestUI()
			tu.u.m.setQuery("lunch")
			tu.frame()
			if focused {
				tu.frame(key.FocusCmd{Tag: &tu.u.search})
				if !tu.router.Source().Focused(&tu.u.search) {
					t.Fatal("search field did not take focus")
				}
			}
			tu.u.textSize.open = true

			tu.press(key.NameEscape)
			if tu.u.textSize.open {
				t.Error("Esc left the text size menu open")
			}
			if tu.u.m.query != "lunch" {
				t.Errorf("Esc with the menu open changed the query to %q", tu.u.m.query)
			}

			tu.press(key.NameEscape)
			if tu.u.m.query != "" {
				t.Errorf("Esc with the menu closed left the query %q", tu.u.m.query)
			}
		})
	}
}

func TestCountLabel(t *testing.T) {
	rows := []row{testRow(1, "Lunch", "Alice", day(1)), testRow(2, "Invoice", "Bob", day(2))}
	tests := []struct {
		name  string
		query string
		want  string
	}{
		{"no query", "", T("%d threads", 2)},
		{"blank query", "   ", T("%d threads", 2)},
		{"query", "lunch", T("%d / %d threads", 1, 2)},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			tu := newTestUI()
			tu.u.m.rows = rows
			tu.u.m.setQuery(tt.query)
			tu.u.m.refilter()
			if got := tu.u.countLabel(); got != tt.want {
				t.Errorf("countLabel = %q, want %q", got, tt.want)
			}
		})
	}
}
