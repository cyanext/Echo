package provider

import (
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"os"
	"regexp"
	"strings"
	"time"

	"github.com/cyanext/echo/internal/osutil"
)

// --- 跨适配器公共解析、占位、统计桶与媒体辅助 ---

func SizeText(n int) string {
	if n < 1024 {
		return fmt.Sprintf("%d B", n)
	}
	v := float64(n)
	for _, u := range []string{"KB", "MB", "GB"} {
		if v /= 1024; v < 1024 || u == "GB" {
			if v < 100 {
				return fmt.Sprintf("%.1f %s", v, u)
			}
			return fmt.Sprintf("%.0f %s", v, u)
		}
	}
	return ""
}

func Placeholder(kind string, n int) string {
	return fmt.Sprintf("[%s：%s，原 %s]", CleanedKey, kind, SizeText(n))
}

func CleanedInner(s string) (string, bool) {
	p := "[" + CleanedKey + "："
	if strings.HasPrefix(s, p) && strings.HasSuffix(s, "]") && !strings.Contains(s, "\n") {
		return s[len(p) : len(s)-1], true
	}
	return "", false
}

func ThinkingCleaned(s string) (string, bool) {
	p := "[" + CleanedKey + "：思考过程，原 "
	if strings.HasPrefix(s, p) && strings.HasSuffix(s, "]") && !strings.Contains(s, "\n") {
		return s[len(p) : len(s)-1], true
	}
	return "", false
}

func StrVal(v any) string { s, _ := v.(string); return s }
func NumVal(v any) float64 {
	if f, ok := v.(float64); ok {
		return f
	}
	return 0
}
func Truthy(v any) bool {
	switch x := v.(type) {
	case nil:
		return false
	case bool:
		return x
	case float64:
		return x != 0
	case string:
		return x != ""
	default:
		return true
	}
}

func DecodeToolInput(raw any) any {
	if s, ok := raw.(string); ok {
		if inner, ok := CleanedInner(s); ok {
			return map[string]any{CleanedKey: inner}
		}
		var obj map[string]any
		if json.Unmarshal([]byte(s), &obj) == nil && obj != nil {
			return obj
		}
		return map[string]any{"input": s}
	}
	if m, ok := raw.(map[string]any); ok {
		return m
	}
	if raw == nil {
		return map[string]any{}
	}
	return map[string]any{"input": raw}
}

func FinalizeTranscript(meta TranscriptMeta, turns []Turn) Transcript {
	filtered := turns[:0]
	for _, t := range turns {
		if t.Role == RoleAssistant && len(t.Blocks) == 0 {
			continue
		}
		filtered = append(filtered, t)
	}
	if meta.Title == "" {
		if meta.AITitle != "" {
			meta.Title = meta.AITitle
		} else {
			for _, t := range filtered {
				if t.Role == RoleUser && strings.TrimSpace(t.Text) != "" {
					meta.Title = PrefixRunes(t.Text, 40)
					break
				}
			}
			if meta.Title == "" {
				meta.Title = meta.ID
			}
		}
	}
	return Transcript{Meta: meta, Turns: filtered}
}

// DayStats 封装按天统计桶的创建、消息计数、耗时与 5 元 Token 累加。
type DayStats map[string]DayStat

func (ds DayStats) Touch(ts string) (string, float64, bool) {
	t, ok := ParseTime(ts)
	if !ok {
		return "", 0, false
	}
	ep := float64(t.UnixNano()) / 1e9
	day := LocalDay(ep)
	st := ds[day]
	if st.K == nil {
		st.K = map[string][]float64{}
	}
	if st.A == 0 || ep < st.A {
		st.A = ep
	}
	if ep > st.B {
		st.B = ep
	}
	ds[day] = st
	return day, ep, true
}

func (ds DayStats) AddMessage(day string) {
	st := ds[day]
	st.M++
	ds[day] = st
}

func (ds DayStats) AddDuration(day string, ms float64) {
	if ms <= 0 {
		return
	}
	st := ds[day]
	st.MS += ms
	if ms > st.LG {
		st.LG = ms
	}
	ds[day] = st
}

