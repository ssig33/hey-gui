package main

import (
	"gioui.org/io/event"
	"gioui.org/io/pointer"
	"gioui.org/layout"
	"gioui.org/op/clip"
	"gioui.org/unit"
	"gioui.org/widget"
	"gioui.org/widget/material"
)

// brokenScroll is a distance in pixels that no single scroll event has in a working environment.
// One wheel click is about 100 pixels in Gio, but 12000 on the Steam Frame desktop.
const brokenScroll = 1000

// wheelStep is how far an event with a broken distance scrolls.
const wheelStep unit.Dp = 48

// scrollDistance corrects the distance d of a scroll event. step is wheelStep in pixels.
func scrollDistance(d, step float32) float32 {
	switch {
	case d >= brokenScroll:
		return step
	case d <= -brokenScroll:
		return -step
	}
	return d
}

// wheel takes the scroll events of a vertical list.
type wheel struct {
	// rest is the fraction of a pixel not yet scrolled.
	rest float32
}

// scrollList lays out a vertical list, correcting broken scroll distances.
func scrollList(gtx layout.Context, th *material.Theme, w *wheel, l *widget.List, n int, el layout.ListElement) layout.Dimensions {
	const far = 1e6
	step := float32(gtx.Dp(wheelStep))
	for {
		ev, ok := gtx.Event(pointer.Filter{
			Target:  w,
			Kinds:   pointer.Scroll,
			ScrollY: pointer.ScrollRange{Min: -far, Max: far},
		})
		if !ok {
			break
		}
		e, ok := ev.(pointer.Event)
		if !ok {
			continue
		}
		w.rest += scrollDistance(e.Scroll.Y, step)
		d := int(w.rest)
		w.rest -= float32(d)
		l.Position.Offset += d
	}
	dims := material.List(th, l).Layout(gtx, n, el)

	// A pass-through area above the list gets the scroll first. Other events still reach the rows.
	defer pointer.PassOp{}.Push(gtx.Ops).Pop()
	defer clip.Rect{Max: dims.Size}.Push(gtx.Ops).Pop()
	event.Op(gtx.Ops, w)
	return dims
}
