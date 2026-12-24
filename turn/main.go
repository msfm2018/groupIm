package main

import (
	"context"
	"fmt"
	"log"
	"net"
	"os"
	"os/signal"
	"syscall"

	"github.com/pion/logging"
	"github.com/pion/turn/v5"
)

const (
	bindIP       = "172.17.241.46"
	publicIP     = "8.140.51.191"
	realm        = "groupim"
	listenPort   = "3478"
	minRelayPort = 49160
	maxRelayPort = 49200
)

func allowPeer(_ net.Addr, ip net.IP) bool {
	if ip == nil {
		return false
	}

	// 拒绝不应作为公网 TURN 中继目标的地址。
	if ip.IsLoopback() || ip.IsPrivate() ||
		ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() ||
		ip.IsMulticast() || ip.IsUnspecified() {
		return false
	}

	return true
}

func run() error {
	secret := os.Getenv("GROUPIM_TURN_SECRET")
	if secret == "" {
		return fmt.Errorf("环境变量 GROUPIM_TURN_SECRET 未设置")
	}

	relayIP := net.ParseIP(publicIP)
	if relayIP == nil || relayIP.To4() == nil {
		return fmt.Errorf("无效公网 IPv4 地址: %s", publicIP)
	}

	udpConn, err := net.ListenPacket("udp4", net.JoinHostPort(bindIP, listenPort))
	if err != nil {
		return fmt.Errorf("监听 TURN UDP 失败: %w", err)
	}

	tcpListener, err := net.Listen("tcp4", net.JoinHostPort(bindIP, listenPort))
	if err != nil {
		_ = udpConn.Close()
		return fmt.Errorf("监听 TURN TCP 失败: %w", err)
	}

	loggerFactory := logging.NewDefaultLoggerFactory()
	authLogger := loggerFactory.NewLogger("turn-auth")

	relayGenerator := &turn.RelayAddressGeneratorPortRange{
		RelayAddress: relayIP,
		Address:      bindIP,
		MinPort:      minRelayPort,
		MaxPort:      maxRelayPort,
		MaxRetries:   50,
	}

	server, err := turn.NewServer(turn.ServerConfig{
		PacketConnConfigs: []turn.PacketConnConfig{
			{
				PacketConn:            udpConn,
				RelayAddressGenerator: relayGenerator,
				PermissionHandler:     allowPeer,
			},
		},
		ListenerConfigs: []turn.ListenerConfig{
			{
				Listener:              tcpListener,
				RelayAddressGenerator: relayGenerator,
				PermissionHandler:     allowPeer,
			},
		},
		LoggerFactory: loggerFactory,
		Realm:         realm,
		AuthHandler:   turn.LongTermTURNRESTAuthHandler(secret, authLogger),
	})

	if err != nil {
		_ = udpConn.Close()
		_ = tcpListener.Close()
		return fmt.Errorf("创建 TURN 服务失败: %w", err)
	}

	log.Printf("TURN 服务启动成功")
	log.Printf("监听地址: %s:%s (UDP/TCP)", bindIP, listenPort)
	log.Printf("公网地址: %s", publicIP)
	log.Printf("Relay UDP/TCP 端口范围: %d-%d", minRelayPort, maxRelayPort)
	log.Printf("Realm: %s", realm)
	log.Printf("等待连接...")

	ctx, stop := signal.NotifyContext(
		context.Background(),
		os.Interrupt,
		syscall.SIGTERM,
	)
	defer stop()

	<-ctx.Done()

	log.Println("正在关闭 TURN 服务...")
	return server.Close()
}

func main() {
	if err := run(); err != nil {
		log.Fatal(err)
	}
}
