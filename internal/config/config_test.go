package config

import (
	"path/filepath"
	"testing"
)

func TestValidateComputerName(t *testing.T) {
	invalid := []string{"", " ", ".", "..", "a/b", `a\b`, "foo..bar", "bad\x00name", "bad\nname"}
	for _, name := range invalid {
		if err := ValidateComputerName(name); err == nil {
			t.Errorf("预期拒绝非法电脑名 %q，却通过了校验", name)
		}
	}
	valid := []string{"MacBook-Pro", "办公电脑", "dev_01"}
	for _, name := range valid {
		if err := ValidateComputerName(name); err != nil {
			t.Errorf("合法电脑名 %q 被误拒：%v", name, err)
		}
	}
}

func TestSaveLoadAndImportPlist(t *testing.T) {
	dir := t.TempDir()
	cfgPath := filepath.Join(dir, "config.json")
	cfg := Default()
	cfg.ComputerName = "TestMac"
	cfg.BackupDir = filepath.Join(dir, "backup")
	cfg.Theme = "dark"
	cfg.AutoClean = true
	cfg.CleanDays = 45
	if err := Save(cfgPath, cfg); err != nil {
		t.Fatalf("Save 失败：%v", err)
	}
	got, exists, err := Load(cfgPath)
	if err != nil || !exists {
		t.Fatalf("Load 失败：exists=%v err=%v", exists, err)
	}
	if got.SchemaVersion != SchemaVersion || got.ComputerName != "TestMac" || got.Theme != "dark" || got.CleanDays != 45 {
		t.Fatalf("读回配置不符：%+v", got)
	}
}
