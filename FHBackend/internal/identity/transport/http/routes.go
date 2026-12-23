package identityhttp

import (
	"context"
	"net/http"

	"github.com/go-chi/chi/v5"

	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/identity/application"
	"FinanceHelperBackend/internal/platform/httpx"
)

const maxBodyBytes = 8 << 10

type Service interface {
	Authenticator
	Register(ctx context.Context, email, password string) error
	VerifyEmail(ctx context.Context, token string) error
	ResendVerification(ctx context.Context, email string) error
	Login(ctx context.Context, email, password, deviceLabel string) (application.Tokens, error)
	Refresh(ctx context.Context, token string) (application.Tokens, error)
	ForgotPassword(ctx context.Context, email string) error
	ResetPassword(ctx context.Context, token, newPassword string) error
	ChangePassword(ctx context.Context, p identity.Principal, currentPassword, newPassword string) error
	Me(ctx context.Context, p identity.Principal) (application.User, error)
	UpdateProfile(ctx context.Context, p identity.Principal, patch application.ProfilePatch) (application.User, error)
	RequestEmailChange(
		ctx context.Context,
		p identity.Principal,
		currentPassword, newEmail string,
		expectedRevision int64,
	) error
	ConfirmEmailChange(ctx context.Context, p identity.Principal, token string) (application.User, error)
	DeleteAccount(
		ctx context.Context,
		p identity.Principal,
		currentPassword string,
		confirm bool,
		expectedRevision int64,
	) error
	Logout(ctx context.Context, p identity.Principal) error
	Sessions(ctx context.Context, p identity.Principal, query application.SessionQuery) (application.SessionPage, error)
	Revoke(ctx context.Context, p identity.Principal, sessionID string) error
	RevokeOthers(ctx context.Context, p identity.Principal) error
}

type handlers struct {
	service Service
}

func RegisterRoutes(
	r chi.Router,
	service Service,
	verifier Verifier,
	ew httpx.ErrorWriter,
	attemptsPerMinute int,
) {
	adapter := httpx.Adapter{Module: "identity", Errors: ew}
	throttle := limitAttempts(attemptsPerMinute, ew)
	h := handlers{service: service}
	r.Group(func(r chi.Router) {
		r.Use(noStore, throttle)
		r.Post("/auth/register", adapter.Wrap("register", h.register))
		r.Post("/auth/verify-email", adapter.Wrap("verify_email", h.verifyEmail))
		r.Post("/auth/resend-verification", adapter.Wrap("resend_verification", byEmail(service.ResendVerification)))
		r.Post("/auth/login", adapter.Wrap("login", h.login))
		r.Post("/auth/web/login", adapter.Wrap("web_login", h.webLogin))
		r.Post("/auth/web/refresh", adapter.Wrap("web_refresh", h.webRefresh))
		r.Post("/auth/refresh", adapter.Wrap("refresh", h.refresh))
		r.Post("/auth/password/forgot", adapter.Wrap("forgot_password", byEmail(service.ForgotPassword)))
		r.Post("/auth/password/reset", adapter.Wrap("reset_password", h.resetPassword))
	})
	r.Group(func(r chi.Router) {
		r.Use(RequireSession(service, verifier, ew))
		r.Group(func(r chi.Router) {
			r.Use(throttle)
			r.Post("/auth/password/change", adapter.Wrap("change_password", withPrincipal(h.changePassword)))
			r.Post("/me/email-change", adapter.Wrap("request_email_change", withPrincipal(h.requestEmailChange)))
			r.Post("/me/email-change/confirm", adapter.Wrap("confirm_email_change", withPrincipal(h.confirmEmailChange)))
			r.Post("/me/delete", adapter.Wrap("delete_account", withPrincipal(h.deleteAccount)))
		})
		r.Post("/auth/logout", adapter.Wrap("logout", withPrincipal(h.logout)))
		r.Get("/me", adapter.Wrap("me", withPrincipal(h.me)))
		r.Patch("/me", adapter.Wrap("update_profile", withPrincipal(h.updateProfile)))
		r.Get("/regions", adapter.Wrap("regions", listRegions))
		r.Get("/auth/sessions", adapter.Wrap("sessions", withPrincipal(h.sessions)))
		r.Delete("/auth/sessions/{id}", adapter.Wrap("revoke", withPrincipal(h.revoke)))
		r.Delete("/auth/sessions", adapter.Wrap("revoke_others", withPrincipal(h.revokeOthers)))
	})
}

