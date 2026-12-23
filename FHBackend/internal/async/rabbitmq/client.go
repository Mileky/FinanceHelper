package rabbitmq

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"sync"
	"syscall"
	"time"

	amqp "github.com/rabbitmq/amqp091-go"

	"FinanceHelperBackend/internal/async"
)

const rpcTimeout = 5 * time.Second

var errBroker = errors.New("rabbitmq unavailable")

type Client struct {
	conn      *amqp.Connection
	transport *socket
	publisher *amqp.Channel
	returns   <-chan amqp.Return
	publish   chan struct{}
}

type socket struct {
	net.Conn
	once sync.Once
	done chan struct{}
}

func (s *socket) Close() error {
	var err error
	s.once.Do(func() {
		close(s.done)
		err = s.Conn.Close()
	})
	return err
}

func localOnly(_ string, address string, _ syscall.RawConn) error {
	dst, err := netip.ParseAddrPort(address)
	ip := dst.Addr().Unmap()
	if err != nil || (!ip.IsLoopback() && !ip.IsPrivate()) {
		return errBroker
	}
	return nil
}

func Open(ctx context.Context, url string) (*Client, error) {
	dialer := net.Dialer{Control: localOnly}
	return open(ctx, url, dialer.DialContext)
}

func open(ctx context.Context, url string, dial func(context.Context, string, string) (net.Conn, error)) (*Client, error) {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	c := &Client{publish: make(chan struct{}, 1)}
	var stop func() bool
	conn, err := amqp.DialConfig(url, amqp.Config{
		Heartbeat: 10 * time.Second,
		Dial: func(network, addr string) (net.Conn, error) {
			raw, err := dial(ctx, network, addr)
			if err != nil {
				return nil, err
			}
			c.transport = &socket{Conn: raw, done: make(chan struct{})}
			stop = context.AfterFunc(ctx, c.abort)
			return c.transport, nil
		},
	})
	if stop != nil {
		stop()
	}
	if ctx.Err() != nil {
		if c.transport != nil {
			c.abort()
		}
		return nil, ctx.Err()
	}
	if err != nil {
		return nil, errBroker
	}
	c.conn = conn
	if err := c.rpc(ctx, c.declare); err != nil {
		c.abort()
		return nil, err
	}
	return c, nil
}

func (c *Client) abort() { _ = c.transport.Close() }

func (c *Client) Done() <-chan struct{} { return c.transport.done }

func (c *Client) Close() error {
	defer c.abort()
	if err := c.conn.CloseDeadline(time.Now().Add(rpcTimeout)); err != nil && !errors.Is(err, amqp.ErrClosed) {
		return errBroker
	}
	return nil
}

func (c *Client) rpc(ctx context.Context, call func() error) error {
	ctx, cancel := context.WithTimeout(ctx, rpcTimeout)
	defer cancel()
	if err := ctx.Err(); err != nil {
		return err
	}
	select {
	case <-c.Done():
		return errBroker
	default:
	}
	stop := context.AfterFunc(ctx, c.abort)
	defer stop()
	err := call()
	if ctx.Err() != nil {
		c.abort()
		return ctx.Err()
	}
	if err != nil {
		return errBroker
	}
	return nil
}

func (c *Client) declare() error {
	ch, err := c.conn.Channel()
	if err != nil {
		return err
	}
	if err := ch.ExchangeDeclare(async.Exchange, "topic", true, false, false, false, nil); err != nil {
		return err
	}
	bindings := map[string][]string{
		"analytics": {"finance.operation.*", "finance.ledger.*", "debts.payment.confirmed", "planning.plan.approved"},
		"imports":   {"imports.batch.confirmed", "imports.batch.enrich"},
		"ml-jobs":   {"ml.forecast.requested"},
		async.Notifications: {"notifications.send.requested", "calendar.occurrence.due", "calendar.occurrence.matched", "budget.threshold.changed",
			"planning.allocation.reduced", "debts.installment.upcoming", "debts.installment.overdue"},
		"scheduler": {"scheduler.tick"},
	}
	args := amqp.Table{"x-queue-type": "quorum", "x-delivery-limit": int32(-1)}
	for _, queue := range async.Queues() {
		if len(bindings[queue]) == 0 {
			return errBroker
		}
		for _, name := range []string{queue, queue + ".dlq"} {
			if _, err := ch.QueueDeclare(name, true, false, false, false, args); err != nil {
				return err
			}
		}
		for _, key := range bindings[queue] {
			if err := ch.QueueBind(queue, key, async.Exchange, false, nil); err != nil {
				return err
			}
		}
	}
	if err := ch.Confirm(false); err != nil {
		return err
	}
	c.publisher = ch
	c.returns = ch.NotifyReturn(make(chan amqp.Return, 1))
	return nil
}
