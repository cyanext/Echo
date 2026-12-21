// Package config 管理回响的配置文件 config.json（含 schemaVersion、电脑名合法性校验、
// 默认备份路径、来源开关、保留期限与自动清理策略）。
package config

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"unicode"
)

const SchemaVersion = 1

// SourcesConfig 记录各 AI 工具的备份启用状态。
type SourcesConfig struct {
	Claude      bool `json:"claude"`
	Codex       bool `json:"codex"`
	Antigravity bool `json:"antigravity"`
}

// Config 是回响的统一配置结构（持久化到 config.json）。
type Config struct {
	SchemaVersion  int           `json:"schemaVersion"`
	BackupDir      string        `json:"backupDir"`
	ComputerName   string        `json:"computerName"`
	Sources        SourcesConfig `json:"sources"`
	LaunchAtLogin  bool          `json:"launchAtLogin"`
	AutoClean      bool          `json:"autoClean"`
	CleanDays      int           `json:"cleanDays"`
	AutoCleanCodex bool          `json:"autoCleanCodex,omitempty"`
	CleanDaysCodex int           `json:"cleanDaysCodex,omitempty"`
	Theme          string        `json:"theme"`
	BackupHours    int           `json:"backupHours"`
	KeepToolUse    int           `json:"keepToolUse"`
	KeepToolResult int           `json:"keepToolResult"`
	KeepThinking   int           `json:"keepThinking"`
	KeepSystem     int           `json:"keepSystem"`
	KeepMedia      int           `json:"keepMedia"`
	AutoUpdate     bool          `json:"autoUpdate"`
	Onboarded      bool          `json:"onboarded"`
}

// DefaultSupportDir 返回回响本机支持目录，同时兼容 ECHO_SUPPORT_DIR 与 ECHO_HOME。
func DefaultSupportDir() string {
	for _, k := range []string{"ECHO_SUPPORT_DIR", "ECHO_HOME"} {
		if env := strings.TrimSpace(os.Getenv(k)); env != "" {
			return env
		}
	}
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return "."
	}
	switch runtime.GOOS {
	case "darwin":
		return filepath.Join(home, "Library", "Application Support", "回响")
	case "windows":
		if appData := os.Getenv("LOCALAPPDATA"); appData != "" {
			return filepath.Join(appData, "Echo")
		}
		return filepath.Join(home, "AppData", "Local", "Echo")
	default:
		if xdg := os.Getenv("XDG_DATA_HOME"); xdg != "" {
			return filepath.Join(xdg, "echo")
		}
		return filepath.Join(home, ".local", "share", "echo")
	}
}

// DefaultBackupRoot 返回默认备份目录：macOS 优先使用 iCloud 云盘，否则 Documents/回响备份。
func DefaultBackupRoot(home string) string {
	if home == "" {
		home, _ = os.UserHomeDir()
	}
	if runtime.GOOS == "darwin" && home != "" {
		icloud := filepath.Join(home, "Library", "Mobile Documents", "com~apple~CloudDocs")
		if st, err := os.Stat(icloud); err == nil && st.IsDir() {
			return filepath.Join(icloud, "回响备份")
		}
	}
	if home == "" {
		return "回响备份"
	}
	return filepath.Join(home, "Documents", "回响备份")
}

// DefaultComputerName 返回安全默认电脑名（macOS 优先取系统显示名）。
func DefaultComputerName() string {
	if runtime.GOOS == "darwin" {
		if out, err := exec.Command("scutil", "--get", "ComputerName").Output(); err == nil {
			cand := SanitizeComputerName(strings.TrimSpace(string(out)))
			if ValidateComputerName(cand) == nil {
				return cand
			}
		}
	}
	host, err := os.Hostname()
	if err != nil || strings.TrimSpace(host) == "" {
		return "本机"
	}
	host = SanitizeComputerName(strings.TrimSuffix(strings.TrimSpace(host), ".local"))
	if ValidateComputerName(host) != nil {
		return "本机"
	}
	return host
}

func SanitizeComputerName(name string) string {
	s := strings.TrimSpace(name)
	s = strings.ReplaceAll(s, "/", "-")
	return strings.ReplaceAll(s, "\\", "-")
}

func ValidateComputerName(name string) error {
	s := strings.TrimSpace(name)
	if s == "" {
		return errors.New("电脑名不能为空")
	}
	if s == "." || s == ".." {
		return fmt.Errorf("非法的电脑名：%q", s)
	}
	if strings.ContainsAny(s, "/\\\x00") || strings.Contains(s, "..") {
		return fmt.Errorf("电脑名不能包含路径分隔符或相对段：%q", s)
	}
	for _, r := range s {
		if unicode.IsControl(r) {
			return fmt.Errorf("电脑名不能包含控制字符：%q", s)
		}
	}
	if len([]rune(s)) > 64 {
		return errors.New("电脑名过长（最多 64 个字符）")
	}
	return nil
}

