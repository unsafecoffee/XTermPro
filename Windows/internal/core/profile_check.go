package core

import (
	"crypto/rand"
	"errors"
	"os"
)

// CheckProfile exercises the same write, replacement and reload paths as the
// desktop client. It never opens the user's store or initiates a connection.
func CheckProfile(protector Protector) error { return CheckProfileAt("", protector) }

// CheckProfileAt also verifies that the standalone folder is writable.
// It creates a temporary sibling, leaving any existing Data untouched.
func CheckProfileAt(base string, protector Protector) (err error) {
	dir, err := os.MkdirTemp(base, "XTerm Pro-自检-")
	if err != nil {
		return errors.New("无法创建临时目录")
	}
	defer func() {
		if e := os.RemoveAll(dir); e != nil && err == nil {
			err = errors.New("临时资料清理失败")
		}
	}()
	s, err := OpenStore(dir, protector)
	if err != nil {
		return errors.New("无法创建临时资料库")
	}
	h, err := s.SaveHost(Host{Host: "check.invalid", User: "test", Name: "本地自检"}, "", false)
	if err != nil {
		return errors.New("无法加密写入测试会话")
	}
	password := rand.Text()
	if _, err = s.SaveHost(h, password, false); err != nil {
		return errors.New("无法保存测试密码或替换资料文件")
	}
	reopened, err := OpenStore(dir, protector)
	if err != nil {
		return errors.New("无法重新打开临时资料库")
	}
	reloaded, ok := reopened.Snapshot().host(h.ID)
	if !ok || !reloaded.Saved || reloaded.Name != h.Name {
		return errors.New("重新读取的测试会话不完整")
	}
	if value, e := reopened.secret(reloaded); e != nil || value != password {
		return errors.New("重新读取的测试密码不一致")
	}
	return nil
}
