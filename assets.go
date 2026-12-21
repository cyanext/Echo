// Package echoassets 通过 go:embed 将全端原生网页与真实 ech 技能文档嵌入纯 Go 单二进制中。
package echoassets

import (
	"embed"
	"io/fs"
	"strings"
)

//go:embed web
var rawWebFS embed.FS

//go:embed skill/ech/SKILL.md
var rawSkillMD string

// WebFS 返回已剥离顶层 web/ 前缀的只读静态文件系统。
func WebFS() fs.FS {
	if sub, err := fs.Sub(rawWebFS, "web"); err == nil {
		return sub
	}
	return rawWebFS
}

// SkillMarkdown 返回嵌入的真实 ech/SKILL.md，并将 {{VERSION}} 替换为当前版本号。
func SkillMarkdown(version string) string {
	v := strings.TrimPrefix(strings.TrimSpace(version), "v")
	if v == "" {
		v = "dev"
	}
	return strings.ReplaceAll(rawSkillMD, "{{VERSION}}", v)
}
