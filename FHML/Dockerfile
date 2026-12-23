FROM python:3.13-slim
WORKDIR /app
ENV PYTHONDONTWRITEBYTECODE=1 OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 ML_TOKEN_FILE=/run/secrets/ml-token
COPY requirements-sber.lock requirements-serving.lock ./
RUN pip install --no-cache-dir -r requirements-sber.lock -r requirements-serving.lock && pip check
COPY --chown=65532:65532 finance_ml ./finance_ml
COPY data/sber/calendar/plan.json data/sber/calendar/point.json data/sber/calendar/split.json data/sber/calendar/point.cbm data/sber/calendar/split.cbm ./data/sber/calendar/
RUN chmod 755 data data/sber data/sber/calendar && chmod 444 data/sber/calendar/* && chmod -R a+rX finance_ml
USER 65532:65532
HEALTHCHECK --interval=10s --timeout=3s --start-period=20s CMD python -c "from urllib.request import urlopen; urlopen('http://127.0.0.1:8000/health/ready',timeout=2).read()"
CMD ["python", "-m", "uvicorn", "finance_ml.serving.api:create_app", "--factory", "--host", "0.0.0.0", "--port", "8000", "--no-access-log", "--no-proxy-headers"]
