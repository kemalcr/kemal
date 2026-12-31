// Local HTTP/1.1 load generator for server.cr. Run with go run benchmark/load.go -addr 127.0.0.1:PORT.
package main

import (
	"bufio"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"sort"
	"strings"
	"sync"
	"time"
)

func main() {
	addr := flag.String("addr", "", "loopback server address")
	connections := flag.Int("connections", 16, "keep-alive connections")
	depth := flag.Int("depth", 4, "requests sent per batch")
	requests := flag.Int("requests", 200000, "total measured requests, rounded down to full batches")
	flag.Parse()
	if !strings.HasPrefix(*addr, "127.0.0.1:") || *connections <= 0 || *depth <= 0 || *requests / *connections / *depth < 1 {
		panic("invalid parameters")
	}
	clients, batchSize := *connections, *depth
	rounds := *requests / clients / batchSize
	payload := []byte(strings.Repeat("GET /plain HTTP/1.1\r\nHost: localhost\r\n\r\n", *depth))
	samples := make([]int64, rounds*clients*batchSize)
	ready, finish := sync.WaitGroup{}, sync.WaitGroup{}
	ready.Add(*connections)
	finish.Add(*connections)
	begin := make(chan struct{})
	stop := make(chan struct{})
	// Ramp up connections before timing to avoid overflowing the listen backlog.
	for worker := 0; worker < *connections; worker++ {
		if worker > 0 && worker%16 == 0 {
			time.Sleep(5 * time.Millisecond)
		}
		go func(id int) {
			c, err := net.DialTimeout("tcp", *addr, 5*time.Second)
			if err != nil {
				panic(err)
			}
			defer c.Close()
			if err := c.SetDeadline(time.Now().Add(60 * time.Second)); err != nil {
				panic(err)
			}
			r := bufio.NewReader(c)
			var body [2]byte
			batch := func(offset int) {
				started := time.Now()
				if _, err := c.Write(payload); err != nil {
					panic(err)
				}
				for j := 0; j < *depth; j++ {
					response, err := http.ReadResponse(r, nil)
					if err != nil {
						panic(err)
					}
					if response.StatusCode != 200 || response.ContentLength != 2 || response.Close || response.Header.Get("Content-Type") != "text/html" || response.Header.Get("Date") == "" {
						panic("wrong response headers")
					}
					if _, err = io.ReadFull(response.Body, body[:]); err != nil || string(body[:]) != "OK" {
						panic("wrong response body")
					}
					if err = response.Body.Close(); err != nil {
						panic(err)
					}
					if offset >= 0 {
						samples[offset+j] = time.Since(started).Nanoseconds()
					}
				}
			}
			for i := 0; i < rounds/10+1; i++ {
				batch(-1)
			}
			ready.Done()
			<-begin
			for i := 0; i < rounds; i++ {
				batch((id*rounds + i) * batchSize)
			}
			finish.Done()
			<-stop
		}(worker)
	}
	ready.Wait()
	start := time.Now()
	close(begin)
	finish.Wait()
	elapsed := time.Since(start)
	close(stop)
	sort.Slice(samples, func(i, j int) bool { return samples[i] < samples[j] })
	fmt.Printf("%d %d %d %.1f %.1f %.1f\n", *connections, *depth, len(samples), float64(len(samples))/elapsed.Seconds(), float64(samples[(len(samples)-1)/2])/1000, float64(samples[(len(samples)*99-1)/100])/1000)
}