func (ds DayStats) AddTokens(day, model string, in, out, cacheRead, w5, w1 float64) {
	if model == "" {
		model = "?"
	}
	st := ds[day]
	cur := st.K[model]
	if len(cur) != 5 {
		cur = make([]float64, 5)
	}
	cur[0] += in
	cur[1] += out
	cur[2] += cacheRead
	cur[3] += w5
	cur[4] += w1
	st.K[model] = cur
	ds[day] = st
}

func IsFileActive(path string) bool {
	st, err := os.Stat(path)
	return err == nil && time.Since(st.ModTime()) < 120*time.Second
}

var ValidSessionIDRe = regexp.MustCompile(`^[0-9a-zA-Z_-]{8,64}$`)

func ValidSessionID(id string) bool {
	return ValidSessionIDRe.MatchString(id) && !strings.Contains(id, "..")
}

func ParseTime(ts string) (time.Time, bool) {
	s := strings.TrimSpace(ts)
	if s == "" {
		return time.Time{}, false
	}
	for _, layout := range []string{time.RFC3339Nano, "2006-01-02T15:04:05.999999999", "2006-01-02 15:04:05"} {
		if t, err := time.Parse(layout, s); err == nil {
			return t, true
		}
	}
	return time.Time{}, false
}

func LocalDay(epoch float64) string {
	return time.Unix(int64(epoch), 0).In(time.Local).Format("2006-01-02")
}

func PrefixRunes(s string, n int) string {
	r := []rune(strings.TrimSpace(s))
	if len(r) > n {
		r = r[:n]
	}
	return string(r)
}

func AllowedImageMIME(mime string) bool {
	switch strings.ToLower(strings.TrimSpace(mime)) {
	case "image/png", "image/jpeg", "image/jpg", "image/gif", "image/webp", "image/bmp", "image/heic":
		return true
	default:
		return false
	}
}

func ImageSize(data []byte) (int, int) {
	if len(data) > 65536 {
		data = data[:65536]
	}
	if len(data) >= 24 && string(data[:4]) == "\x89PNG" {
		return int(binary.BigEndian.Uint32(data[16:20])), int(binary.BigEndian.Uint32(data[20:24]))
	}
	if len(data) >= 10 && string(data[:4]) == "GIF8" {
		return int(binary.LittleEndian.Uint16(data[6:8])), int(binary.LittleEndian.Uint16(data[8:10]))
	}
	if len(data) >= 30 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		switch string(data[12:16]) {
		case "VP8X":
			return 1 + (int(data[24]) | int(data[25])<<8 | int(data[26])<<16), 1 + (int(data[27]) | int(data[28])<<8 | int(data[29])<<16)
		case "VP8L":
			if data[20] == 0x2F {
				b := binary.LittleEndian.Uint32(data[21:25])
				return int(b&0x3FFF) + 1, int((b>>14)&0x3FFF) + 1
			}
		case "VP8 ":
			if data[23] == 0x9D && data[24] == 0x01 && data[25] == 0x2A {
				return int(binary.LittleEndian.Uint16(data[26:28])) & 0x3FFF, int(binary.LittleEndian.Uint16(data[28:30])) & 0x3FFF
			}
		}
	}
	if len(data) >= 4 && data[0] == 0xFF && data[1] == 0xD8 {
		for i := 2; i+8 < len(data); {
			if data[i] != 0xFF {
				i++
				continue
			}
			for i < len(data) && data[i] == 0xFF {
				i++
			}
			if i >= len(data) {
				break
			}
			m := data[i]
			i++
			if m == 0xD9 || m == 0xDA {
				break
			}
			if m == 0x01 || (m >= 0xD0 && m <= 0xD7) {
				continue
			}
			if i+1 >= len(data) {
				break
			}
			ln := int(binary.BigEndian.Uint16(data[i : i+2]))
			if ln < 2 || i+ln > len(data) {
				break
			}
			if ((m >= 0xC0 && m <= 0xC3) || (m >= 0xC5 && m <= 0xC7) || (m >= 0xC9 && m <= 0xCB) || (m >= 0xCD && m <= 0xCF)) && ln >= 7 {
				return int(binary.BigEndian.Uint16(data[i+5 : i+7])), int(binary.BigEndian.Uint16(data[i+3 : i+5]))
			}
			i += ln
		}
	}
	return 0, 0
}

