// vmagent runs scripts in the AIX test VM for vm.sh. It serves only the VM's
// private link (QEMU forwards 127.0.0.1:17070 to it) and needs the token.
package main

import (
	"archive/tar"
	"crypto/subtle"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

type flushWriter struct{ w http.ResponseWriter }

func (f flushWriter) Write(p []byte) (int, error) {
	n, err := f.w.Write(p)
	f.w.(http.Flusher).Flush()
	return n, err
}

func main() {
	token, err := os.ReadFile(os.Args[1])
	if err != nil {
		panic(err)
	}
	http.HandleFunc("/run", func(w http.ResponseWriter, r *http.Request) {
		if subtle.ConstantTimeCompare([]byte(r.Header.Get("X-Token")), []byte(strings.TrimSpace(string(token)))) != 1 {
			http.Error(w, "no", 403)
			return
		}
		name := filepath.Base(r.URL.Query().Get("name"))
		max, _ := strconv.Atoi(r.URL.Query().Get("max"))
		dir := filepath.Join("/tmp/v", strings.TrimSuffix(name, ".sh"))
		os.MkdirAll(dir, 0o755)
		tr := tar.NewReader(r.Body)
		for {
			h, err := tr.Next()
			if err == io.EOF {
				break
			}
			if err != nil {
				http.Error(w, err.Error(), 400)
				return
			}
			p := filepath.Join(dir, filepath.Clean("/"+h.Name))
			if h.Typeflag == tar.TypeDir {
				os.MkdirAll(p, 0o755)
				continue
			}
			os.MkdirAll(filepath.Dir(p), 0o755)
			os.Remove(p)
			f, err := os.OpenFile(p, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, os.FileMode(h.Mode)&0o777)
			if err != nil {
				http.Error(w, err.Error(), 500)
				return
			}
			_, err = io.Copy(f, tr)
			f.Close()
			if err != nil {
				http.Error(w, err.Error(), 500)
				return
			}
		}
		// Output goes to a file, so that background processes of the script do
		// not keep the request open.
		out, err := os.Create(filepath.Join(dir, "out.txt"))
		if err != nil {
			http.Error(w, err.Error(), 500)
			return
		}
		cmd := exec.Command("/usr/bin/sh", "./"+name)
		cmd.Dir, cmd.Stdout, cmd.Stderr = dir, out, out
		cmd.Env = append(os.Environ(), "HOME=/", "TERM=dumb")
		cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
		if err := cmd.Start(); err != nil {
			http.Error(w, err.Error(), 500)
			return
		}
		done := make(chan error, 1)
		go func() { done <- cmd.Wait() }()
		in, _ := os.Open(out.Name())
		defer in.Close()
		fw := flushWriter{w}
		deadline := time.After(time.Duration(max) * time.Second)
		for {
			select {
			case err := <-done:
				io.Copy(fw, in)
				rc := cmd.ProcessState.ExitCode()
				_ = err
				fmt.Fprintf(fw, "rc=%d\n", rc)
				return
			case <-deadline:
				io.Copy(fw, in)
				syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
				fmt.Fprintf(fw, "vm.sh: killed after %ds\nrc=124\n", max)
				return
			case <-r.Context().Done():
				syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
				return
			case <-time.After(200 * time.Millisecond):
				io.Copy(fw, in)
			}
		}
	})
	panic(http.ListenAndServe(":7070", nil))
}
