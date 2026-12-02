// NearPane Relay pairs two outbound connections. The desktop protocol inside
// the resulting byte stream is authenticated and encrypted by the endpoints.
package main

import (
	"bufio"
	"crypto/ecdsa"
	"crypto/ed25519"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"math/big"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	maxHeader        = 4096
	standbyLease     = 30 * time.Second
	handshakeTimeout = 12 * time.Second
	hostChallenge    = "nearpane-relay-v1-host\x00"
)

var version = "development"

type pairingCode struct {
	Address string `json:"address"`
	Token   string `json:"token"`
	CA      string `json:"ca"`
}

type request struct {
	Version   int    `json:"version"`
	Action    string `json:"action"`
	Token     string `json:"token"`
	Target    string `json:"target"`
	PublicKey string `json:"public_key"`
	Signature string `json:"signature"`
}

type response struct {
	Status string `json:"status"`
	Nonce  string `json:"nonce,omitempty"`
	Peer   string `json:"peer,omitempty"`
}

type host struct {
	conn  net.Conn
	done  chan struct{}
	ready chan bool
}

type broker struct {
	token   string
	mu      sync.Mutex
	waiting map[string]*host
}

func main() {
	public := flag.String("public", "", "First run only: public IP or domain followed by :port (example relay.example.com:24443)")
	listen := flag.String("listen", ":24443", "TCP listen address")
	data := flag.String("data", "nearpane-relay-data", "Directory for the server key and pairing file")
	showVersion := flag.Bool("version", false, "Print the relay version and exit")
	flag.Parse()
	if *showVersion {
		fmt.Println("NearPane Relay " + version)
		return
	}
	if err := run(*public, *listen, *data); err != nil {
		log.Fatal(err)
	}
}

func run(public, listen, data string) error {
	codeFile := filepath.Join(data, "pairing.json")
	codeBytes, err := os.ReadFile(codeFile)
	if errors.Is(err, os.ErrNotExist) && public == "" {
		if info, statErr := os.Stdin.Stat(); statErr == nil && info.Mode()&os.ModeCharDevice != 0 {
			fmt.Print("Public IP or domain with port (example relay.example.com:24443): ")
			line, _ := bufio.NewReader(io.LimitReader(os.Stdin, 512)).ReadString('\n')
			public = strings.TrimSpace(line)
		}
	}
	if errors.Is(err, os.ErrNotExist) && public != "" {
		if err = initialize(public, data); err != nil {
			return err
		}
		codeBytes, err = os.ReadFile(codeFile)
	}
	if err != nil {
		return fmt.Errorf("read pairing data (use -public HOST:PORT on the first run): %w", err)
	}
	var code pairingCode
	if err := json.Unmarshal(codeBytes, &code); err != nil || !fingerprint(code.Token) {
		return errors.New("invalid pairing.json; restore the original relay data")
	}
	if public != "" && public != code.Address {
		return errors.New("this relay was initialized for a different public endpoint; choose a new data directory")
	}
	pair, err := tls.LoadX509KeyPair(filepath.Join(data, "server.pem"), filepath.Join(data, "server-key.pem"))
	if err != nil {
		return err
	}
	listener, err := tls.Listen("tcp", listen, &tls.Config{
		Certificates: []tls.Certificate{pair},
		MinVersion:   tls.VersionTLS13,
	})
	if err != nil {
		return err
	}
	defer listener.Close()
	log.Printf("NearPane Relay %s listening on %s. Import %s on both devices; keep this file private.", version, listener.Addr(), codeFile)
	relay := broker{token: code.Token, waiting: make(map[string]*host)}
	slots := make(chan struct{}, 128)
	for {
		conn, err := listener.Accept()
		if err != nil {
			return err
		}
		select {
		case slots <- struct{}{}:
			go func() {
				defer func() { <-slots }()
				relay.handle(conn)
			}()
		default:
			conn.Close()
		}
	}
}