func withPrincipal(handle func(*http.Request, identity.Principal) (httpx.Response, error)) httpx.Handler {
	return func(r *http.Request) (httpx.Response, error) {
		p, ok := PrincipalFromContext(r.Context())
		if !ok {
			return httpx.Response{}, application.ErrUnauthorized
		}
		return handle(r, p)
	}
}

func (h handlers) register(r *http.Request) (httpx.Response, error) {
	var in credentials
	if err := httpx.DecodeJSON(r, &in, maxBodyBytes); err != nil {
		return httpx.Response{}, err
	}
	err := h.service.Register(r.Context(), in.Email.value, in.Password.value)
	return httpx.Accepted(acceptedResponse{Status: "accepted"}), err
}

func (h handlers) verifyEmail(r *http.Request) (httpx.Response, error) {
	var in verifyRequest
	if err := httpx.DecodeJSON(r, &in, maxBodyBytes); err != nil {
		return httpx.Response{}, err
	}
	return httpx.NoContent(), h.service.VerifyEmail(r.Context(), in.Token.value)
}

func byEmail(send func(context.Context, string) error) httpx.Handler {
	return func(r *http.Request) (httpx.Response, error) {
		var in emailRequest
		if err := httpx.DecodeJSON(r, &in, maxBodyBytes); err != nil {
			return httpx.Response{}, err
		}
		return httpx.Accepted(acceptedResponse{Status: "accepted"}), send(r.Context(), in.Email.value)
	}
}

func (h handlers) login(r *http.Request) (httpx.Response, error) {
	tokens, err := h.credentials(r)
	return issuedTokens(tokens, err)
}

func (h handlers) credentials(r *http.Request) (application.Tokens, error) {
	var in loginRequest
	if err := httpx.DecodeJSON(r, &in, maxBodyBytes); err != nil {
		return application.Tokens{}, err
	}
	return h.service.Login(
		r.Context(),
		in.Email.value,
		in.Password.value,
		in.DeviceLabel.value,
	)
}

func (h handlers) refresh(r *http.Request) (httpx.Response, error) {
	var in refreshRequest
	if err := httpx.DecodeJSON(r, &in, maxBodyBytes); err != nil {
		return httpx.Response{}, err
	}
	return issuedTokens(h.service.Refresh(r.Context(), in.RefreshToken.value))
}

func issuedTokens(tokens application.Tokens, err error) (httpx.Response, error) {
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(tokenResponse{
		AccessToken:  tokens.AccessToken,
		RefreshToken: tokens.RefreshToken,
		ExpiresIn:    tokens.ExpiresIn,
	}), nil
}

func (h handlers) resetPassword(r *http.Request) (httpx.Response, error) {
	var in resetRequest
	if err := httpx.DecodeJSON(r, &in, maxBodyBytes); err != nil {
		return httpx.Response{}, err
	}
	return httpx.NoContent(), h.service.ResetPassword(r.Context(), in.Token.value, in.NewPassword.value)
}

func (h handlers) changePassword(r *http.Request, p identity.Principal) (httpx.Response, error) {
	var in changeRequest
	if err := httpx.DecodeJSON(r, &in, maxBodyBytes); err != nil {
		return httpx.Response{}, err
	}
	err := h.service.ChangePassword(
		r.Context(),
		p,
		in.CurrentPassword.value,
		in.NewPassword.value,
	)
	return endedSession(r, p, err)
}

func (h handlers) logout(r *http.Request, p identity.Principal) (httpx.Response, error) {
	return endedSession(r, p, h.service.Logout(r.Context(), p))
}

func (h handlers) me(r *http.Request, p identity.Principal) (httpx.Response, error) {
	return profileResult(h.service.Me(r.Context(), p))
}

func (h handlers) revoke(r *http.Request, p identity.Principal) (httpx.Response, error) {
	return httpx.NoContent(), h.service.Revoke(r.Context(), p, chi.URLParam(r, "id"))
}

func (h handlers) revokeOthers(r *http.Request, p identity.Principal) (httpx.Response, error) {
	return httpx.NoContent(), h.service.RevokeOthers(r.Context(), p)
}
