package rabbitmq

import (
	"context"
	"math"

	amqp "github.com/rabbitmq/amqp091-go"

	"FinanceHelperBackend/internal/async"
)

const attemptHeader = "x-finance-attempt"

func (c *Client) Publish(ctx context.Context, exchange, key string, message async.Message) error {
	if len(message.Body) > async.MaxBody || message.Attempt < 0 || message.Attempt > math.MaxInt32 ||
		len(exchange) > 255 || len(key) > 255 || len(message.ID) > 255 || len(message.Type) > 255 || len(message.CorrelationID) > 255 {
		return async.ErrPermanent
	}
	ctx, cancel := context.WithTimeout(ctx, rpcTimeout)
	defer cancel()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-c.Done():
		return errBroker
	case c.publish <- struct{}{}:
		defer func() { <-c.publish }()
	}

	var confirm *amqp.DeferredConfirmation
	err := c.rpc(ctx, func() error {
		var err error
		confirm, err = c.publisher.PublishWithDeferredConfirmWithContext(ctx, exchange, key, true, false, amqp.Publishing{
			DeliveryMode:  amqp.Persistent,
			ContentType:   "application/json",
			MessageId:     message.ID,
			Type:          message.Type,
			CorrelationId: message.CorrelationID,
			Headers:       amqp.Table{attemptHeader: int32(message.Attempt)},
			Body:          message.Body,
		})
		return err
	})
	if err != nil {
		if err == errBroker {
			c.abort()
		}
		return err
	}
	if confirm == nil {
		c.abort()
		return errBroker
	}
	ack, err := confirm.WaitContext(ctx)
	if err != nil {
		c.abort()
		return err
	}
	err = publishResult(ack, c.returns)
	if err == errBroker {
		c.abort()
	}
	return err
}

func publishResult(ack bool, returns <-chan amqp.Return) error {
	select {
	case _, ok := <-returns:
		if !ok {
			return errBroker
		}
		return async.ErrDelivery
	default:
		if !ack {
			return async.ErrDelivery
		}
		return nil
	}
}
