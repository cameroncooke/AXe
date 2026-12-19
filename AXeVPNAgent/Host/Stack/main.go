// The host sends and receives length-prefixed IPv4 and IPv6 packets on stdin/stdout.
// The bridge requests TCP streams to the phone through a private Unix socket.
package main

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"net/netip"
	"os"
	"sync/atomic"
	"time"

	"gvisor.dev/gvisor/pkg/buffer"
	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/adapters/gonet"
	"gvisor.dev/gvisor/pkg/tcpip/header"
	"gvisor.dev/gvisor/pkg/tcpip/link/channel"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv4"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv6"
	"gvisor.dev/gvisor/pkg/tcpip/stack"
	"gvisor.dev/gvisor/pkg/tcpip/transport/tcp"
)

const (
	mtu = 1280
	nic = 1
)

type peers struct {
	protocol    tcpip.NetworkProtocolNumber
	host, phone netip.Addr
}

var (
	v4 = peers{ipv4.ProtocolNumber, netip.MustParseAddr("10.78.69.1"), netip.MustParseAddr("10.78.69.2")}
	v6 = peers{ipv6.ProtocolNumber, netip.MustParseAddr("fd78:6178:6500::1"), netip.MustParseAddr("fd78:6178:6500::2")}
)

// The tunnel carries only unfragmented TCP between the two fixed endpoints.
// Filter both directions so stack-generated control traffic stays local.
func packetProtocol(data []byte, fromPhone bool) tcpip.NetworkProtocolNumber {
	var pair peers
	var src, dst netip.Addr
	var segment header.TCP
	switch header.IPVersion(data) {
	case header.IPv4Version:
		ip := header.IPv4(data)
		if !ip.IsValid(len(data)) || int(ip.TotalLength()) != len(data) ||
			ip.HeaderLength() != header.IPv4MinimumSize || ip.More() || ip.FragmentOffset() != 0 ||
			ip.TransportProtocol() != tcp.ProtocolNumber {
			return 0
		}
		pair, src, dst, segment = v4, ip.SourceAddress(), ip.DestinationAddress(), ip.Payload()
	case header.IPv6Version:
		ip := header.IPv6(data)
		if !ip.IsValid(len(data)) || header.IPv6MinimumSize+int(ip.PayloadLength()) != len(data) ||
			ip.TransportProtocol() != tcp.ProtocolNumber {
			return 0
		}
		pair, src, dst, segment = v6, ip.SourceAddress(), ip.DestinationAddress(), ip.Payload()
	default:
		return 0
	}
	if fromPhone {
		src, dst = dst, src
	}
	if src != pair.host || dst != pair.phone || len(segment) < header.TCPMinimumSize ||
		segment.DataOffset() < header.TCPMinimumSize || int(segment.DataOffset()) > len(segment) {
		return 0
	}
	return pair.protocol
}

func receive(link *channel.Endpoint) error {
	var size [2]byte
	for {
		if _, err := io.ReadFull(os.Stdin, size[:]); err != nil {
			if err == io.EOF {
				return nil
			}
			return err
		}
		n := int(binary.BigEndian.Uint16(size[:]))
		if n < header.IPv4MinimumSize || n > mtu {
			return fmt.Errorf("invalid IP frame length %d", n)
		}
		ip := make([]byte, n)
		if _, err := io.ReadFull(os.Stdin, ip); err != nil {
			return fmt.Errorf("incomplete IP frame: %w", err)
		}
		protocol := packetProtocol(ip, true)
		if protocol == 0 {
			continue
		}
		packet := stack.NewPacketBuffer(stack.PacketBufferOptions{Payload: buffer.MakeWithData(ip)})
		link.InjectInbound(protocol, packet)
		packet.DecRef()
	}
}

func send(ctx context.Context, link *channel.Endpoint) error {
	var frame [2 + mtu]byte
	for {
		packet := link.ReadContext(ctx)
		if packet == nil {
			return nil
		}
		if packet.Size() > mtu {
			packet.DecRef()
			return fmt.Errorf("outbound packet exceeds MTU")
		}
		binary.BigEndian.PutUint16(frame[:2], uint16(packet.Size()))
		n := 2
		for _, part := range packet.AsSlices() {
			n += copy(frame[n:], part)
		}
		packet.DecRef()
		if packetProtocol(frame[2:n], false) == 0 {
			continue
		}
		if _, err := os.Stdout.Write(frame[:n]); err != nil {
			return err
		}
	}
}

