package antigravity

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"github.com/cyanext/echo/internal/jsonl"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
	"github.com/cyanext/echo/internal/sqlite"
	"github.com/klauspost/compress/zstd"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// --- step_type=132 大载荷瘦身 + SQLite & zstd 压缩 ---

type pbField struct {
	num, wireType int
	varint        uint64
	raw           []byte
}

func readVarint(b []byte, i *int) (uint64, bool) {
	var v uint64
	var shift uint
	for *i < len(b) {
		x := b[*i]
		*i++
		v |= uint64(x&0x7F) << shift
		if x&0x80 == 0 {
			return v, true
		}
		if shift += 7; shift >= 64 {
			return 0, false
		}
	}
	return 0, false
}

func parsePBFields(b []byte) ([]pbField, bool) {
	if len(b) == 0 {
		return nil, false
	}
	var out []pbField
	for i := 0; i < len(b); {
		tag, ok := readVarint(b, &i)
		if !ok {
			return nil, false
		}
		fn, wt := tag>>3, int(tag&7)
		if fn < 1 || fn > 536870911 {
			return nil, false
		}
		switch wt {
		case 0:
			v, ok := readVarint(b, &i)
			if !ok {
				return nil, false
			}
			out = append(out, pbField{num: int(fn), wireType: 0, varint: v})
		case 1:
			if i+8 > len(b) {
				return nil, false
			}
			out, i = append(out, pbField{num: int(fn), wireType: 1, raw: append([]byte(nil), b[i:i+8]...)}), i+8
		case 2:
			ln, ok := readVarint(b, &i)
			if !ok || ln > uint64(len(b)-i) {
				return nil, false
			}
			n := int(ln)
			out, i = append(out, pbField{num: int(fn), wireType: 2, raw: append([]byte(nil), b[i:i+n]...)}), i+n
		case 5:
			if i+4 > len(b) {
				return nil, false
			}
			out, i = append(out, pbField{num: int(fn), wireType: 5, raw: append([]byte(nil), b[i:i+4]...)}), i+4
		default:
			return nil, false
		}
	}
	return out, true
}

func appendVarint(out *[]byte, v uint64) {
	for {
		b := byte(v & 0x7F)
		if v >>= 7; v != 0 {
			*out = append(*out, b|0x80)
		} else {
			*out = append(*out, b)
			return
		}
	}
}

func encodePBFields(fields []pbField) []byte {
	var out []byte
	for _, f := range fields {
		appendVarint(&out, (uint64(f.num)<<3)|uint64(f.wireType))
		switch f.wireType {
		case 0:
			appendVarint(&out, f.varint)
		case 1, 5:
			out = append(out, f.raw...)
		case 2:
			appendVarint(&out, uint64(len(f.raw)))
			out = append(out, f.raw...)
		}
	}
	return out
}

func slimBigText(raw []byte, kind string, asJSON bool) ([]byte, bool) {
	if len(raw) <= bigThreshold {
		return raw, false
	}
	ph := provider.Placeholder(kind, len(raw))
	if asJSON {
		return []byte(fmt.Sprintf(`{"_cleaned":%s}`, jsonl.JSONString(ph))), true
	}
	return []byte(ph), true
}

