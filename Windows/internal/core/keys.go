package core

import (
	_ "embed"
	"encoding/json"
	"errors"
	"regexp"
)

//go:embed keys.json
var shortcutDefaults []byte

var (
	keyPairs = func() map[string][2]string {
		var pairs map[string][2]string
		if err := json.Unmarshal(shortcutDefaults, &pairs); err != nil {
			panic(err)
		}
		return pairs
	}()
	chord = regexp.MustCompile(`^Ctrl (Shift )?([A-Z0-9,=\-]|Tab)$`)
)

func checkKeys(keys map[string]string) error {
	if len(keys) == 0 {
		return nil
	}
	for action := range keys {
		if _, ok := keyPairs[action]; !ok {
			return errors.New("未知的快捷键操作")
		}
	}
	seen := map[string]bool{}
	for action, item := range keyPairs {
		key, ok := keys[action]
		if !ok {
			key = item[1]
		}
		if key == "" {
			continue
		}
		if !chord.MatchString(key) || key == "Ctrl C" || key == "Ctrl V" || key == "Ctrl Shift =" {
			return errors.New("快捷键不可用，请保留 Ctrl+C 和 Ctrl+V 的终端行为")
		}
		if seen[key] {
			return errors.New("快捷键重复 · " + key)
		}
		seen[key] = true
	}
	return nil
}