func relay(ctx context.Context, network *stack.Stack, client *net.UnixConn, pendingHold *atomic.Bool) {
	defer client.Close()
	client.SetReadDeadline(time.Now().Add(5 * time.Second))
	var request [2]byte
	if _, err := io.ReadFull(client, request[:]); err != nil {
		client.Write([]byte{1})
		return
	}
	// IPv4 requests contain just the port. IPv6 uses a zero prefix then the port.
	pair := v4
	port := binary.BigEndian.Uint16(request[:])
	if port == 0 {
		pair = v6
		if _, err := io.ReadFull(client, request[:]); err != nil {
			client.Write([]byte{1})
			return
		}
		port = binary.BigEndian.Uint16(request[:])
	}
	client.SetReadDeadline(time.Time{})
	if port < 1024 {
		client.Write([]byte{1})
		return
	}
	timeout := 7 * time.Second
	// Only the first valid dial in this VPN session can claim the extended timeout.
	if pendingHold.Swap(false) {
		timeout = 55 * time.Second
	}
	dial, cancel := context.WithTimeout(ctx, timeout)
	addr := tcpip.FullAddress{NIC: nic, Addr: pair.phone, Port: port}
	conn, err := gonet.DialContextTCP(dial, network, addr, pair.protocol)
	cancel()
	if err != nil {
		// gonet wraps the gVisor diagnostic text in a net.OpError.
		// Keep the original failure byte for unknown or legacy failures.
		result := byte(1)
		var op *net.OpError
		if errors.Is(err, context.DeadlineExceeded) {
			result = 2
		} else if errors.As(err, &op) && op.Err.Error() == (&tcpip.ErrConnectionRefused{}).String() {
			result = 3
		}
		client.Write([]byte{result})
		return
	}
	defer conn.Close()
	if _, err := client.Write([]byte{0}); err != nil {
		return
	}

	// Preserve a half-close so the other side can finish its response.
	done := make(chan struct{})
	go func() {
		defer close(done)
		if _, err := io.Copy(conn, client); err != nil {
			conn.Close()
			return
		}
		conn.CloseWrite()
	}()
	if _, err := io.Copy(client, conn); err != nil {
		return
	}
	client.CloseWrite()
	<-done
}

func run(socket string, holdFirstOpen bool) error {
	network := stack.New(stack.Options{
		NetworkProtocols:   []stack.NetworkProtocolFactory{ipv4.NewProtocol, ipv6.NewProtocol},
		TransportProtocols: []stack.TransportProtocolFactory{tcp.NewProtocol},
	})
	defer network.Close()
	link := channel.New(256, mtu, "")
	if err := network.CreateNIC(nic, link); err != nil {
		return fmt.Errorf("create virtual link: %s", err)
	}
	var routes []tcpip.Route
	for _, pair := range []peers{v4, v6} {
		addr := tcpip.ProtocolAddress{
			Protocol:          pair.protocol,
			AddressWithPrefix: netip.PrefixFrom(pair.host, pair.host.BitLen()),
		}
		if err := network.AddProtocolAddress(nic, addr, stack.AddressProperties{}); err != nil {
			return fmt.Errorf("assign %s: %s", pair.host, err)
		}
		routes = append(routes, tcpip.Route{NIC: nic, Destination: netip.PrefixFrom(pair.phone, pair.phone.BitLen())})
	}
	network.SetRouteTable(routes)

	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: socket, Net: "unix"})
	if err != nil {
		return err
	}
	defer listener.Close()
	if err := os.Chmod(socket, 0600); err != nil {
		return err
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	var pendingHold atomic.Bool
	pendingHold.Store(holdFirstOpen)
	result := make(chan error, 3)
	go func() { result <- receive(link) }()
	go func() { result <- send(ctx, link) }()
	go func() {
		for {
			client, err := listener.AcceptUnix()
			if err != nil {
				result <- err
				return
			}
			go relay(ctx, network, client, &pendingHold)
		}
	}()
	return <-result
}

func main() {
	holdFirstOpen := len(os.Args) == 3 && os.Args[2] == "--hold-first-open"
	if len(os.Args) != 2 && !holdFirstOpen {
		fmt.Fprintln(os.Stderr, "usage: axe-vpn-stack SOCKET [--hold-first-open]")
		os.Exit(2)
	}
	if err := run(os.Args[1], holdFirstOpen); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
