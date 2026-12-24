package core

import (
	"fmt"
	"net"
	"runtime"
	"runtime/debug"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/adapter/inbound"
	"github.com/metacubex/mihomo/component/resolver"
	"github.com/metacubex/mihomo/component/updater"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/constant/features"
	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/listener"
	"github.com/metacubex/mihomo/tunnel"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

var (
	isInit     atomic.Bool
	isRunning  atomic.Bool
	sdkVersion atomic.Int32
)

func handleInitClash(params *InitParams) bool {
	configMu.Lock()
	defer configMu.Unlock()
	sdkVersion.Store(int32(params.Version))
	constant.SetHomeDir(params.HomeDir)
	initOwnership(params.HomeDir)
	clearSpilledResponses()
	isInit.Store(true)
	return true
}

func handleGetIsInit() bool {
	return isInit.Load()
}

func handleStartListener() (bool, error) {
	configMu.Lock()
	defer configMu.Unlock()
	if currentConfig == nil || currentConfig.General == nil {
		return false, errConfigNotApplied
	}
	isRunning.Store(true)
	if err := updateListeners(currentConfig); err != nil {
		isRunning.Store(false)
		listener.StopListener()
		return false, err
	}
	resolver.ResetConnection()
	refreshRoute()
	return true, nil
}

func handleStopListener() bool {
	configMu.Lock()
	defer configMu.Unlock()
	isRunning.Store(false)
	listener.StopListener()
	resolver.ResetConnection()
	return true
}

func updateListeners(cfg *config.Config) error {
	if cfg == nil || !isRunning.Load() {
		return nil
	}
	general := cfg.General
	listener.PatchInboundListeners(cfg.Listeners, tunnel.Tunnel, true)

	listener.SetAllowLan(general.AllowLan)
	inbound.SetSkipAuthPrefixes(general.SkipAuthPrefixes)
	inbound.SetAllowedIPs(general.LanAllowedIPs)
	inbound.SetDisAllowedIPs(general.LanDisAllowedIPs)

	listener.SetBindAddress(general.BindAddress)
	listener.ReCreateHTTP(general.Port, tunnel.Tunnel)
	listener.ReCreateSocks(general.SocksPort, tunnel.Tunnel)
	listener.ReCreateRedir(general.RedirPort, tunnel.Tunnel)
	listener.ReCreateTProxy(general.TProxyPort, tunnel.Tunnel)
	listener.ReCreateMixed(general.MixedPort, tunnel.Tunnel)
	listener.ReCreateShadowSocks(general.ShadowSocksConfig, tunnel.Tunnel)
	listener.ReCreateVmess(general.VmessConfig, tunnel.Tunnel)
	listener.ReCreateTuic(general.TuicServer, tunnel.Tunnel)
	if !features.Android {
		listener.ReCreateTun(general.Tun, tunnel.Tunnel)
	}
	return verifyMixedListener(general)
}

func verifyMixedListener(general *config.General) error {
	if general == nil || general.MixedPort <= 0 {
		return nil
	}
	ports := listener.GetPorts()
	if ports != nil && ports.MixedPort == general.MixedPort {
		return nil
	}
	addr := mixedListenAddress(general)
	reason := probeListenError(addr)
	code := "listener_failed"
	if isAddressInUseMessage(reason) {
		code = "port_in_use"
	}
	return &MethodError{
		Code:    code,
		Message: fmt.Sprintf("mixed port %d failed to listen on %s: %s", general.MixedPort, addr, reason),
		Details: map[string]any{
			"port": general.MixedPort,
			"kind": "mixed",
			"addr": addr,
		},
	}
}

func mixedListenAddress(general *config.General) string {
	if general.AllowLan {
		if general.BindAddress == "" || general.BindAddress == "*" {
			return fmt.Sprintf(":%d", general.MixedPort)
		}
		return fmt.Sprintf("%s:%d", general.BindAddress, general.MixedPort)
	}
	return fmt.Sprintf("127.0.0.1:%d", general.MixedPort)
}

func probeListenError(addr string) string {
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return err.Error()
	}
	_ = ln.Close()

	pc, err := net.ListenPacket("udp", addr)
	if err != nil {
		return err.Error()
	}
	_ = pc.Close()

	return "address already in use"
}

func isAddressInUseMessage(text string) bool {
	lower := strings.ToLower(text)
	return strings.Contains(lower, "address already in use") ||
		strings.Contains(lower, "only one usage of each socket address")
}

func handleShutdown() bool {
	handleStopLog()
	stopRouteWatch()

	configMu.Lock()
	isRunning.Store(false)
	listener.StopListener()
	updater.StopGeoUpdater()
	executor.Shutdown()
	currentConfig = nil
	isInit.Store(false)
	configMu.Unlock()

	handleForceGC()
	return true
}

func handleForceGC() {
	tunnel.InvalidateAllProxies()
	debug.FreeOSMemory()
}

// mihomo loads providers without waiting for them, so its own GC misses their decode buffers.
var (
	loadReleaseDelay  = 2 * time.Second
	releaseLoadMemory = debug.FreeOSMemory

	loadReleaseMu    sync.Mutex
	loadReleaseTimer *time.Timer
)

func scheduleLoadMemoryRelease() {
	loadReleaseMu.Lock()
	defer loadReleaseMu.Unlock()
	if loadReleaseTimer == nil {
		loadReleaseTimer = time.AfterFunc(loadReleaseDelay, func() { releaseLoadMemory() })
		return
	}
	loadReleaseTimer.Reset(loadReleaseDelay)
}

// HeapIdle still counts spans the runtime has already handed back to the OS,
// so the retained-but-unused figure subtracts HeapReleased.
func handleGetMemoryStats() MemoryStats {
	var stats runtime.MemStats
	runtime.ReadMemStats(&stats)
	return MemoryStats{
		Rss:          statistic.DefaultManager.Memory(),
		HeapInuse:    stats.HeapInuse,
		HeapIdle:     stats.HeapIdle - stats.HeapReleased,
		StackInuse:   stats.StackInuse,
		RuntimeOther: stats.MSpanInuse + stats.MCacheInuse + stats.BuckHashSys + stats.GCSys + stats.OtherSys,
	}
}

func init() {
	registerMethod(CoreMethod("getVersion"), withoutArguments(func() string { return constant.Version }))
}
