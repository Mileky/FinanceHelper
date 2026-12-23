import os
from hmac import compare_digest
from pathlib import Path

from fastapi import FastAPI, HTTPException
from fastapi import Request as HTTPRequest
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse

from .forecast import BUNDLE, VERSION, Forecaster, Request, Response


def create_app():
    token = Path(os.environ["ML_TOKEN_FILE"]).read_text().strip()
    if not token.isascii() or len(token) < 32:
        raise ValueError("Invalid service token")
    predict = Forecaster()
    app = FastAPI(
        title="FinanceHelperML", version="1", docs_url=None, redoc_url=None, openapi_url=None
    )

    @app.middleware("http")
    async def guard(req: HTTPRequest, call_next):
        if req.url.path == "/internal/v1/forecast":
            if not compare_digest(
                req.headers.get("authorization", "").encode(), ("Bearer " + token).encode()
            ):
                return JSONResponse({"code": "UNAUTHORIZED"}, 401)
            if req.headers.get("content-type", "").split(";")[0].strip() != "application/json":
                return JSONResponse({"code": "JSON_REQUIRED"}, 415)
            size = req.headers.get("content-length", "")
            if (
                not size.isascii()
                or not size.isdigit()
                or len(size) > 6
                or int(size) > 131072
                or "transfer-encoding" in req.headers
            ):
                return JSONResponse({"code": "INVALID_SIZE"}, 413)
        return await call_next(req)

    @app.exception_handler(RequestValidationError)
    async def invalid(req, exc):
        return JSONResponse({"code": "INVALID_REQUEST"}, 422)

    @app.get("/health/ready")
    def ready():
        return {"model_version": VERSION, "artifact_sha256": BUNDLE}

    @app.post("/internal/v1/forecast", response_model=Response)
    def forecast(body: Request):
        if body.requested_model_version != VERSION:
            raise HTTPException(409, "VERSION_UNAVAILABLE")
        try:
            return predict(body)
        except ArithmeticError as exc:
            raise HTTPException(422, "AMOUNT_RANGE") from exc

    return app