func (b *broker) handle(conn net.Conn) {
	defer conn.Close()
	if conn.SetDeadline(time.Now().Add(handshakeTimeout)) != nil {
		return
	}
	var message request
	if readFrame(conn, &message) != nil {
		return
	}
	if message.Version != 1 || subtle.ConstantTimeCompare([]byte(message.Token), []byte(b.token)) != 1 {
		_ = writeFrame(conn, response{Status: "denied"})
		return
	}
	switch message.Action {
	case "check":
		_ = writeFrame(conn, response{Status: "ok"})
	case "host":
		if b.proveHost(conn, message) {
			b.offer(conn, message.Target)
		}
	case "join":
		if fingerprint(message.Target) {
			b.join(conn, message.Target)
		}
	default:
		_ = writeFrame(conn, response{Status: "denied"})
	}
}

func (b *broker) proveHost(conn net.Conn, message request) bool {
	pub, err := base64.StdEncoding.DecodeString(message.PublicKey)
	if err != nil || len(pub) != ed25519.PublicKeySize {
		return false
	}
	digest := sha256.Sum256(pub)
	if hex.EncodeToString(digest[:]) != message.Target {
		return false
	}
	nonce := make([]byte, 32)
	if _, err := rand.Read(nonce); err != nil {
		return false
	}
	if writeFrame(conn, response{Status: "challenge", Nonce: base64.StdEncoding.EncodeToString(nonce)}) != nil {
		return false
	}
	var proof request
	if readFrame(conn, &proof) != nil {
		return false
	}
	sig, err := base64.StdEncoding.DecodeString(proof.Signature)
	return err == nil && ed25519.Verify(pub, append([]byte(hostChallenge), nonce...), sig)
}

func (b *broker) offer(conn net.Conn, target string) {
	entry := &host{conn: conn, done: make(chan struct{}), ready: make(chan bool, 1)}
	b.mu.Lock()
	previous := b.waiting[target]
	b.waiting[target] = entry
	b.mu.Unlock()
	if previous != nil {
		previous.conn.Close()
		close(previous.done)
	}
	acknowledged := writeFrame(conn, response{Status: "ok"}) == nil
	entry.ready <- acknowledged
	if !acknowledged {
		b.mu.Lock()
		if b.waiting[target] == entry {
			delete(b.waiting, target)
		}
		b.mu.Unlock()
		return
	}
	timer := time.NewTimer(standbyLease)
	defer timer.Stop()
	select {
	case <-entry.done:
	case <-timer.C:
		b.mu.Lock()
		stillWaiting := b.waiting[target] == entry
		if stillWaiting {
			delete(b.waiting, target)
		}
		b.mu.Unlock()
		if !stillWaiting {
			// The controller owns this connection until its tunnel closes.
			<-entry.done
		} else if conn.SetWriteDeadline(time.Now().Add(time.Second)) == nil {
			_ = writeFrame(conn, response{Status: "expired"})
		}
	}
}

func (b *broker) join(controller net.Conn, target string) {
	b.mu.Lock()
	entry := b.waiting[target]
	delete(b.waiting, target)
	b.mu.Unlock()
	if entry == nil {
		_ = writeFrame(controller, response{Status: "offline"})
		return
	}
	defer close(entry.done)
	defer entry.conn.Close()
	if !<-entry.ready {
		_ = writeFrame(controller, response{Status: "offline"})
		return
	}
	peer, ok := controller.RemoteAddr().(*net.TCPAddr)
	if !ok {
		return
	}
	if entry.conn.SetDeadline(time.Now().Add(5*time.Second)) != nil ||
		writeFrame(entry.conn, response{Status: "paired", Peer: peer.String()}) != nil {
		_ = writeFrame(controller, response{Status: "offline"})
		return
	}
	if writeFrame(controller, response{Status: "ok"}) != nil ||
		entry.conn.SetDeadline(time.Time{}) != nil ||
		controller.SetDeadline(time.Time{}) != nil {
		return
	}
	done := make(chan struct{})
	go func() {
		_, _ = io.Copy(entry.conn, controller)
		close(done)
	}()
	_, _ = io.Copy(controller, entry.conn)
	controller.Close()
	entry.conn.Close()
	<-done
}

