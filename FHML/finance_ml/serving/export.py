import os
import secrets
from datetime import date, timedelta
from pathlib import Path
from tempfile import NamedTemporaryFile
from unittest.mock import patch

from ..files import write_json
from .api import create_app
from .forecast import SCHEMA, VERSION, Forecaster, Request, periods


def export():
    with NamedTemporaryFile() as tmp, patch.dict(os.environ, {"ML_TOKEN_FILE": tmp.name}):
        tmp.write(secrets.token_hex(32).encode())
        tmp.flush()
        schema = create_app().openapi()
    auth = "ServiceToken"
    schema["components"]["securitySchemes"] = {auth: {"type": "http", "scheme": "bearer"}}
    post = schema["paths"]["/internal/v1/forecast"]["post"]
    post["security"] = [{auth: []}]
    for code, detail in {
        401: "Invalid worker credential",
        409: "Pinned model unavailable",
        413: "Length missing or exceeds 131072 bytes",
        415: "JSON required",
        422: "Invalid history, periods, schema or money range",
    }.items():
        post["responses"][str(code)] = {"description": detail}
    write_json(Path("api/forecast.openapi.json"), schema)

    d = date(2028, 2, 14)
    days = []
    for i in range(120, 0, -1):
        amount = "0.00" if i % 4 == 0 else f"{120 + i % 13 * 20}.00"
        days.append(
            dict(
                date=str(d - i * timedelta(days=1)),
                observed=True,
                purchases=amount,
                refunds="0.00",
                purchase_count=int(amount != "0.00"),
                max_purchase=amount,
            )
        )
    req = Request(
        schema_version=SCHEMA,
        requested_model_version=VERSION,
        request_id="1475be18-5ba2-45a2-a917-eec724f34cd7",
        as_of=str(d),
        currency="RUB",
        history=days,
        periods=periods(d),
    )
    write_json(Path("api/example-request.json"), req.model_dump(by_alias=True))
    write_json(Path("api/example-response.json"), Forecaster()(req).model_dump(by_alias=True))


if __name__ == "__main__":
    export()
