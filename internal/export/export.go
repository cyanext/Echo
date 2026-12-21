// Package export 将单个会话单次序列化为前端渲染 JSON（严格对齐 GET /api/session 契约），
// 支持轮次分页（offset/limit -> totalTurns/hasMore），并限制内嵌图片 MIME 为光栅白名单。
package export

import (
	"os"
	"strings"

	"github.com/cyanext/echo/internal/index"
	"github.com/cyanext/echo/internal/provider"
)

type PicRef struct {
	ID string `json:"id"`
	W  int    `json:"w,omitempty"`
	H  int    `json:"h,omitempty"`
}

type RenderBlock struct {
	Kind    provider.BlockKind `json:"kind"`
	Text    string             `json:"text,omitempty"`
	Cleaned string             `json:"cleaned,omitempty"`
	Name    string             `json:"name,omitempty"`
	Input   any                `json:"input,omitempty"`
	Result  *string            `json:"result,omitempty"`
	IsError bool               `json:"isError,omitempty"`
	Commit  string             `json:"commit,omitempty"`
	Ver     string             `json:"ver,omitempty"`
	Pics    []PicRef           `json:"pics,omitempty"`
}

type RenderTurn struct {
	Role    provider.TurnRole `json:"role"`
	TS      string            `json:"ts"`
	Text    string            `json:"text,omitempty"`
	Trigger string            `json:"trigger,omitempty"`
	Line    int               `json:"line,omitempty"`
	Blocks  []RenderBlock     `json:"blocks,omitempty"`
	Pics    []PicRef          `json:"pics,omitempty"`
}

type TokenSummary struct {
	Input     float64 `json:"input"`
	Output    float64 `json:"output"`
	CacheRead float64 `json:"cacheRead"`
	Total     float64 `json:"total"`
}

// SessionPayload 严格对齐 GET /api/session 返回契约（不含冗余 keyPoints）。
type SessionPayload struct {
	Path           string                  `json:"path"`
	Meta           provider.TranscriptMeta `json:"meta"`
	Turns          []RenderTurn            `json:"turns"`
	Parent         *index.BranchRef        `json:"parent"`
	Branches       []index.BranchRef       `json:"branches"`
	TotalTurns     int                     `json:"totalTurns"`
	HasMore        bool                    `json:"hasMore"`
	Token          TokenSummary            `json:"token"`
	CWD            string                  `json:"cwd"`
	Local          bool                    `json:"local"`
	CanRestore     bool                    `json:"canRestore"`
	HasLocalResume bool                    `json:"hasLocalResume"`
}

type Bundle struct {
	Payload SessionPayload
	Media   map[string]provider.Media
}

func ExportSession(reg *provider.Registry, s provider.Session, myComputer, indexDBPath string) (Bundle, error) {
	return ExportSessionPage(reg, s, myComputer, indexDBPath, 0, 0)
}

func ExportSessionPage(reg *provider.Registry, s provider.Session, myComputer, indexDBPath string, offset, limit int) (Bundle, error) {
	p, ok := reg.Get(s.App)
	if !ok {
		return Bundle{}, nil
	}
	tr, err := p.ParseConversation(s.Path, s.Computer)
	if err != nil {
		return Bundle{}, err
	}
	if s.MovedDir != "" {
		tr.Meta.CWD = s.MovedDir
	}
	if tr.Meta.Title == "" {
		tr.Meta.Title = s.DisplayTitle()
	}
	if tr.Meta.Size == 0 {
		tr.Meta.Size = s.Size
	}
	cwd := s.ProjectPath()
	resumeCWD := ""
	if cwd != "" {
		if st, err := os.Stat(cwd); err == nil && st.IsDir() {
			resumeCWD = cwd
		}
	}
	tr.Meta.Resume = provider.FormatResumeCommand(p.ResumeCommand(), resumeCWD, s.SessionID)

	commits := index.ExtractCommits(tr.Turns, tr.Meta.CWD)
	commitByLine := map[int]string{}
	for _, c := range commits {
		if _, exists := commitByLine[c.Line]; !exists {
			commitByLine[c.Line] = c.Subject
		}
	}

	mediaMap := map[string]provider.Media{}
	collectPics := func(list []provider.Media) []PicRef {
		var refs []PicRef
		for _, m := range list {
			if provider.AllowedImageMIME(m.MIME) && len(m.Data) > 0 {
				mediaMap[m.ID] = m
				refs = append(refs, PicRef{ID: m.ID, W: m.Width, H: m.Height})
			}
		}
		return refs
	}

	allTurns := make([]RenderTurn, 0, len(tr.Turns))
	for _, t := range tr.Turns {
		rt := RenderTurn{
			Role: t.Role, TS: t.TS, Text: t.Text, Trigger: t.Trigger, Line: t.Line, Pics: collectPics(t.Media),
		}
		if t.Role == provider.RoleAssistant {
			rt.Blocks = make([]RenderBlock, 0, len(t.Blocks))
			for _, b := range t.Blocks {
				rb := RenderBlock{
					Kind: b.Kind, Text: b.Text, Cleaned: b.Cleaned, Name: b.Name, Input: b.Input,
					Result: b.Result, IsError: b.IsError, Pics: collectPics(b.Media),
				}
				if b.Kind == provider.BlockTool {
					if subj, ok := commitByLine[b.Line]; ok && !strings.HasPrefix(subj, "Merge") && !strings.HasPrefix(subj, "合并") {
						rb.Commit = subj
						if vk := index.VersionKey(subj); vk != "" {
							rb.Ver = vk
						}
					}
				}
				rt.Blocks = append(rt.Blocks, rb)
			}
		}
		allTurns = append(allTurns, rt)
	}

	totalTurns := len(allTurns)
	pageTurns := allTurns
	hasMore := false
	if offset < 0 {
		offset = 0
	}
	if offset > 0 {
		if offset >= totalTurns {
			pageTurns = []RenderTurn{}
		} else {
			pageTurns = pageTurns[offset:]
		}
	}
	if limit > 0 && len(pageTurns) > limit {
		pageTurns = pageTurns[:limit]
		hasMore = true
	}

	var tok TokenSummary
	if days, _, err := p.ReadStats(s.Path, nil); err == nil {
		for _, d := range days {
			for _, arr := range d.K {
				if len(arr) >= 3 {
					tok.Input += arr[0]
					tok.Output += arr[1]
					tok.CacheRead += arr[2]
				}
			}
		}
		tok.Total = tok.Input + tok.Output + tok.CacheRead
	}

	var parent *index.BranchRef
	var branches []index.BranchRef
	if indexDBPath != "" {
		parent, branches = index.GetBranches(indexDBPath, s.Path)
	}
	if branches == nil {
		branches = []index.BranchRef{}
	}

	hasLocal := p.HasLocalResumeFile(s)
	return Bundle{
		Payload: SessionPayload{
			Path: s.Path, Meta: tr.Meta, Turns: pageTurns, Parent: parent, Branches: branches,
			TotalTurns: totalTurns, HasMore: hasMore, Token: tok, CWD: cwd,
			Local: s.Computer == myComputer && hasLocal, CanRestore: p.Caps().CanSyncLocal, HasLocalResume: hasLocal,
		},
		Media: mediaMap,
	}, nil
}