// SlimType132 对 step_type=132（工具调用步骤）做大载荷瘦身（保留 call_id/工具名/状态，去截图与超大 diff）。
func SlimType132(data []byte) ([]byte, bool) {
	top, ok := parsePBFields(data)
	if !ok {
		return data, false
	}
	changed := false
	for i := range top {
		f := &top[i]
		if f.num == 5 && f.wireType == 2 {
			f5, ok := parsePBFields(f.raw)
			if !ok {
				continue
			}
			c5 := false
			for j := range f5 {
				if f5[j].num == 4 && f5[j].wireType == 2 {
					if tc, ok := parsePBFields(f5[j].raw); ok {
						ctc := false
						for k := range tc {
							if tc[k].num == 3 && tc[k].wireType == 2 {
								if nb, c := slimBigText(tc[k].raw, "工具参数", true); c {
									tc[k].raw, ctc = nb, true
								}
							}
						}
						if ctc {
							f5[j].raw, c5 = encodePBFields(tc), true
						}
					}
				}
			}
			if c5 {
				f.raw, changed = encodePBFields(f5), true
			}
		} else if f.num == 140 && f.wireType == 2 {
			f140, ok := parsePBFields(f.raw)
			if !ok {
				continue
			}
			c140 := false
			for j := range f140 {
				if f140[j].num == 1 && f140[j].wireType == 2 {
					if kv, ok := parsePBFields(f140[j].raw); ok {
						ckv := false
						for k := range kv {
							if kv[k].num == 2 && kv[k].wireType == 2 {
								if nb, c := slimBigText(kv[k].raw, "工具参数", false); c {
									kv[k].raw, ckv = nb, true
								}
							}
						}
						if ckv {
							f140[j].raw, c140 = encodePBFields(kv), true
						}
					}
				} else if f140[j].num == 2 && f140[j].wireType == 2 {
					res, ok := parsePBFields(f140[j].raw)
					if !ok {
						continue
					}
					var nres []pbField
					cres := false
					for _, rf := range res {
						if (rf.num == 4 && rf.wireType == 2) || (rf.num == 6 && rf.wireType == 2 && len(rf.raw) > bigThreshold) {
							cres = true
							continue
						}
						if rf.num == 1 && rf.wireType == 2 {
							if nb, c := slimBigText(rf.raw, "工具结果", false); c {
								rf.raw, cres = nb, true
							}
						}
						nres = append(nres, rf)
					}
					if cres {
						f140[j].raw, c140 = encodePBFields(nres), true
					}
				}
			}
			if c140 {
				f.raw, changed = encodePBFields(f140), true
			}
		}
	}
	if !changed {
		return data, false
	}
	return encodePBFields(top), true
}

func ProcessStepPayload(stepType int, payload []byte) ([]byte, bool) {
	if stepType == 132 {
		return SlimType132(payload)
	}
	return payload, false
}

func compressZstd(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		return err
	}
	tmp := filepath.Join(filepath.Dir(dst), fmt.Sprintf(".%s.%d.zst-tmp", filepath.Base(dst), time.Now().UnixNano()))
	out, err := os.OpenFile(tmp, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	enc, err := zstd.NewWriter(out)
	if err != nil {
		out.Close()
		_ = os.Remove(tmp)
		return err
	}
	_, err = io.Copy(enc, in)
	if cErr := enc.Close(); err == nil {
		err = cErr
	}
	if err == nil {
		err = out.Sync()
	}
	if cErr := out.Close(); err == nil {
		err = cErr
	}
	if err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return osutil.AtomicRename(tmp, dst)
}

func decompressZstd(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	dec, err := zstd.NewReader(in)
	if err != nil {
		return err
	}
	defer dec.Close()
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	_, err = io.Copy(out, dec)
	if err == nil {
		err = out.Sync()
	}
	if cErr := out.Close(); err == nil {
		err = cErr
	}
	return err
}

func (p *Provider) SlimAndCompressDB(srcDB, dstZst string) error {
	return SlimAndCompressDBWithTimeout(srcDB, dstZst, defaultBusyLimit)
}

