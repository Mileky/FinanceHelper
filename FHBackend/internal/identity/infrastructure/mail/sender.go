package mail

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"mime"
	"mime/quotedprintable"
	"net"
	"net/mail"
	"net/netip"
	"net/smtp"
	"regexp"
	"strings"
	"syscall"
	"time"
	"unicode"

	"FinanceHelperBackend/internal/identity/application"
)

const from = "no-reply@finance-helper.test"

var (
	errDelivery = errors.New("local inbox unavailable")
	errMessage  = errors.New("invalid account message")
	tokenFormat = regexp.MustCompile(`^[a-zA-Z0-9_-]{1,64}$`)
	greeting    = regexp.MustCompile(`^220 [a-zA-Z0-9][a-zA-Z0-9_.-]{0,252} Mailpit ESMTP Service ready\r\n$`)
)

type Mailbox struct {
	addr string
	dial func(context.Context, string, string) (net.Conn, error)
}

func New(inCompose bool) *Mailbox {
	addr := "127.0.0.1:11025"
	if inCompose {
		addr = "mailpit:1025"
	}
	dialer := &net.Dialer{Control: localOnly}
	return &Mailbox{addr: addr, dial: dialer.DialContext}
}

func localOnly(_ string, address string, _ syscall.RawConn) error {
	dst, err := netip.ParseAddrPort(address)
	if err != nil {
		return errDelivery
	}
	ip := dst.Addr().Unmap()
	if dst.Port() == 11025 && ip == netip.AddrFrom4([4]byte{127, 0, 0, 1}) {
		return nil
	}
	if dst.Port() == 1025 && (ip.IsPrivate() || ip.IsLoopback()) {
		return nil
	}
	return errDelivery
}

func validEmail(s string) bool {
	if len(s) > 254 || strings.IndexFunc(s, unicode.IsControl) >= 0 {
		return false
	}
	a, err := mail.ParseAddress(s)
	return err == nil && a.Name == "" && a.Address == s
}

func (m *Mailbox) Send(ctx context.Context, email string, purpose application.Purpose, token string) error {
	if !validEmail(email) || !tokenFormat.MatchString(token) {
		return errMessage
	}
	var subject, body string
	switch purpose {
	case application.VerifyEmail:
		subject = "Подтверждение регистрации в Finance Helper"
		body = "Чтобы подтвердить свой адрес, введите код в приложении Finance Helper.\r\n\r\n" + token +
			"\r\n\r\nЕсли вы не регистрировались, не подтверждайте чужую регистрацию и никому не сообщайте код."
	case application.ResetPassword:
		subject = "Сброс пароля в Finance Helper"
		body = "Чтобы сбросить пароль, введите код в приложении Finance Helper.\r\n\r\n" + token +
			"\r\n\r\nЕсли вы не запрашивали сброс пароля, проигнорируйте это письмо и никому не сообщайте код."
	case application.ChangeEmail:
		subject = "Подтверждение нового адреса в Finance Helper"
		body = "Введите код в профиле Finance Helper, чтобы изменить адрес для входа. Код действует 24 часа.\r\n\r\n" + token +
			"\r\n\r\nЕсли вы не меняли адрес, проигнорируйте это письмо и никому не сообщайте код."
	default:
		return errMessage
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	if err := m.capture(ctx, email, subject, body); err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return errDelivery
	}
	return nil
}

func (m *Mailbox) capture(ctx context.Context, email, subject, body string) error {
	conn, err := m.dial(ctx, "tcp", m.addr)
	if err != nil && !errors.Is(err, errDelivery) {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(250 * time.Millisecond):
		}
		if err := ctx.Err(); err != nil {
			return err
		}
		conn, err = m.dial(ctx, "tcp", m.addr)
	}
	if err != nil {
		return err
	}
	defer func() { _ = conn.Close() }()
	stop := context.AfterFunc(ctx, func() { _ = conn.Close() })
	defer stop()
	deadline, _ := ctx.Deadline()
	if err := conn.SetDeadline(deadline); err != nil {
		return err
	}
	host, _, _ := net.SplitHostPort(m.addr)
	c, err := mailpitClient(conn, host)
	if err != nil {
		return err
	}
	if err := c.Mail(from); err != nil {
		return err
	}
	if err := c.Rcpt(email); err != nil {
		return err
	}
	w, err := c.Data()
	if err != nil {
		return err
	}
	if err := writeMessage(w, email, subject, body); err != nil {
		return err
	}
	if err := w.Close(); err != nil {
		return err
	}
	_ = c.Quit()
	return nil
}

type greetingConn struct {
	net.Conn
	input io.Reader
}

func (c greetingConn) Read(p []byte) (int, error) {
	return c.input.Read(p)
}

func mailpitClient(conn net.Conn, host string) (*smtp.Client, error) {
	reader := bufio.NewReaderSize(conn, 512)
	line, err := reader.ReadSlice('\n')
	if err != nil || !greeting.Match(line) || reader.Buffered() != 0 {
		return nil, errDelivery
	}
	input := io.MultiReader(bytes.NewReader(line), conn)
	return smtp.NewClient(greetingConn{Conn: conn, input: input}, host)
}

func writeMessage(w io.Writer, to, subject, body string) error {
	const headers = "From: %s\r\nTo: %s\r\nSubject: %s\r\nDate: %s\r\n" +
		"MIME-Version: 1.0\r\nContent-Type: text/plain; charset=UTF-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n"
	if _, err := fmt.Fprintf(w, headers, from, to, mime.QEncoding.Encode("UTF-8", subject), time.Now().Format(time.RFC1123Z)); err != nil {
		return err
	}
	qp := quotedprintable.NewWriter(w)
	if _, err := io.WriteString(qp, body+"\r\n"); err != nil {
		return err
	}
	return qp.Close()
}
