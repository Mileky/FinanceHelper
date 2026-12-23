package identityhttp

import (
	"encoding/json"
	"errors"

	"FinanceHelperBackend/internal/platform/httpx"
)

type requestField[T any] struct {
	value   T
	present bool
}

func (f *requestField[T]) UnmarshalJSON(data []byte) error {
	if f.present || string(data) == "null" {
		return errors.New("null or duplicate field")
	}
	f.present = true
	return json.Unmarshal(data, &f.value)
}

func (f *requestField[T]) optional() *T {
	if !f.present {
		return nil
	}
	return &f.value
}

type acceptedResponse struct {
	Status string `json:"status"`
}

type credentials struct {
	Email    requestField[string] `json:"email"`
	Password requestField[string] `json:"password"`
}

func (in credentials) Validate() []httpx.FieldError {
	return append(required("email", in.Email.value), required("password", in.Password.value)...)
}

type loginRequest struct {
	credentials
	DeviceLabel requestField[string] `json:"device_label"`
}

type emailRequest struct {
	Email requestField[string] `json:"email"`
}

func (in emailRequest) Validate() []httpx.FieldError {
	return required("email", in.Email.value)
}

type verifyRequest struct {
	Token requestField[string] `json:"token"`
}

func (in verifyRequest) Validate() []httpx.FieldError {
	return required("token", in.Token.value)
}

type refreshRequest struct {
	RefreshToken requestField[string] `json:"refresh_token"`
}

func (in refreshRequest) Validate() []httpx.FieldError {
	return required("refresh_token", in.RefreshToken.value)
}

type resetRequest struct {
	Token       requestField[string] `json:"token"`
	NewPassword requestField[string] `json:"new_password"`
}

func (in resetRequest) Validate() []httpx.FieldError {
	return append(required("token", in.Token.value), required("new_password", in.NewPassword.value)...)
}

type changeRequest struct {
	CurrentPassword requestField[string] `json:"current_password"`
	NewPassword     requestField[string] `json:"new_password"`
}

func (in changeRequest) Validate() []httpx.FieldError {
	return append(required("current_password", in.CurrentPassword.value), required("new_password", in.NewPassword.value)...)
}

func required(field, value string) []httpx.FieldError {
	if value != "" {
		return nil
	}
	return []httpx.FieldError{{Field: field, Code: "REQUIRED", Message: "Обязательное поле"}}
}

type tokenResponse struct {
	AccessToken  string `json:"access_token"`
	RefreshToken string `json:"refresh_token"`
	ExpiresIn    int    `json:"expires_in"`
}

type userResponse struct {
	ID         string `json:"id"`
	Email      string `json:"email"`
	Verified   bool   `json:"verified"`
	Name       string `json:"name"`
	RegionCode string `json:"region_code"`
	Timezone   string `json:"timezone"`
	Revision   int64  `json:"revision"`
}

type collection[T any] struct {
	Items      []T `json:"items"`
	Pagination struct {
		NextCursor *string `json:"next_cursor"`
		HasMore    bool    `json:"has_more"`
	} `json:"pagination"`
}