func SlimAndCompressDBWithTimeout(srcDB, dstZst string, limit time.Duration) error {
	if limit <= 0 {
		limit = defaultBusyLimit
	}
	ctx, cancel := context.WithTimeout(context.Background(), limit)
	defer cancel()

	workDir := filepath.Dir(dstZst)
	if err := os.MkdirAll(workDir, 0o755); err != nil {
		return err
	}
	workDB := filepath.Join(workDir, fmt.Sprintf(".%d.agy-work.db", time.Now().UnixNano()))
	defer func() {
		for _, sfx := range []string{"", "-wal", "-shm"} {
			_ = os.Remove(workDB + sfx)
		}
	}()

	err := sqlite.RetryBusy(ctx, defaultBusyMaxTry, func() error {
		_ = os.Remove(workDB)
		src, err := sqlite.Open(srcDB, sqlite.OpenOptions{ReadOnly: true})
		if err != nil {
			return err
		}
		defer src.Close()
		return sqlite.VacuumInto(ctx, src, workDB)
	})
	if err != nil {
		return fmt.Errorf("快照对话库失败（数据库繁忙，留待下轮重试）：%w", err)
	}

	err = sqlite.RetryBusy(ctx, defaultBusyMaxTry, func() error {
		db, err := sqlite.Open(workDB, sqlite.OpenOptions{})
		if err != nil {
			return err
		}
		defer db.Close()
		tables := map[string]bool{}
		if rows, err := db.QueryContext(ctx, "SELECT name FROM sqlite_master WHERE type = 'table'"); err == nil {
			for rows.Next() {
				var name string
				if rows.Scan(&name) == nil {
					tables[name] = true
				}
			}
			rows.Close()
		}
		if err := sqlite.ImmediateTx(ctx, db, func(q sqlite.ExecQuerier) error {
			for _, tbl := range []string{"gen_metadata", "executor_metadata"} {
				if tables[tbl] {
					if _, err := q.ExecContext(ctx, "DELETE FROM "+tbl); err != nil {
						return err
					}
				}
			}
			if tables["steps"] {
				type upd struct {
					idx  int
					blob []byte
				}
				var updates []upd
				sRows, err := q.QueryContext(ctx, "SELECT idx, step_type, step_payload FROM steps WHERE step_type = 132 AND step_payload IS NOT NULL")
				if err != nil {
					return err
				}
				for sRows.Next() {
					var idx, st int
					var blob []byte
					if sRows.Scan(&idx, &st, &blob) == nil && len(blob) > 0 {
						if outBlob, changed := ProcessStepPayload(st, blob); changed {
							updates = append(updates, upd{idx: idx, blob: outBlob})
						}
					}
				}
				sRows.Close()
				if len(updates) > 0 {
					stmt, err := q.PrepareContext(ctx, "UPDATE steps SET step_payload = ? WHERE idx = ?")
					if err != nil {
						return err
					}
					defer stmt.Close()
					for _, u := range updates {
						if _, err := stmt.ExecContext(ctx, u.blob, u.idx); err != nil {
							return err
						}
					}
				}
			}
			return nil
		}); err != nil {
			return err
		}
		if _, err := db.ExecContext(ctx, "PRAGMA journal_mode = DELETE;"); err != nil {
			return err
		}
		_, err = db.ExecContext(ctx, "VACUUM;")
		return err
	})
	if err != nil {
		return err
	}
	return compressZstd(workDB, dstZst)
}

// --- 恢复与只读删除边界 ---

func (p *Provider) MessageIDs(path string) (map[string]bool, error) {
	ids := map[string]bool{}
	if strings.HasSuffix(path, ".db") {
		db, err := sqlite.Open(path, sqlite.OpenOptions{ReadOnly: true})
		if err != nil {
			return nil, err
		}
		defer db.Close()
		rows, err := db.Query("SELECT idx FROM steps WHERE step_type IN (14, 15, 23)")
		if err != nil {
			return nil, err
		}
		defer rows.Close()
		for rows.Next() {
			var idx int
			if rows.Scan(&idx) == nil {
				ids["step:"+strconv.Itoa(idx)] = true
			}
		}
		return ids, rows.Err()
	}
	steps, err := loadSteps(path)
	if err != nil {
		return nil, err
	}
	for _, s := range steps {
		t := provider.StrVal(s.dict["type"])
		if t == "USER_INPUT" || t == "PLANNER_RESPONSE" || t == "CHECKPOINT" {
			ids["step:"+strconv.Itoa(s.step)] = true
		}
	}
	return ids, nil
}

func backupDBPathFor(s provider.Session) string {
	return filepath.Join(filepath.Dir(filepath.Dir(s.Path)), "conversations", s.SessionID+".db.zst")
}

func stageAgyDB(srcZst, destDir, id string) (string, error) {
	if _, err := os.Stat(srcZst); err != nil {
		return "", errors.New("此 Antigravity 会话的数据库尚未备份，请先备份一次后再恢复")
	}
	if err := os.MkdirAll(destDir, 0o755); err != nil {
		return "", err
	}
	tmp := filepath.Join(destDir, "."+id+".db.echo-tmp")
	_ = os.Remove(tmp)
	if err := decompressZstd(srcZst, tmp); err != nil {
		_ = os.Remove(tmp)
		return "", err
	}
	if st, err := os.Stat(tmp); err != nil || st.Size() == 0 {
		_ = os.Remove(tmp)
		return "", errors.New("解压会话数据库失败，请重试")
	}
	db, err := sqlite.Open(tmp, sqlite.OpenOptions{ReadOnly: true, Immutable: true})
	if err != nil {
		_ = os.Remove(tmp)
		return "", err
	}
	var res string
	err = db.QueryRow("PRAGMA quick_check").Scan(&res)
	db.Close()
	if err != nil || strings.ToLower(strings.TrimSpace(res)) != "ok" {
		_ = os.Remove(tmp)
		return "", errors.New("解压后的会话数据库不完整，请重试")
	}
	return tmp, nil
}

