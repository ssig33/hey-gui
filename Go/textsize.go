package main

import (
	"image"
	"image/color"

	"gioui.org/layout"
	"gioui.org/op"
	"gioui.org/op/clip"
	"gioui.org/op/paint"
	"gioui.org/widget"
	"gioui.org/widget/material"
)

type textSize struct {
	key   string // saved in config
	label string
	scale float32
}

var textSizes = []textSize{
	{"small", "Small", 0.85},
	{"medium", "Medium", 1},
	{"large", "Large", 1.2},
	{"xlarge", "Extra Large", 1.4},
}

// textSize returns the chosen text size, or medium if the saved one is unknown.
func (c *config) textSize() textSize {
	for _, s := range textSizes {
		if s.key == c.TextSize {
			return s
		}
	}
	return textSizes[1]
}

// textSizeMenu is a button that opens a menu of text sizes.
type textSizeMenu struct {
	open    bool
	button  widget.Clickable
	outside widget.Clickable
	items   []widget.Clickable
}

func (t *textSizeMenu) update(gtx layout.Context, cfg *config) {
	if t.items == nil {
		t.items = make([]widget.Clickable, len(textSizes))
	}
	if t.button.Clicked(gtx) {
		t.open = !t.open
	}
	if t.outside.Clicked(gtx) {
		t.open = false
	}
	for i := range t.items {
		if t.items[i].Clicked(gtx) {
			cfg.TextSize = textSizes[i].key
			cfg.save()
			t.open = false
		}
	}
}

func (u *ui) textSizeButton(gtx layout.Context) layout.Dimensions {
	t := &u.textSize
	b := material.Button(u.th, &t.button, T("Text size")+" ▾")
	b.TextSize = 12
	b.Inset = layout.Inset{Top: 3, Bottom: 3, Left: 8, Right: 8}
	b.Background = color.NRGBA{R: 0xee, G: 0xee, B: 0xee, A: 0xff}
	b.Color = u.th.Fg
	dims := b.Layout(gtx)
	if t.open {
		// Deferred so that the menu is drawn above the rest of the window.
		macro := op.Record(gtx.Ops)
		u.textSizeItems(gtx, dims.Size.Y+gtx.Dp(2))
		op.Defer(gtx.Ops, macro.Stop())
	}
	return dims
}

func (u *ui) textSizeItems(gtx layout.Context, top int) {
	t := &u.textSize
	gtx.Constraints = layout.Constraints{Max: image.Pt(gtx.Dp(400), gtx.Dp(400))}

	// Clicking anywhere else closes the menu.
	const far = 10000
	back := op.Offset(image.Pt(-far, -far)).Push(gtx.Ops)
	t.outside.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return layout.Dimensions{Size: image.Pt(2*far, 2*far)}
	})
	back.Pop()

	// The items share the width of the widest one.
	measure := gtx
	measure.Ops = new(op.Ops)
	width := 0
	for i := range textSizes {
		width = max(width, u.textSizeLabel(measure, i).Size.X)
	}
	children := make([]layout.FlexChild, len(textSizes))
	for i := range textSizes {
		children[i] = layout.Rigid(func(gtx layout.Context) layout.Dimensions {
			gtx.Constraints.Min.X = width
			return t.items[i].Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return u.textSizeLabel(gtx, i)
			})
		})
	}
	defer op.Offset(image.Pt(0, top)).Push(gtx.Ops).Pop()
	widget.Border{Color: colorSeparator, Width: 1}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
		return layout.Background{}.Layout(gtx,
			func(gtx layout.Context) layout.Dimensions {
				paint.FillShape(gtx.Ops, u.th.Bg, clip.Rect{Max: gtx.Constraints.Min}.Op())
				return layout.Dimensions{Size: gtx.Constraints.Min}
			},
			func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Axis: layout.Vertical}.Layout(gtx, children...)
			})
	})
}

func (u *ui) textSizeLabel(gtx layout.Context, i int) layout.Dimensions {
	s := textSizes[i]
	mark := ""
	if s.key == u.cfg.textSize().key {
		mark = "✓"
	}
	return layout.Background{}.Layout(gtx,
		func(gtx layout.Context) layout.Dimensions {
			if u.textSize.items[i].Hovered() {
				paint.FillShape(gtx.Ops, colorSelected, clip.Rect{Max: gtx.Constraints.Min}.Op())
			}
			return layout.Dimensions{Size: gtx.Constraints.Min}
		},
		func(gtx layout.Context) layout.Dimensions {
			return layout.Inset{Top: 5, Bottom: 5, Left: 8, Right: 12}.Layout(gtx, func(gtx layout.Context) layout.Dimensions {
				return layout.Flex{Alignment: layout.Middle}.Layout(gtx,
					layout.Rigid(func(gtx layout.Context) layout.Dimensions {
						w := gtx.Sp(18)
						gtx.Constraints.Min.X, gtx.Constraints.Max.X = w, w
						return u.label(mark)(gtx)
					}),
					layout.Rigid(u.label(T(s.label))),
				)
			})
		})
}
