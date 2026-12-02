package main

import (
	"fmt"
	"os"
	"os/exec"
	"strings"
)

// lang is "ja" or "en". HEY_GUI_LANG overrides the macOS language setting.
var lang = detectLang()

func detectLang() string {
	if v := os.Getenv("HEY_GUI_LANG"); v != "" {
		return v
	}
	out, err := exec.Command("defaults", "read", "-g", "AppleLanguages").Output()
	if err == nil {
		for _, line := range strings.Split(string(out), "\n") {
			line = strings.Trim(strings.TrimSpace(line), `",`)
			if line == "" || line == "(" || line == ")" {
				continue
			}
			if strings.HasPrefix(line, "ja") {
				return "ja"
			}
			return "en"
		}
	}
	if strings.HasPrefix(os.Getenv("LANG"), "ja") {
		return "ja"
	}
	return "en"
}

// T translates an English format string and formats it with args.
func T(s string, args ...any) string {
	if lang == "ja" {
		if t, ok := ja[s]; ok {
			s = t
		}
	}
	if len(args) > 0 {
		return fmt.Sprintf(s, args...)
	}
	return s
}

var ja = map[string]string{
	"(No subject)":              "(件名なし)",
	"%d / %d threads":           "%d / %d 件",
	"%d threads":                "%d 件",
	"Cancel":                    "キャンセル",
	"Checking":                  "確認中",
	"Couldn't mark as seen: %s": "既読にできませんでした: %s",
	"Error":                     "エラー",
	"Extra Large":               "特大",
	"HEY returned HTTP %d: %s":  "HEY が HTTP %d を返しました: %s",
	"Large":                     "大",
	"Loading Imbox…":            "Imbox を読み込んでいます…",
	"Logged in":                 "ログイン中",
	"Logged out":                "未ログイン",
	"Medium":                    "中",
	"Newest first":              "新しい順",
	"Not signed in.":            "サインインしていません。",
	"Oldest first":              "古い順",
	"Open in Browser":           "ブラウザで開く",
	"Reload (r)":                "再読み込み (r)",
	"Reloading…":                "再読み込み中…",
	"Open HTML":                 "HTML を開く",
	"Search (/)":                "検索 (/)",
	"Select a thread":           "スレッドを選んでください",
	"Server search: %d":         "サーバ検索 %d 件",
	"Sign In with HEY":          "HEY でサインイン",
	"Sign-in failed: %s":        "サインインに失敗しました: %s",
	"Signed in to HEY. You can close this tab.": "HEY にサインインしました。このタブは閉じてかまいません。",
	"Small":                               "小",
	"Text size":                           "文字サイズ",
	"Unread %d":                           "未読 %d",
	"Unread only (u)":                     "未読のみ (u)",
	"Waiting for sign-in in the browser…": "ブラウザでのサインインを待っています…",
	"Mon":                                 "月",
	"Tue":                                 "火",
	"Wed":                                 "水",
	"Thu":                                 "木",
	"Fri":                                 "金",
	"Sat":                                 "土",
	"Sun":                                 "日",
}
