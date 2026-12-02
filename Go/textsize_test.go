package main

import "testing"

func TestConfigTextSize(t *testing.T) {
	for _, s := range textSizes {
		if got := (&config{TextSize: s.key}).textSize(); got != s {
			t.Errorf("textSize() for saved %q = %+v, want %+v", s.key, got, s)
		}
	}
	for _, key := range []string{"", "huge", "Large"} {
		if got := (&config{TextSize: key}).textSize(); got.key != "medium" {
			t.Errorf("textSize() for unknown %q = %q, want medium", key, got.key)
		}
	}
}