func Default() Config {
	home, _ := os.UserHomeDir()
	return Config{
		SchemaVersion:  SchemaVersion,
		BackupDir:      DefaultBackupRoot(home),
		ComputerName:   DefaultComputerName(),
		Sources:        SourcesConfig{Claude: true, Codex: true, Antigravity: true},
		CleanDays:      30,
		CleanDaysCodex: 30,
		Theme:          "system",
		BackupHours:    1,
		KeepToolUse:    30,
		KeepToolResult: 30,
		AutoUpdate:     true,
	}
}

func Path(supportDir string) string {
	if supportDir == "" {
		supportDir = DefaultSupportDir()
	}
	return filepath.Join(supportDir, "config.json")
}

func (c *Config) Normalize() error {
	def := Default()
	if c.SchemaVersion <= 0 {
		c.SchemaVersion = SchemaVersion
	}
	if strings.TrimSpace(c.BackupDir) == "" {
		c.BackupDir = def.BackupDir
	}
	c.ComputerName = strings.TrimSpace(c.ComputerName)
	if c.ComputerName == "" {
		c.ComputerName = def.ComputerName
	}
	if err := ValidateComputerName(c.ComputerName); err != nil {
		return err
	}
	if c.Theme != "system" && c.Theme != "light" && c.Theme != "dark" {
		c.Theme = "system"
	}
	if c.CleanDays <= 0 {
		c.CleanDays = 30
	}
	if c.CleanDaysCodex <= 0 {
		c.CleanDaysCodex = 30
	}
	if c.BackupHours <= 0 {
		c.BackupHours = 1
	}
	return nil
}

func (c Config) BackupDirLabel() string {
	dir := filepath.Clean(c.BackupDir)
	norm := strings.ReplaceAll(dir, "\\", "/")
	const icloudMarker = "/Library/Mobile Documents/com~apple~CloudDocs/"
	if idx := strings.Index(norm, icloudMarker); idx >= 0 {
		return "iCloud 云盘 / " + norm[idx+len(icloudMarker):]
	}
	if home, err := os.UserHomeDir(); err == nil && home != "" {
		h := strings.ReplaceAll(filepath.Clean(home), "\\", "/")
		if strings.HasPrefix(norm, h+"/") {
			return "~/" + norm[len(h)+1:]
		}
	}
	return dir
}

func (c Config) ComputerDir() (string, error) {
	if err := ValidateComputerName(c.ComputerName); err != nil {
		return "", err
	}
	return filepath.Join(c.BackupDir, c.ComputerName), nil
}

// SourceEnabled 按序列化后的 sources 键值判断来源是否启用，避免硬编码工具名分支。
func (c Config) SourceEnabled(id string) bool {
	b, err := json.Marshal(c.Sources)
	if err != nil {
		return false
	}
	var m map[string]bool
	if json.Unmarshal(b, &m) != nil {
		return false
	}
	return m[id]
}

// CleanSetting 返回主通道或独立第二通道（secondary=true）的自动清理开关与保留天数。
func (c Config) CleanSetting(secondary bool) (enabled bool, days int) {
	if secondary {
		d := c.CleanDaysCodex
		if d <= 0 {
			d = 30
		}
		return c.AutoCleanCodex, d
	}
	d := c.CleanDays
	if d <= 0 {
		d = 30
	}
	return c.AutoClean, d
}

func Load(path string) (cfg Config, exists bool, err error) {
	cfg = Default()
	data, err := os.ReadFile(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return cfg, false, nil
		}
		return cfg, false, err
	}
	if err := json.Unmarshal(data, &cfg); err != nil {
		return cfg, true, fmt.Errorf("解析配置文件失败：%w", err)
	}
	if err := cfg.Normalize(); err != nil {
		return cfg, true, err
	}
	return cfg, true, nil
}

func Save(path string, cfg Config) error {
	if err := cfg.Normalize(); err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	data, err := json.MarshalIndent(cfg, "", "  ")
	if err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), ".config.json.*")
	if err != nil {
		return err
	}
	name := tmp.Name()
	defer func() { _ = os.Remove(name) }()
	if _, err := tmp.Write(append(data, '\n')); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Sync(); err != nil {
		_ = tmp.Close()
		return err
	}
	_ = tmp.Chmod(0o600)
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(name, path)
}
