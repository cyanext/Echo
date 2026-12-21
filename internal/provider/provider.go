// Package provider 定义统一多应用供应商契约、能力矩阵与多机备份扫描。
package provider

import (
	"encoding/json"
	"errors"
	"github.com/cyanext/echo/internal/osutil"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// Source 标识一个 AI 编程工具来源（各适配器自行声明，公共层禁止硬编码具体名称分支）。
type Source string

// CleanedKey 是备份瘦身占位对象里的统一中文键名。
const CleanedKey = "已清理"

// Caps 描述供应商的能力位，公共层仅通过能力位决策。
type Caps struct {
	CanRename           bool   `json:"canRename"`
	CanSyncLocal        bool   `json:"canSyncLocal"`
	CanMoveOrigin       bool   `json:"canMoveOrigin"`
	CanDeleteOrigin     bool   `json:"canDeleteOrigin"`
	CanAutoCleanOrigin  bool   `json:"canAutoCleanOrigin"`
	HasExternalIndex    bool   `json:"hasExternalIndex"`
	SupportsSharedIndex bool   `json:"supportsSharedIndex"`
	IsFallbackDetector  bool   `json:"-"`
	SecondaryClean      bool   `json:"-"`
	SharedMetaRoot      bool   `json:"-"`
	ShortIDLength       int    `json:"shortIdLength"`
	EnvSessionIDKey     string `json:"envSessionIdKey"`
}

type Display struct {
	Title string `json:"title"`
	Icon  string `json:"icon"`
}

type FileStamp struct {
	Size  int64   `json:"size"`
	Mtime float64 `json:"mtime"`
}

type BackupAction string

const (
	ActionSlim  BackupAction = "slim"
	ActionAgyDB BackupAction = "agyDB"
	ActionCopy  BackupAction = "copy"
	ActionSkip  BackupAction = "skip"
)

type BackupItem struct {
	Rel, Path, Out string
	Stamp          FileStamp
	Action         BackupAction
}

type SessionMeta struct {
	SID       string `json:"sid,omitempty"`
	Title     string `json:"title"`
	AITitle   string `json:"aiTitle,omitempty"`
	CWD       string `json:"cwd"`
	GitBranch string `json:"gitBranch,omitempty"`
	Start     string `json:"start"`
	End       string `json:"end"`
	Turns     int    `json:"turns"`
	Empty     bool   `json:"empty,omitempty"`
	Sub       bool   `json:"sub,omitempty"`
}

type ExternalMeta struct {
	Title, CWD string
	Sub        bool
}

type Session struct {
	Path      string      `json:"path"`
	SessionID string      `json:"sessionId"`
	Computer  string      `json:"computer"`
	App       Source      `json:"app"`
	Size      int64       `json:"size"`
	Mtime     float64     `json:"mtime"`
	Meta      SessionMeta `json:"meta"`
	MovedDir  string      `json:"movedDir,omitempty"`
	Merged    string      `json:"merged,omitempty"`
}

func (s Session) ProjectPath() string {
	if s.MovedDir != "" {
		return s.MovedDir
	}
	return s.Meta.CWD
}

func (s Session) DisplayTitle() string { return DisplayTitle(s.Meta.Title, s.SessionID) }

func DisplayTitle(title, sid string) string {
	if t := strings.TrimSpace(title); t != "" && t != sid {
		return t
	}
	if strings.TrimSpace(title) == "" && sid == "" {
		return "未命名会话"
	}
	if strings.TrimSpace(title) == sid {
		return "未命名会话"
	}
	if len(sid) > 8 {
		return sid[:8]
	}
	return sid
}

type Media struct {
	ID     string `json:"id"`
	MIME   string `json:"mime"`
	Data   []byte `json:"-"`
	Width  int    `json:"w,omitempty"`
	Height int    `json:"h,omitempty"`
}

type BlockKind string

const (
	BlockText     BlockKind = "text"
	BlockThinking BlockKind = "thinking"
	BlockTool     BlockKind = "tool"
)

type Block struct {
	Kind    BlockKind `json:"kind"`
	Text    string    `json:"text,omitempty"`
	Cleaned string    `json:"cleaned,omitempty"`
	Name    string    `json:"name,omitempty"`
	Input   any       `json:"input,omitempty"`
	Result  *string   `json:"result,omitempty"`
	IsError bool      `json:"isError,omitempty"`
	Line    int       `json:"line,omitempty"`
	Commit  string    `json:"commit,omitempty"`
	Media   []Media   `json:"-"`
}

type TurnRole string

const (
	RoleUser      TurnRole = "user"
	RoleAssistant TurnRole = "assistant"
	RoleSystem    TurnRole = "system"
	RoleSummary   TurnRole = "summary"
	RoleCommand   TurnRole = "command"
	RoleRecap     TurnRole = "recap"
)

type Turn struct {
	Role    TurnRole `json:"role"`
	TS      string   `json:"ts"`
	Text    string   `json:"text,omitempty"`
	Trigger string   `json:"trigger,omitempty"`
	Blocks  []Block  `json:"blocks,omitempty"`
	Line    int      `json:"line,omitempty"`
	Media   []Media  `json:"-"`
}

type TranscriptMeta struct {
	ID        string `json:"id"`
	Title     string `json:"title"`
	AITitle   string `json:"aiTitle"`
	CWD       string `json:"cwd"`
	GitBranch string `json:"gitBranch"`
	Start     string `json:"start"`
	End       string `json:"end"`
	Computer  string `json:"computer"`
	App       string `json:"app,omitempty"`
	Size      int64  `json:"size,omitempty"`
	Resume    string `json:"resume,omitempty"`
	Model     string `json:"model,omitempty"`
}

type Transcript struct {
	Meta  TranscriptMeta `json:"meta"`
	Turns []Turn         `json:"turns"`
}

type DayStat struct {
	M  int                  `json:"m"`
	MS float64              `json:"ms"`
	LG float64              `json:"lg"`
	K  map[string][]float64 `json:"k"`
	A  float64              `json:"a"`
	B  float64              `json:"b"`
}

type StorageKind string

const (
	StorageMessage    StorageKind = "对话消息"
	StorageToolUse    StorageKind = "工具调用"
	StorageToolResult StorageKind = "工具结果"
	StorageThinking   StorageKind = "思考过程"
	StorageSystem     StorageKind = "系统记录"
)

type RestoreStatus string

const (
	RestoreMissing  RestoreStatus = "missing"
	RestoreNewer    RestoreStatus = "newer"
	RestoreUpToDate RestoreStatus = "upToDate"
	RestoreDiverged RestoreStatus = "diverged"
)

type RestoreState struct {
	Status       RestoreStatus
	Local        string
	Mine, Theirs int
}

type DeletePaths struct {
	Original, Backup, Record, Rel string
	ExtraBackups                  []string
	RelPrefixes                   []string
}

type AutoDeleteCandidate struct {
	Original, Rel string
	Bytes         int64
}

type SharedFileEntry struct {
	Path string
	Size int64
	App  Source
}

// SharedRow 表示进入跨应用共享会话索引 talk 表的单行记录。
type SharedRow struct {
	Off                         int64
	Line                        int
	TS, Kind, Peer, Agent, UUID string
	Text                        string
}

type BackupFile struct {
	Path        string
	Stamp       FileStamp
	Placeholder bool // 为 true 表示仅检测到 .icloud 占位文件，需回退命中缓存
}

type OriginStorageStat struct {
	Sessions int
	Bytes    int64
}

type BackupPolicyLite struct {
	KeepMedia, KeepToolResult int
}

type ProjectMetaPlan struct {
	From, To  string
	Whole     bool
	Conflicts []string
}

// Provider 定义接入一家 AI 编程工具的统一适配器接口（唯一原始格式解析源）。
type Provider interface {
	Source() Source
	Display() Display
	Caps() Caps

	OriginDir() string
	ProtectedPaths(home string) []string
	SessionsFolder() string
	ResumeCommand() string
	IsInstalled() bool
	SkillDir() string

	BackupItems(root string, policy BackupPolicyLite) ([]BackupItem, error)
	IsSessionItem(item BackupItem) bool
	ScanBackupFiles(root string) []BackupFile
	SessionIDFromPath(path string) string
	OriginalPath(s Session) string
	HasLocalResumeFile(s Session) bool
	FindOriginSession(id string) string

	LoadExternalMeta(appDir string) map[string]ExternalMeta
	ExportExternalIndex(root, appDir string) error
	ReadMeta(path string) (SessionMeta, error)
	IsOwnFile(path string) (bool, error)
	ParseConversation(path, computer string) (Transcript, error)

	ReadStats(path string, skip map[string]bool) (map[string]DayStat, map[string]bool, error)
	StorageKind(line []byte) (StorageKind, bool)
	OriginStorage() *OriginStorageStat

	Rename(s Session, title string) error
	MessageIDs(path string) (map[string]bool, error)
	RestoreToLocal(s Session, targetDir string, now time.Time) (string, error)
	ReplaceLocal(s Session, localPath string, trashFn osutil.TrashFunc, now time.Time) (string, error)
	DeletePaths(s Session, original string, isMine bool) DeletePaths
	AfterDeleteOrigin(ids []string) error
	AutoDeleteCandidates(appDir string, days int, now time.Time) []AutoDeleteCandidate
	MoveOriginSessions(list []Session, targetDir string, appBackupDir string) (done []Session, err error)

	ScanSharedFiles() (entries map[string]SharedFileEntry, prefixes []string)
	ReadSharedChunk(path string, fromOffset int64, line0, maxPrevStep int, seen map[string]bool) (rows []SharedRow, done int64, lines int, rewind bool, err error)
}

// DBCompressor 由需要对数据库做瘦身压缩的提供方实现。
type DBCompressor interface {
	SlimAndCompressDB(srcDB, dstZst string) error
}

// SessionOpenChecker 由支持进程级打开态探测的提供方实现。
type SessionOpenChecker interface {
	IsSessionOpen(sessionID string) bool
}

// ProjectMetaMover 由带有按项目路径存储附属记忆/元数据（如 Claude memory/）的提供方实现。
type ProjectMetaMover interface {
	PlanProjectMeta(from, to string) (plans []ProjectMetaPlan, unsure []string)
	MoveProjectMeta(from, to string) (moved int, conflicts []string, err error)
}

// OriginSessionScanner 由支持扫描本机尚未备份原会话（按工作目录匹配）的提供方实现。
type OriginSessionScanner interface {
	ScanOriginByCWD(from, fromPrefix, myComputer string) []Session
}

// MetaCache 抽象按文件路径持久化缓存 SessionMeta 的存储（由 index.cache 实现）。
type MetaCache interface {
	LoadMetaCache() map[string]string
	SaveMetaCache(dirty map[string]string)
}

type cachedMetaEntry struct {
	Size  int64       `json:"size"`
	Mtime float64     `json:"mtime"`
	Meta  SessionMeta `json:"meta"`
}

type Registry struct {
	list []Provider
	byID map[Source]Provider
}

func NewRegistry(providers ...Provider) *Registry {
	r := &Registry{byID: make(map[Source]Provider, len(providers))}
	for _, p := range providers {
		if p != nil {
			if _, dup := r.byID[p.Source()]; !dup {
				r.list = append(r.list, p)
				r.byID[p.Source()] = p
			}
		}
	}
	return r
}

func (r *Registry) All() []Provider {
	if r == nil {
		return nil
	}
	out := make([]Provider, len(r.list))
	copy(out, r.list)
	return out
}

func (r *Registry) Get(src Source) (Provider, bool) {
	if r == nil {
		return nil, false
	}
	p, ok := r.byID[src]
	return p, ok
}

func (r *Registry) DefaultSource() string {
	if r == nil || len(r.list) == 0 {
		return ""
	}
	return string(r.list[0].Source())
}

// SharedMetaRoot 返回声明了 SharedMetaRoot 能力的提供方标准根目录（保持未展开软链，与跨应用共享索引协议对齐）。
func (r *Registry) SharedMetaRoot() string {
	if r == nil {
		return ""
	}
	for _, p := range r.list {
		if p.Caps().SharedMetaRoot {
			if dir := p.OriginDir(); dir != "" {
				return filepath.Clean(dir)
			}
		}
	}
	return ""
}

func (r *Registry) Detect(path string) (Provider, error) {
	if r == nil || len(r.list) == 0 {
		return nil, errors.New("未注册任何供应商")
	}
	var fallback Provider
	for _, p := range r.list {
		if p.Caps().IsFallbackDetector {
			fallback = p
			continue
		}
		if ok, err := p.IsOwnFile(path); err == nil && ok {
			return p, nil
		}
	}
	if fallback != nil {
		return fallback, nil
	}
	return r.list[0], nil
}

func (r *Registry) ProtectedPaths(home string) []string {
	var out []string
	for _, p := range r.All() {
		out = append(out, p.ProtectedPaths(home)...)
	}
	return out
}

func IsNonComputerDir(name string) bool {
	return strings.HasPrefix(name, ".") || name == "信箱"
}

// ScanAllBackupsCached 扫描全部备份会话：命中 (size, mtime) 缓存时零文件打开；
// 遇 .icloud 占位或 syscall.EDEADLK 驱逐错误时优先回退历史缓存，并合并多机同会话记录。
func (r *Registry) ScanAllBackupsCached(backupRoot string, cache MetaCache) []Session {
	if r == nil || backupRoot == "" {
		return nil
	}
	compDirs, err := os.ReadDir(backupRoot)
	if err != nil {
		return nil
	}
	var cachedMap map[string]string
	if cache != nil {
		cachedMap = cache.LoadMetaCache()
	}
	dirty := map[string]string{}
	var rawSessions []Session

	for _, cd := range compDirs {
		if !cd.IsDir() || IsNonComputerDir(cd.Name()) {
			continue
		}
		compName := cd.Name()
		compPath := filepath.Join(backupRoot, compName)
		for _, p := range r.list {
			appDir := filepath.Join(compPath, string(p.Source()))
			sessRoot := filepath.Join(appDir, p.SessionsFolder())
			if st, err := os.Stat(sessRoot); err != nil || !st.IsDir() {
				continue
			}
			extMeta := p.LoadExternalMeta(appDir)
			moved := LoadMovedMap(appDir)
			for _, f := range p.ScanBackupFiles(sessRoot) {
				sid := p.SessionIDFromPath(f.Path)
				var meta SessionMeta
				var ce cachedMetaEntry
				hasCache := false
				if cachedMap != nil {
					if raw, ok := cachedMap[f.Path]; ok && json.Unmarshal([]byte(raw), &ce) == nil {
						hasCache = true
					}
				}
				if f.Placeholder {
					if !hasCache {
						continue
					}
					meta = ce.Meta
					f.Stamp = FileStamp{Size: ce.Size, Mtime: ce.Mtime}
				} else if hasCache && ce.Size == f.Stamp.Size && math.Abs(ce.Mtime-f.Stamp.Mtime) < 0.01 {
					meta = ce.Meta
				} else {
					m2, rErr := p.ReadMeta(f.Path)
					if rErr != nil {
						if hasCache && osutil.IsCloudEvicted(rErr) {
							meta = ce.Meta
						} else {
							continue
						}
					} else {
						meta = m2
						if cache != nil {
							if b, mErr := json.Marshal(cachedMetaEntry{Size: f.Stamp.Size, Mtime: f.Stamp.Mtime, Meta: meta}); mErr == nil {
								dirty[f.Path] = string(b)
							}
						}
					}
				}
				if meta.SID == "" {
					meta.SID = sid
				} else {
					sid = meta.SID
				}
				if em, ok := extMeta[sid]; ok {
					// 外部索引标题（Antigravity 标注标题 / Codex 会话名）优先级高于首句提问兜底
					if em.Title != "" {
						meta.Title = em.Title
					}
					if em.CWD != "" && meta.CWD == "" {
						meta.CWD = em.CWD
					}
					if em.Sub {
						meta.Sub = true
					}
				}
				if meta.Empty || meta.Sub {
					continue
				}
				rawSessions = append(rawSessions, Session{
					Path:      f.Path,
					SessionID: sid,
					Computer:  compName,
					App:       p.Source(),
					Size:      f.Stamp.Size,
					Mtime:     f.Stamp.Mtime,
					Meta:      meta,
					MovedDir:  moved[sid],
				})
			}
		}
	}
	if cache != nil && len(dirty) > 0 {
		cache.SaveMetaCache(dirty)
	}
	return mergeMultiComputerSessions(rawSessions)
}

func mergeMultiComputerSessions(list []Session) []Session {
	byKey := map[string][]int{}
	for i, s := range list {
		k := string(s.App) + "|" + s.SessionID
		byKey[k] = append(byKey[k], i)
	}
	drop := map[int]bool{}
	for _, idxs := range byKey {
		if len(idxs) <= 1 {
			continue
		}
		sort.Slice(idxs, func(i, j int) bool {
			a, b := list[idxs[i]], list[idxs[j]]
			if a.Meta.End != b.Meta.End {
				return a.Meta.End > b.Meta.End
			}
			return a.Size > b.Size
		})
		win := idxs[0]
		var others []string
		for _, idx := range idxs[1:] {
			drop[idx] = true
			if list[idx].Computer != list[win].Computer {
				others = append(others, list[idx].Computer)
			}
		}
		if len(others) > 0 {
			list[win].Merged = "也在 " + strings.Join(others, "、") + " 上聊过"
		}
	}
	out := make([]Session, 0, len(list)-len(drop))
	for i, s := range list {
		if !drop[i] {
			out = append(out, s)
		}
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Meta.End != out[j].Meta.End {
			return out[i].Meta.End > out[j].Meta.End
		}
		return out[i].Mtime > out[j].Mtime
	})
	return out
}

// LoadMovedMap 读取指定应用备份目录下的 移动记录.json（兼容扁平 map 与带 version 包装格式）。
func LoadMovedMap(appDir string) map[string]string {
	data, err := os.ReadFile(filepath.Join(appDir, "移动记录.json"))
	if err != nil {
		return map[string]string{}
	}
	var wrapped struct {
		Moves map[string]string `json:"moves"`
	}
	if json.Unmarshal(data, &wrapped) == nil && wrapped.Moves != nil {
		return wrapped.Moves
	}
	var plain map[string]string
	if json.Unmarshal(data, &plain) == nil && plain != nil {
		return plain
	}
	return map[string]string{}
}

// LoadRecordedStamps 读取 <appDir>/备份记录.json 中的 files 映射。
func LoadRecordedStamps(appDir string) map[string]FileStamp {
	var rec struct {
		Files map[string]FileStamp `json:"files"`
	}
	if raw, err := os.ReadFile(filepath.Join(appDir, "备份记录.json")); err == nil {
		_ = json.Unmarshal(raw, &rec)
	}
	return rec.Files
}
