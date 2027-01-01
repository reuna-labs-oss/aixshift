// A test application: answers on :9080 and fetches URLs for its caller.
package main

import (
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"
)

func main() {
	log.SetOutput(os.Stdout)
	hn, _ := os.Hostname()
	log.Printf("started as uid %d gid %d on %s; env GREETING=%q", os.Getuid(), os.Getgid(), hn, os.Getenv("GREETING"))
	c := make(chan os.Signal, 1)
	signal.Notify(c, syscall.SIGTERM)
	go func() { <-c; log.Print("SIGTERM, leaving"); os.Exit(0) }()
	http.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		log.Printf("%s from %s", r.URL.Path, r.RemoteAddr)
		fmt.Fprintf(w, "hello from AIX %s, uid %d, pod %s\n", hn, os.Getuid(), os.Getenv("POD"))
	})
	http.HandleFunc("/file", func(w http.ResponseWriter, r *http.Request) {
		if d := r.URL.Query().Get("write"); d != "" {
			if err := os.WriteFile("/data/file", []byte(d), 0o600); err != nil {
				http.Error(w, err.Error(), 500)
				return
			}
		}
		b, err := os.ReadFile("/data/file")
		fmt.Fprintf(w, "%s %v\n", b, err)
	})
	http.HandleFunc("/lookup", func(w http.ResponseWriter, r *http.Request) {
		a, err := net.LookupHost(r.URL.Query().Get("h"))
		fmt.Fprintln(w, a, err)
	})
	http.HandleFunc("/fetch", func(w http.ResponseWriter, r *http.Request) {
		resp, err := (&http.Client{Timeout: 8 * time.Second}).Get(r.URL.Query().Get("u"))
		if err != nil {
			http.Error(w, err.Error(), 502)
			return
		}
		defer resp.Body.Close()
		fmt.Fprintln(w, resp.Status)
		io.Copy(w, io.LimitReader(resp.Body, 300))
	})
	log.Fatal(http.ListenAndServe(":9080", nil))
}