func fingerprint(value string) bool {
	if len(value) != 64 || value != strings.ToLower(value) {
		return false
	}
	_, err := hex.DecodeString(value)
	return err == nil
}

func readFrame(reader io.Reader, to any) error {
	var header [4]byte
	if _, err := io.ReadFull(reader, header[:]); err != nil {
		return err
	}
	length := binary.BigEndian.Uint32(header[:])
	if length == 0 || length > maxHeader {
		return errors.New("invalid control frame size")
	}
	body := make([]byte, length)
	if _, err := io.ReadFull(reader, body); err != nil {
		return err
	}
	return json.Unmarshal(body, to)
}

func writeFrame(writer io.Writer, message any) error {
	body, err := json.Marshal(message)
	if err != nil {
		return err
	}
	if len(body) > maxHeader {
		return errors.New("control frame too large")
	}
	frame := binary.BigEndian.AppendUint32(nil, uint32(len(body)))
	frame = append(frame, body...)
	n, err := writer.Write(frame)
	if err == nil && n != len(frame) {
		return io.ErrShortWrite
	}
	return err
}

func initialize(public, data string) error {
	name, portText, err := net.SplitHostPort(public)
	port, portErr := strconv.ParseUint(portText, 10, 16)
	if err != nil || portErr != nil || name == "" || port == 0 {
		return errors.New("use -public HOST:PORT, with brackets around IPv6 addresses")
	}
	if err := os.MkdirAll(data, 0700); err != nil {
		return err
	}
	rootKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return err
	}
	serverKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return err
	}
	now := time.Now()
	root := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: "NearPane Relay CA"},
		NotBefore:    now.Add(-time.Hour), NotAfter: now.AddDate(5, 0, 0),
		BasicConstraintsValid: true, IsCA: true,
		KeyUsage: x509.KeyUsageCertSign,
	}
	rootDER, err := x509.CreateCertificate(rand.Reader, root, root, &rootKey.PublicKey, rootKey)
	if err != nil {
		return err
	}
	cert := &x509.Certificate{
		SerialNumber: big.NewInt(2),
		Subject:      pkix.Name{CommonName: name},
		NotBefore:    root.NotBefore, NotAfter: root.NotAfter,
		BasicConstraintsValid: true,
		KeyUsage:              x509.KeyUsageDigitalSignature,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	if ip := net.ParseIP(name); ip != nil {
		cert.IPAddresses = []net.IP{ip}
	} else {
		cert.DNSNames = []string{name}
	}
	certDER, err := x509.CreateCertificate(rand.Reader, cert, root, &serverKey.PublicKey, rootKey)
	if err != nil {
		return err
	}
	keyDER, err := x509.MarshalPKCS8PrivateKey(serverKey)
	if err != nil {
		return err
	}
	token := make([]byte, 32)
	if _, err := rand.Read(token); err != nil {
		return err
	}
	code, err := json.MarshalIndent(pairingCode{
		Address: public, Token: hex.EncodeToString(token), CA: base64.StdEncoding.EncodeToString(rootDER),
	}, "", "  ")
	if err != nil {
		return err
	}
	files := []struct {
		name string
		data []byte
	}{
		{"server.pem", pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: certDER})},
		{"server-key.pem", pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: keyDER})},
		{"pairing.json", code},
	}
	created := make([]string, 0, len(files))
	for _, file := range files {
		path := filepath.Join(data, file.name)
		output, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
		if err == nil {
			created = append(created, path)
			_, err = output.Write(file.data)
			if closeErr := output.Close(); err == nil {
				err = closeErr
			}
		}
		if err != nil {
			for _, path := range created {
				_ = os.Remove(path)
			}
			return err
		}
	}
	return nil
}
