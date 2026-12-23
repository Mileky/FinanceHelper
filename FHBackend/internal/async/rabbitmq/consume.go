package rabbitmq

import (
	"context"

	amqp "github.com/rabbitmq/amqp091-go"

	"FinanceHelperBackend/internal/async"
)

func (c *Client) withChannel(ctx context.Context, queue string, run func(*amqp.Channel) error) (err error) {
	if queue == "" || len(queue) > 255 {
		return async.ErrPermanent
	}
	var ch *amqp.Channel
	if err := c.rpc(ctx, func() error {
		var err error
		ch, err = c.conn.Channel()
		return err
	}); err != nil {
		return err
	}
	defer func() {
		if closeErr := c.rpc(context.WithoutCancel(ctx), ch.Close); err == nil {
			err = closeErr
		}
	}()
	return run(ch)
}

func (c *Client) Depth(ctx context.Context, queue string) (int, error) {
	var result amqp.Queue
	err := c.withChannel(ctx, queue, func(ch *amqp.Channel) error {
		return c.rpc(ctx, func() error {
			var err error
			result, err = ch.QueueDeclarePassive(queue, false, false, false, false, nil)
			return err
		})
	})
	return result.Messages, err
}

func (c *Client) Take(ctx context.Context, queue string, handle func(context.Context, async.Message) error) (bool, error) {
	var found bool
	err := c.withChannel(ctx, queue, func(ch *amqp.Channel) error {
		var d amqp.Delivery
		err := c.rpc(ctx, func() error {
			var err error
			d, found, err = ch.Get(queue, false)
			return err
		})
		if err != nil || !found {
			return err
		}
		return c.process(ctx, d, handle)
	})
	return found, err
}

func (c *Client) Consume(ctx context.Context, queue string, handle func(context.Context, async.Message) error) error {
	return c.withChannel(ctx, queue, func(ch *amqp.Channel) error {
		var deliveries <-chan amqp.Delivery
		err := c.rpc(ctx, func() error {
			if err := ch.Qos(1, 0, false); err != nil {
				return err
			}
			var err error
			deliveries, err = ch.Consume(queue, "", false, false, false, false, nil)
			return err
		})
		if err != nil {
			return err
		}
		for {
			select {
			case <-ctx.Done():
				return ctx.Err()
			case <-c.Done():
				return errBroker
			case d, ok := <-deliveries:
				if !ok {
					return errBroker
				}
				if err := c.process(ctx, d, handle); err != nil {
					return err
				}
			}
		}
	})
}

func (c *Client) process(ctx context.Context, d amqp.Delivery, handle func(context.Context, async.Message) error) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if err := handle(ctx, message(d)); err != nil {
		return err
	}
	return c.rpc(ctx, func() error { return d.Ack(false) })
}

func message(d amqp.Delivery) async.Message {
	m := async.Message{ID: d.MessageId, Type: d.Type, CorrelationID: d.CorrelationId}
	attempt, present := d.Headers[attemptHeader]
	n, valid := attempt.(int32)
	if len(d.Body) > async.MaxBody || (present && (!valid || n < 0)) {
		m.Attempt = -1
		return m
	}
	m.Attempt = int(n)
	m.Body = d.Body
	return m
}
