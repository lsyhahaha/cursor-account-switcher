package main

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"html/template"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

type profile struct {
	Product, Email, ID string
}

func main() {
	config, err := os.UserConfigDir()
	if err != nil {
		log.Fatal(err)
	}
	root := filepath.Join(config, "Duorou Account Switcher", "Profiles")
	if err := os.MkdirAll(root, 0700); err != nil {
		log.Fatal(err)
	}
	token := randomID()
	mux := http.NewServeMux()
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		log.Fatal(err)
	}
	address := listener.Addr().String()
	base := "/" + token + "/"
	mux.HandleFunc(base, func(w http.ResponseWriter, r *http.Request) {
		if r.Host != address || r.URL.Path != base {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'")
		if r.Method == http.MethodPost {
			r.Body = http.MaxBytesReader(w, r.Body, 4096)
			if r.ParseForm() != nil || r.Form.Get("nonce") != token {
				http.Error(w, "无效请求", http.StatusBadRequest)
				return
			}
			if err := handle(root, r); err != nil {
				http.Error(w, err.Error(), http.StatusBadRequest)
				return
			}
			http.Redirect(w, r, base, http.StatusSeeOther)
			return
		}
		if r.Method != http.MethodGet {
			http.Error(w, "Method not allowed", 405)
			return
		}
		profiles, err := readProfiles(root)
		if err != nil {
			http.Error(w, "无法读取本机配置", 500)
			return
		}
		_ = page.Execute(w, struct {
			Token    string
			Profiles []profile
		}{token, profiles})
	})
	server := &http.Server{Handler: mux, ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 10 * time.Second, WriteTimeout: 15 * time.Second}
	url := "http://" + address + base
	// The URL components are generated locally and contain only ASCII host, port, and hex.
	if err := exec.Command("rundll32.exe", "url.dll,FileProtocolHandler", url).Start(); err != nil {
		log.Print(err)
	}
	log.Print(url)
	log.Fatal(server.Serve(listener))
}

func randomID() string {
	var b [16]byte
	if _, err := io.ReadFull(rand.Reader, b[:]); err != nil {
		panic(err)
	}
	return hex.EncodeToString(b[:])
}

func readProfiles(root string) ([]profile, error) {
	var result []profile
	for _, product := range []string{"cursor", "codex"} {
		entries, err := os.ReadDir(filepath.Join(root, product))
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return nil, err
		}
		for _, entry := range entries {
			id := entry.Name()
			decoded, err := hex.DecodeString(id)
			if err != nil || len(decoded) != 16 || !entry.IsDir() {
				continue
			}
			data, err := os.ReadFile(filepath.Join(root, product, id, "label"))
			if err == nil {
				result = append(result, profile{product, string(data), id})
			}
		}
	}
	return result, nil
}

func handle(root string, r *http.Request) error {
	product := r.Form.Get("product")
	if product != "cursor" && product != "codex" {
		return errors.New("未知产品")
	}
	switch r.Form.Get("action") {
	case "add":
		email := strings.TrimSpace(r.Form.Get("email"))
		if len(email) > 254 || strings.Count(email, "@") != 1 || strings.ContainsAny(email, " \r\n\t") || strings.HasPrefix(email, "@") || strings.HasSuffix(email, "@") {
			return errors.New("请输入有效邮箱作为配置标签")
		}
		profiles, err := readProfiles(root)
		if err != nil {
			return err
		}
		for _, p := range profiles {
			if p.Product == product && strings.EqualFold(p.Email, email) {
				return errors.New("该产品已有同邮箱配置")
			}
		}
		dir := filepath.Join(root, product, randomID())
		if err := os.MkdirAll(dir, 0700); err != nil {
			return err
		}
		return os.WriteFile(filepath.Join(dir, "label"), []byte(email), 0600)
	case "open":
		id := r.Form.Get("id")
		decoded, err := hex.DecodeString(id)
		if err != nil || len(decoded) != 16 {
			return errors.New("无效配置")
		}
		dir := filepath.Join(root, product, id)
		if _, err := os.Stat(filepath.Join(dir, "label")); err != nil {
			return errors.New("找不到配置")
		}
		return launchProfile(product, dir)
	default:
		return errors.New("未知操作")
	}
}

var page = template.Must(template.New("accounts").Parse(`<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Cursor 和 Codex 账号</title><style>
*{box-sizing:border-box}body{background:#f3f5fa;color:#17213a;font:15px system-ui,sans-serif;margin:0}main{max-width:720px;margin:64px auto;padding:0 22px}h1{font-size:32px;margin:0 0 8px}p{color:#526079;line-height:1.65}section,article{background:white;border:1px solid #dbe1ee;border-radius:15px;padding:18px;margin:12px 0}article,form{display:flex;align-items:center;gap:12px;flex-wrap:wrap}article form{margin-left:auto}strong{overflow-wrap:anywhere}small{color:#526079}input,select,button{border:1px solid #cdd5e7;border-radius:8px;padding:9px;font:inherit}input{flex:1;min-width:130px}button{background:#344ac0;color:white;border:0;cursor:pointer}button:focus-visible,input:focus-visible,select:focus-visible{outline:3px solid #8ba5ff}
</style><main><h1>Cursor 和 Codex 账号</h1><p>Windows 本机配置。邮箱用于识别配置；第一次打开时请通过对应客户端登录。</p>
<section><form method="post"><input type="hidden" name="nonce" value="{{.Token}}"><input type="hidden" name="action" value="add"><select name="product" aria-label="产品"><option value="cursor">Cursor</option><option value="codex">Codex CLI</option></select><input name="email" type="email" placeholder="账号邮箱" aria-label="账号邮箱" required><button>添加配置</button></form></section>
{{range .Profiles}}<article><div><small>{{if eq .Product "cursor"}}Cursor{{else}}Codex CLI{{end}}</small><br><strong>{{.Email}}</strong></div><form method="post"><input type="hidden" name="nonce" value="{{$.Token}}"><input type="hidden" name="action" value="open"><input type="hidden" name="product" value="{{.Product}}"><input type="hidden" name="id" value="{{.ID}}"><button>打开配置</button></form></article>{{else}}<p>还没有配置。</p>{{end}}</main></html>`))
