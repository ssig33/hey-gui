package main

import "testing"

func TestScrollDistance(t *testing.T) {
	const step = 96
	tests := []struct {
		d, want float32
	}{
		{0, 0},
		{0.5, 0.5},
		{100, 100},
		{999, 999},
		{1000, step},
		{12000, step},
		{-100, -100},
		{-999, -999},
		{-1000, -step},
		{-12000, -step},
	}
	for _, tt := range tests {
		if got := scrollDistance(tt.d, step); got != tt.want {
			t.Errorf("scrollDistance(%v, %v) = %v, want %v", tt.d, step, got, tt.want)
		}
	}
}
