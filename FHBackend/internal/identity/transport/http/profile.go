package identityhttp

import (
	"net/http"

	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/identity/application"
	"FinanceHelperBackend/internal/identity/regions"
	"FinanceHelperBackend/internal/platform/httpx"
)

type updateProfileRequest struct {
	ExpectedRevision requestField[int64]  `json:"expected_revision"`
	Name             requestField[string] `json:"name"`
	RegionCode       requestField[string] `json:"region_code"`
	Timezone         requestField[string] `json:"timezone"`
}

func (in updateProfileRequest) Validate() []httpx.FieldError {
	fields := validateRevision(in.ExpectedRevision.value)
	hasChanges := in.Name.present || in.RegionCode.present || in.Timezone.present
	if !hasChanges {
		fields = append(fields, httpx.FieldError{
			Field: "profile", Code: "REQUIRED", Message: "Укажите хотя бы одно изменение профиля",
		})
	}
	return fields
}

func validateRevision(revision int64) []httpx.FieldError {
	if revision > 0 {
		return nil
	}
	return []httpx.FieldError{{
		Field: "expected_revision", Code: "INVALID_REVISION", Message: "Укажите положительный номер версии профиля",
	}}
}

type accountAction struct {
	ExpectedRevision requestField[int64]  `json:"expected_revision"`
	CurrentPassword  requestField[string] `json:"current_password"`
}

func (in accountAction) Validate() []httpx.FieldError {
	fields := validateRevision(in.ExpectedRevision.value)
	return append(fields, required("current_password", in.CurrentPassword.value)...)
}

type emailChangeRequest struct {
	accountAction
	NewEmail requestField[string] `json:"new_email"`
}

func (in emailChangeRequest) Validate() []httpx.FieldError {
	return append(in.accountAction.Validate(), required("new_email", in.NewEmail.value)...)
}

type deleteAccountRequest struct {
	accountAction
	Confirm requestField[bool] `json:"confirm"`
}

func (in deleteAccountRequest) Validate() []httpx.FieldError {
	fields := in.accountAction.Validate()
	if !in.Confirm.value {
		fields = append(fields, httpx.FieldError{
			Field: "confirm", Code: "CONFIRMATION_REQUIRED", Message: "Подтвердите удаление аккаунта",
		})
	}
	return fields
}

func profileResult(user application.User, err error) (httpx.Response, error) {
	if err != nil {
		return httpx.Response{}, err
	}
	return httpx.OK(userResponse{
		ID:         user.ID,
		Email:      user.Email,
		Verified:   user.Verified,
		Name:       user.Name,
		RegionCode: user.RegionCode,
		Timezone:   user.Timezone,
		Revision:   user.Revision,
	}), nil
}

func (h handlers) updateProfile(r *http.Request, p identity.Principal) (httpx.Response, error) {
	var in updateProfileRequest
	if err := httpx.DecodeJSON(r, &in, maxBodyBytes); err != nil {
		return httpx.Response{}, err
	}
	patch := application.ProfilePatch{
		ExpectedRevision: in.ExpectedRevision.value,
		Name:             in.Name.optional(),
		RegionCode:       in.RegionCode.optional(),
		Timezone:         in.Timezone.optional(),
	}
	return profileResult(h.service.UpdateProfile(r.Context(), p, patch))
}

func (h handlers) requestEmailChange(r *http.Request, p identity.Principal) (httpx.Response, error) {
	var in emailChangeRequest
	if err := httpx.DecodeJSON(r, &in, maxBodyBytes); err != nil {
		return httpx.Response{}, err
	}
	err := h.service.RequestEmailChange(
		r.Context(),
		p,
		in.CurrentPassword.value,
		in.NewEmail.value,
		in.ExpectedRevision.value,
	)
	return httpx.Accepted(acceptedResponse{Status: "accepted"}), err
}

func (h handlers) confirmEmailChange(r *http.Request, p identity.Principal) (httpx.Response, error) {
	var in verifyRequest
	if err := httpx.DecodeJSON(r, &in, maxBodyBytes); err != nil {
		return httpx.Response{}, err
	}
	return profileResult(h.service.ConfirmEmailChange(r.Context(), p, in.Token.value))
}

func (h handlers) deleteAccount(r *http.Request, p identity.Principal) (httpx.Response, error) {
	var in deleteAccountRequest
	if err := httpx.DecodeJSON(r, &in, maxBodyBytes); err != nil {
		return httpx.Response{}, err
	}
	err := h.service.DeleteAccount(
		r.Context(),
		p,
		in.CurrentPassword.value,
		in.Confirm.value,
		in.ExpectedRevision.value,
	)
	return endedSession(r, p, err)
}

type regionResponse struct {
	Code string `json:"code"`
	Name string `json:"name"`
}

func listRegions(*http.Request) (httpx.Response, error) {
	all := regions.All()
	page := collection[regionResponse]{Items: make([]regionResponse, len(all))}
	for i, region := range all {
		page.Items[i] = regionResponse{Code: region.Code, Name: region.Name}
	}
	return httpx.OK(page), nil
}
