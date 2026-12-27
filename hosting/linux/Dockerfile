FROM python:3.12-slim
RUN apt-get update && apt-get install -y --no-install-recommends podman ca-certificates && rm -rf /var/lib/apt/lists/*
WORKDIR /srv/hosting
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY app ./app
COPY web ./web
RUN mkdir -p /srv/data/sites /srv/data/apps /srv/data/state /srv/data/workloads /srv/data/caddy && useradd --system --uid 10001 hosting && chown -R hosting:hosting /srv/hosting /srv/data
USER hosting
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 CMD ["python","-m","app.healthcheck"]
CMD ["uvicorn","app.main:app","--host","0.0.0.0","--port","8090"]