func isDBActive(dbPath string) bool {
	return provider.IsFileActive(dbPath) || provider.IsFileActive(dbPath+"-wal")
}

func (p *Provider) restoreOriginDir(sid string) string {
	for _, r := range p.allOrigins() {
		if _, err := os.Stat(filepath.Join(r, "brain", sid)); err == nil {
			return r
		}
	}
	for _, r := range p.allOrigins() {
		if _, err := os.Stat(filepath.Join(r, "conversations")); err == nil {
			return r
		}
		if _, err := os.Stat(filepath.Join(r, "brain")); err == nil {
			return r
		}
	}
	return p.OriginDir()
}

func (p *Provider) RestoreToLocal(s provider.Session, _ string, now time.Time) (string, error) {
	if !provider.ValidSessionID(s.SessionID) {
		return "", fmt.Errorf("非法的会话编号：%q", s.SessionID)
	}
	if u := p.ExistingDB(s.SessionID); u != "" {
		return "", fmt.Errorf("本机已有此会话（%s），不再新写一份", filepath.Base(u))
	}
	dest, err := osutil.SafeJoin(p.restoreOriginDir(s.SessionID), "conversations", s.SessionID+".db")
	if err != nil {
		return "", err
	}
	tmp, err := stageAgyDB(backupDBPathFor(s), filepath.Dir(dest), s.SessionID)
	if err != nil {
		return "", err
	}
	if err := os.Rename(tmp, dest); err != nil {
		_ = os.Remove(tmp)
		return "", err
	}
	_ = os.Chtimes(dest, now, now)
	return dest, nil
}

func (p *Provider) ReplaceLocal(s provider.Session, localPath string, trashFn osutil.TrashFunc, now time.Time) (string, error) {
	if !provider.ValidSessionID(s.SessionID) {
		return "", fmt.Errorf("非法的会话编号：%q", s.SessionID)
	}
	target := localPath
	if target == "" || !strings.HasSuffix(target, ".db") {
		if target = p.ExistingDB(s.SessionID); target == "" {
			var err error
			if target, err = osutil.SafeJoin(p.restoreOriginDir(s.SessionID), "conversations", s.SessionID+".db"); err != nil {
				return "", err
			}
		}
	}
	if isDBActive(target) {
		return "", errors.New("此会话 2 分钟内还有写入，请稍后再恢复")
	}
	tmp, err := stageAgyDB(backupDBPathFor(s), filepath.Dir(target), s.SessionID)
	if err != nil {
		return "", err
	}
	if trashFn == nil {
		trashFn = osutil.MoveToTrash
	}
	if _, err := osutil.ReplaceWithRollback(tmp, target, trashFn); err != nil {
		_ = os.Remove(tmp)
		return "", err
	}
	for _, sfx := range []string{"-wal", "-shm"} {
		if _, err := os.Stat(target + sfx); err == nil {
			_, _ = trashFn(target + sfx)
		}
	}
	_ = os.Chtimes(target, now, now)
	return target, nil
}

func (p *Provider) DeletePaths(s provider.Session, _ string, isMine bool) provider.DeletePaths {
	var rec string
	if isMine {
		rec = filepath.Join(filepath.Dir(filepath.Dir(s.Path)), "备份记录.json")
	}
	return provider.DeletePaths{
		Original: "", Backup: s.Path, Record: rec,
		Rel:          "brain/" + s.SessionID + "/.system_generated/logs/transcript_full.jsonl",
		ExtraBackups: []string{backupDBPathFor(s)},
		RelPrefixes:  []string{"conversations/" + s.SessionID + ".db", "brain/" + s.SessionID + "/"},
	}
}

// ClassifyStorageLine 快速粗分类 Antigravity 单行内容，用于设置「存储」页按类型占用条统计。
func (p *Provider) ClassifyStorageLine(b []byte) (string, bool) {
	switch {
	case bytes.Contains(b, []byte(`"type":"TOOL_RESULT"`)):
		return "toolResult", false
	case bytes.Contains(b, []byte(`"type":"TOOL_CALL"`)), bytes.Contains(b, []byte(`"tool_calls"`)):
		return "toolUse", false
	case bytes.Contains(b, []byte(`"thinking"`)):
		return "thinking", false
	case bytes.Contains(b, []byte(`"type":"USER_INPUT"`)), bytes.Contains(b, []byte(`"type":"PLANNER_RESPONSE"`)):
		return "message", true
	default:
		return "system", false
	}
}
