FROM python:3.12-slim
WORKDIR /srv/hosting
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY app ./app
RUN mkdir -p /srv/data/sites /srv/data/apps /srv/data/state && useradd --system --uid 10001 hosting && chown -R hosting:hosting /srv/hosting /srv/data
USER hosting
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 CMD ["python","-c","import urllib.request; urllib.request.urlopen('http://127.0.0.1:8090/health', timeout=3)"]
CMD ["uvicorn","app.main:app","--host","0.0.0.0","--port","8090"]
