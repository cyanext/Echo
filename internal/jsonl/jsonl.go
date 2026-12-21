// Package jsonl 提供无 64KB 截断的大行流式读取、偏移续读与头尾 SHA-256 签名原语。
package jsonl

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"

	"github.com/klauspost/compress/zstd"
)

var ErrStop = errors.New("jsonl: stop")

func EachLine(path string, fromOffset int64, fn func(line []byte) error) error {
	_, err := scanLines(path, fromOffset, false, func(_ int64, line []byte) error { return fn(line) })
	return err
}

func EachCompleteLine(path string, fromOffset int64, fn func(off int64, line []byte) error) (int64, error) {
	return scanLines(path, fromOffset, true, fn)
}

func scanLines(path string, fromOffset int64, completeOnly bool, fn func(off int64, line []byte) error) (int64, error) {
	f, err := os.Open(path)
	if err != nil {
		return fromOffset, err
	}
	defer f.Close()
	var r io.Reader = f
	if strings.HasSuffix(strings.ToLower(path), ".zst") {
		if fromOffset > 0 {
			return 0, errors.New(".zst 不支持偏移续读")
		}
		dec, err := zstd.NewReader(f)
		if err != nil {
			return 0, err
		}
		defer dec.Close()
		r = dec
	} else if fromOffset > 0 {
		if _, err := f.Seek(fromOffset, io.SeekStart); err != nil {
			return fromOffset, err
		}
	}
	buf, off, carry := make([]byte, 2<<20), fromOffset, []byte(nil)
	for {
		n, rerr := r.Read(buf)
		if n > 0 {
			data, start := append(carry, buf[:n]...), 0
			for {
				nl := bytes.IndexByte(data[start:], '\n')
				if nl < 0 {
					break
				}
				line, lo := data[start:start+nl+1], off
				off, start = off+int64(len(line)), start+nl+1
				if err := fn(lo, line); errors.Is(err, ErrStop) {
					return off, nil
				} else if err != nil {
					return off, err
				}
			}
			carry = append(carry[:0], data[start:]...)
		}
		if rerr == io.EOF {
			break
		}
		if rerr != nil {
			return off, rerr
		}
	}
	if !completeOnly && len(carry) > 0 {
		lo := off
		off += int64(len(carry))
		if err := fn(lo, carry); err != nil && !errors.Is(err, ErrStop) {
			return off, err
		}
	}
	return off, nil
}

func TrimLine(line []byte) []byte { return bytes.TrimRight(line, "\r\n") }

func HasAny(b []byte, needles [][]byte) bool {
	for _, nd := range needles {
		if bytes.Contains(b, nd) {
			return true
		}
	}
	return false
}

func JSONString(s string) []byte {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(s)
	return bytes.TrimSuffix(buf.Bytes(), []byte{'\n'})
}

func HeadSHA256(path string, limit int64) string {
	f, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer f.Close()
	buf := make([]byte, min(int64(4096), max(int64(0), limit)))
	k, _ := io.ReadFull(f, buf)
	sum := sha256.Sum256(buf[:k])
	return hex.EncodeToString(sum[:])
}

func Signature(path string, upTo int64) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	if upTo <= 0 {
		st, err := f.Stat()
		if err != nil {
			return "", err
		}
		upTo = st.Size()
	}
	if upTo == 0 {
		return "0:", nil
	}
	var last [1]byte
	if _, err := f.ReadAt(last[:], upTo-1); err != nil || last[0] != '\n' {
		return "", errors.New("文件未以换行结束")
	}
	h := sha256.New()
	for _, seg := range [][2]int64{{0, min(4096, upTo)}, {upTo - min(4096, max(0, upTo-4096)), min(4096, max(0, upTo-4096))}} {
		if seg[1] > 0 {
			b := make([]byte, seg[1])
			if _, err := f.ReadAt(b, seg[0]); err != nil {
				return "", err
			}
			h.Write(b)
		}
	}
	return fmt.Sprintf("%d:%s", upTo, hex.EncodeToString(h.Sum(nil))[:24]), nil
}