func decodeBase64Clean(s string) ([]byte, bool) {
	b64 := strings.Map(func(r rune) rune {
		if r == '\n' || r == '\r' || r == ' ' || r == '\t' {
			return -1
		}
		return r
	}, s)
	d, err := base64.StdEncoding.DecodeString(b64)
	return d, err == nil && len(d) > 0
}

func DecodeDataURLImage(raw, id string) *Media {
	if !strings.HasPrefix(raw, "data:image/") {
		return nil
	}
	comma := strings.IndexByte(raw, ',')
	if comma < 0 || !strings.HasSuffix(raw[5:comma], ";base64") {
		return nil
	}
	mime := strings.TrimSuffix(raw[5:comma], ";base64")
	if !AllowedImageMIME(mime) {
		return nil
	}
	data, ok := decodeBase64Clean(raw[comma+1:])
	if !ok {
		return nil
	}
	w, h := ImageSize(data)
	return &Media{ID: id, MIME: mime, Data: data, Width: w, Height: h}
}

// ExtractBase64Images 提取 [{"type":"image","source":{"type":"base64","media_type":"...","data":"..."}}] 光栅图片列表。
func ExtractBase64Images(content any, prefix string) []Media {
	list, ok := content.([]any)
	if !ok {
		return nil
	}
	var out []Media
	for i, it := range list {
		b, ok := it.(map[string]any)
		if !ok || StrVal(b["type"]) != "image" {
			continue
		}
		src, _ := b["source"].(map[string]any)
		if src == nil || StrVal(src["type"]) != "base64" {
			continue
		}
		mime := StrVal(src["media_type"])
		if mime == "" {
			mime = "image/png"
		}
		if !AllowedImageMIME(mime) {
			continue
		}
		if data, ok := decodeBase64Clean(StrVal(src["data"])); ok {
			w, h := ImageSize(data)
			out = append(out, Media{ID: fmt.Sprintf("%s-%d", prefix, i), MIME: mime, Data: data, Width: w, Height: h})
		}
	}
	return out
}

func FileStampOf(path string) (FileStamp, bool) {
	st, err := os.Stat(path)
	if err != nil || !st.Mode().IsRegular() {
		return FileStamp{}, false
	}
	return FileStamp{Size: st.Size(), Mtime: float64(st.ModTime().UnixNano()) / 1e9}, true
}

func FormatResumeCommand(resumePrefix, cwd, sessionID string) string {
	quote := func(s string) string { return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'" }
	safeID := strings.TrimSpace(sessionID)
	if strings.TrimSpace(cwd) == "" {
		return fmt.Sprintf("%s %s", resumePrefix, quote(safeID))
	}
	return fmt.Sprintf("cd %s && %s %s", quote(cwd), resumePrefix, quote(safeID))
}

// ResolveHome 返回显式覆盖的用户主目录，依次取非空候选，最后回落 os.UserHomeDir。
func ResolveHome(overrides ...string) string {
	for _, s := range overrides {
		if s != "" {
			return s
		}
	}
	h, _ := os.UserHomeDir()
	return h
}

// FinalizeMeta 统一补齐会话标题兜底（Title -> AITitle -> firstUser -> SID）与空会话标记。
func FinalizeMeta(m *SessionMeta, firstUser string, hasAI bool) {
	if m.Title == "" {
		if m.AITitle != "" {
			m.Title = m.AITitle
		} else if firstUser != "" {
			m.Title = firstUser
		} else {
			m.Title = m.SID
		}
	}
	if firstUser == "" && !hasAI {
		m.Empty = true
	}
}

// MatchCWD 判断给定工作目录是否命中目标目录或其子目录前缀。
func MatchCWD(cwd, from, fromPrefix string) bool {
	if cwd == "" {
		return false
	}
	r := osutil.ResolvePath(cwd)
	return r == from || strings.HasPrefix(r, fromPrefix)
}
