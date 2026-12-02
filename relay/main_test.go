package main

import (
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"io"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestAuthenticatedRelay(t *testing.T) {
	data := t.TempDir()
	if err := initialize("127.0.0.1:24443", data); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(filepath.Join(data, "pairing.json"))
	if err != nil {
		t.Fatal(err)
	}
	var code pairingCode
	if err := json.Unmarshal(raw, &code); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(data, "server-key.pem")); err != nil {
		t.Fatal(err)
	}
	if err := initialize("127.0.0.1:24443", data); err == nil {
		t.Fatal("re-initialized server data without consent")
	}
	ca, err := base64.StdEncoding.DecodeString(code.CA)
	if err != nil {
		t.Fatal(err)
	}
	root, err := x509.ParseCertificate(ca)
	if err != nil {
		t.Fatal(err)
	}
	trust := x509.NewCertPool()
	trust.AddCert(root)
	certificate, err := tls.LoadX509KeyPair(
		filepath.Join(data, "server.pem"), filepath.Join(data, "server-key.pem"),
	)
	if err != nil {
		t.Fatal(err)
	}
	broker := broker{token: code.Token, waiting: make(map[string]*host)}
	server, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{
		Certificates: []tls.Certificate{certificate}, MinVersion: tls.VersionTLS13,
	})
	if err != nil {
		t.Fatal(err)
	}
	defer server.Close()
	go func() {
		for {
			conn, err := server.Accept()
			if err != nil {
				return
			}
			go broker.handle(conn)
		}
	}()
	clientConfig := tls.Config{ServerName: "127.0.0.1", RootCAs: trust, MinVersion: tls.VersionTLS13}
	dial := func() net.Conn {
		t.Helper()
		conn, err := tls.Dial("tcp", server.Addr().String(), &clientConfig)
		if err != nil {
			t.Fatal(err)
		}
		if err := conn.SetDeadline(time.Now().Add(3 * time.Second)); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { conn.Close() })
		return conn
	}
	send := func(conn net.Conn, message request) {
		t.Helper()
		if err := writeFrame(conn, message); err != nil {
			t.Fatal(err)
		}
	}
	receive := func(conn net.Conn, status string) response {
		t.Helper()
		var reply response
		if err := readFrame(conn, &reply); err != nil || reply.Status != status {
			t.Fatalf("expected %s, got %+v, %v", status, reply, err)
		}
		return reply
	}
	rejected := dial()
	send(rejected, request{Version: 1, Action: "check", Token: "incorrect"})
	receive(rejected, "denied")
	probe := dial()
	send(probe, request{Version: 1, Action: "check", Token: code.Token})
	receive(probe, "ok")

	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	hash := sha256.Sum256(pub)
	device := hex.EncodeToString(hash[:])
	offline := dial()
	send(offline, request{Version: 1, Action: "join", Token: code.Token, Target: device})
	receive(offline, "offline")

	enroll := request{
		Version: 1, Action: "host", Token: code.Token, Target: device,
		PublicKey: base64.StdEncoding.EncodeToString(pub),
	}
	forged := dial()
	send(forged, enroll)
	receive(forged, "challenge")
	send(forged, request{Signature: base64.StdEncoding.EncodeToString(make([]byte, ed25519.SignatureSize))})
	var rejectedHost response
	if err := readFrame(forged, &rejectedHost); err == nil {
		t.Fatalf("invalid proof was accepted: %+v", rejectedHost)
	}

	host := dial()
	send(host, enroll)
	challenge := receive(host, "challenge")
	nonce, err := base64.StdEncoding.DecodeString(challenge.Nonce)
	if err != nil {
		t.Fatal(err)
	}
	signature := ed25519.Sign(priv, append([]byte(hostChallenge), nonce...))
	send(host, request{Signature: base64.StdEncoding.EncodeToString(signature)})
	receive(host, "ok")

	controller := dial()
	send(controller, request{Version: 1, Action: "join", Token: code.Token, Target: device})
	receive(controller, "ok")
	paired := receive(host, "paired")
	peer, _, err := net.SplitHostPort(paired.Peer)
	if err != nil || peer != "127.0.0.1" {
		t.Fatalf("unexpected controller source %q", paired.Peer)
	}
	for _, pair := range [][2]net.Conn{{controller, host}, {host, controller}} {
		payload := make([]byte, 64_000)
		if _, err := rand.Read(payload); err != nil {
			t.Fatal(err)
		}
		received := make([]byte, len(payload))
		if _, err := pair[0].Write(payload); err != nil {
			t.Fatal(err)
		}
		if _, err := io.ReadFull(pair[1], received); err != nil || !bytes.Equal(received, payload) {
			t.Fatalf("tunnel altered data or failed: %v", err)
		}
	}
}

func TestControlFrameBoundaries(t *testing.T) {
	for _, invalid := range []string{"\x00\x00\x00\x00", "\x00\x01\x00\x00", "\x00\x00\x00\x04{"} {
		if readFrame(bytes.NewBufferString(invalid), new(request)) == nil {
			t.Fatal("accepted invalid frame")
		}
	}
}
