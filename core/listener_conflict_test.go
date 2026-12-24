package core

import (
	"encoding/json"
	"net"
	"testing"

	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/listener"
)

func TestStartListenerRequiresAnAppliedConfiguration(t *testing.T) {
	configMu.Lock()
	previous := currentConfig
	currentConfig = nil
	configMu.Unlock()
	t.Cleanup(func() {
		configMu.Lock()
		currentConfig = previous
		configMu.Unlock()
	})
	if started, err := handleStartListener(); started || err != errConfigNotApplied {
		t.Fatalf("start without a config = (%v, %v)", started, err)
	}
}

func TestStartListenerFailsWhenMixedPortIsOccupied(t *testing.T) {
	occupant, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("occupy local port: %v", err)
	}
	defer occupant.Close()
	port := occupant.Addr().(*net.TCPAddr).Port

	previousConfig := currentConfig
	previousRunning := isRunning.Load()
	t.Cleanup(func() {
		handleStopListener()
		configMu.Lock()
		currentConfig = previousConfig
		isRunning.Store(previousRunning)
		configMu.Unlock()
	})

	configMu.Lock()
	currentConfig = &config.Config{
		General: &config.General{
			MixedPort:   port,
			BindAddress: "*",
			AllowLan:    false,
		},
	}
	isRunning.Store(false)
	configMu.Unlock()

	raw := handleMethodCall(&MethodCall{ID: "conflict-1", Method: startListenerMethod})
	var response struct {
		Result any          `json:"result"`
		Error  *MethodError `json:"error"`
	}
	if err := json.Unmarshal(raw, &response); err != nil {
		t.Fatalf("decode startListener response: %v", err)
	}
	if response.Error == nil {
		t.Fatalf("expected port_in_use error when port %d is occupied, got result=%v", port, response.Result)
	}
	if response.Error.Code != "port_in_use" {
		t.Fatalf("error code = %q, want %q (message=%q)", response.Error.Code, "port_in_use", response.Error.Message)
	}
	if isRunning.Load() {
		t.Fatal("core must not remain marked running after listener bind failure")
	}
	if got := listener.GetPorts().MixedPort; got != 0 {
		t.Fatalf("expected mixed listener port 0 on failure, got %d", got)
	}

	// Releasing the occupied port must allow the next startListener call to succeed.
	if err := occupant.Close(); err != nil {
		t.Fatalf("close occupant: %v", err)
	}
	raw = handleMethodCall(&MethodCall{ID: "conflict-2", Method: startListenerMethod})
	response.Error = nil
	response.Result = nil
	if err := json.Unmarshal(raw, &response); err != nil {
		t.Fatalf("decode retry startListener response: %v", err)
	}
	if response.Error != nil {
		t.Fatalf("unexpected error after releasing port %d: %+v", port, response.Error)
	}
	if response.Result != true {
		t.Fatalf("result = %v, want true", response.Result)
	}
	if got := listener.GetPorts().MixedPort; got != port {
		t.Fatalf("listening mixed port = %d, want %d", got, port)
	}
}
