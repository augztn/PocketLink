from __future__ import annotations
import asyncio, hmac, io, json, os, re, secrets, shutil, sqlite3, threading, time, uuid, zipfile, urllib.request
from urllib.parse import quote, urlparse
from pathlib import Path
from contextlib import contextmanager
from fastapi import FastAPI, Depends, Header, HTTPException, UploadFile, File, Request, WebSocket
from fastapi.responses import FileResponse
from starlette.background import BackgroundTask
from pydantic import BaseModel, Field, SecretStr
from cryptography.fernet import Fernet, InvalidToken
from app.runner import WorkloadRunner, RunnerError, RunnerCancelled
from app.sftp_store import SFTPStore, SFTPUserError
from app.ssh_terminal import create_terminal_ssh_listener
from app.metrics_alerts import ensure_schema as ensure_metrics_alert_schema, evaluate_sample as evaluate_metrics_alerts, list_alerts as list_metrics_alerts
from app.application_backup import BackupError, create_backup, restore_backup
ROOT=Path(os.getenv("POCKETLINK_HOSTING_DATA","/srv/data")).resolve()
DB=ROOT/"state"/"hosting.sqlite3"; TOKEN=os.getenv("POCKETLINK_HOSTING_TOKEN","")
SECRET_KEY=os.getenv("POCKETLINK_HOSTING_SECRET_KEY","")
MAX_SECRET_COUNT=128; MAX_SECRET_VALUE_BYTES=16*1024; MAX_SECRET_TOTAL_BYTES=256*1024
MAX_BYTES=512*1024*1024; MAX_FILES=10000; MAX_UPLOAD_BYTES=64*1024*1024
MAX_WEBHOOK_PENDING_PER_APP=100; MAX_WEBHOOK_PENDING_GLOBAL=500
SLUG=re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,46}[a-z0-9])?$")
RESERVED={"api","auth","health","login","mcp","share","static","hosting"}
app=FastAPI(title="PocketLink Hosting Agent",version="1.1.0")
runner=WorkloadRunner(ROOT)
sftp_store=SFTPStore(ROOT/"sftp")
SFTP_PORT=int(os.getenv("POCKETLINK_SFTP_HOST_PORT",os.getenv("POCKETLINK_SFTP_LISTEN_PORT","8022")))
if not 1 <= SFTP_PORT <= 65535:
 raise RuntimeError("POCKETLINK_SFTP_HOST_PORT must be between 1 and 65535")
SFTP_PUBLIC_HOST=os.getenv("POCKETLINK_SFTP_PUBLIC_HOST","").strip()
SSH_TERMINAL_PORT=int(os.getenv("POCKETLINK_SSH_TERMINAL_PORT","8023"))
if not 1 <= SSH_TERMINAL_PORT <= 65535:
 raise RuntimeError("POCKETLINK_SSH_TERMINAL_PORT must be between 1 and 65535")
SSH_TERMINAL_HOST=os.getenv("POCKETLINK_SSH_TERMINAL_LISTEN_ADDRESS","0.0.0.0")
MAX_APP_TERMINAL_SSH_KEYS=50
CADDY_ENABLED=os.getenv("POCKETLINK_CADDY_ENABLED","0")=="1"
WEBHOOK_DOMAIN=os.getenv("POCKETLINK_GITHUB_WEBHOOK_DOMAIN","").strip().lower().rstrip(".")
_build_cancel_lock=threading.Lock()
_build_cancel_events:dict[str,threading.Event]={}
_schedule_stop=threading.Event()
_schedule_thread:threading.Thread|None=None
_terminal_semaphore=asyncio.Semaphore(4)
_terminal_recovery_ready=False
_ssh_terminal_listener=None
_ssh_terminal_fingerprint=None
_ssh_terminal_connections:set= set()
_ssh_terminal_error="SSH terminal listener has not started."

class DeploymentBodyLimit:
 def __init__(self,app,limit:int):
  self.app=app; self.limit=limit
 async def __call__(self,scope,receive,send):
  path=scope.get("path","")
  webhook=bool(re.fullmatch(r"/webhooks/github/[a-f0-9]{32}",path))
  restore=path=="/api/apps/restore"
  deployment=bool(re.fullmatch(r"/api/apps/[^/]+/deploy(?:/(?:github|source))?",path))
  if scope["type"]!="http" or scope.get("method")!="POST" or not (webhook or restore or deployment):
   await self.app(scope,receive,send); return
  limit=1024*1024 if webhook else MAX_ARCHIVE_BYTES+1024*1024 if restore else self.limit
  detail=("Webhook request exceeds the 1 MiB request limit" if webhook else
          "Backup restore request exceeds the 1 GiB request limit" if restore else
          "Deployment request exceeds the 65 MiB request limit")
  headers={key.lower():value for key,value in scope.get("headers",[])}
  declared=headers.get(b"content-length")
  if declared:
   try: too_large=int(declared)>limit
   except ValueError: too_large=True
   if too_large:
    body=json.dumps({"detail":detail}).encode("utf-8")
    await send({"type":"http.response.start","status":413,"headers":[(b"content-type",b"application/json"),(b"content-length",str(len(body)).encode())]})
    await send({"type":"http.response.body","body":body})
    return
  received=0
  async def limited_receive():
   nonlocal received
   message=await receive()
   if message["type"]=="http.request":
    received+=len(message.get("body",b""))
    if received>limit:
     
     raise HTTPException(413,detail)
   return message
  try: await self.app(scope,limited_receive,send)
  except HTTPException as error:
   if error.status_code!=413: raise
   body=json.dumps({"detail":detail}).encode("utf-8")
   await send({"type":"http.response.start","status":413,"headers":[(b"content-type",b"application/json"),(b"content-length",str(len(body)).encode())]})
   await send({"type":"http.response.body","body":body})

app.add_middleware(DeploymentBodyLimit,limit=65*1024*1024)

WEB_UI_FILE = Path(__file__).resolve().parent.parent / "web" / "index.html"


def _web_dashboard_response():
 if not WEB_UI_FILE.is_file():
  raise HTTPException(503, "PocketLink Hosting web dashboard is not installed.")
 return FileResponse(
  WEB_UI_FILE,
  media_type="text/html; charset=utf-8",
  headers={
   "Cache-Control": "no-store",
   "X-Content-Type-Options": "nosniff",
   "Referrer-Policy": "no-referrer",
   "Content-Security-Policy": "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; connect-src 'self'; img-src 'self' data:; object-src 'none'; base-uri 'none'; frame-ancestors 'none'",
  },
 )


@app.get("/", include_in_schema=False)
@app.get("/dashboard", include_in_schema=False)
def web_dashboard():
 return _web_dashboard_response()

@contextmanager
def database():
 ROOT.mkdir(parents=True,exist_ok=True); DB.parent.mkdir(parents=True,exist_ok=True)
 c=sqlite3.connect(DB); c.row_factory=sqlite3.Row
 try:
  c.execute("PRAGMA foreign_keys=ON")
  c.execute("CREATE TABLE IF NOT EXISTS apps(id TEXT PRIMARY KEY,name TEXT NOT NULL,slug TEXT UNIQUE NOT NULL,kind TEXT NOT NULL,runtime TEXT NOT NULL,state TEXT NOT NULL,created INTEGER NOT NULL,release TEXT)")
  c.execute("CREATE TABLE IF NOT EXISTS releases(id TEXT PRIMARY KEY,app_id TEXT NOT NULL,created INTEGER NOT NULL,files INTEGER NOT NULL,bytes INTEGER NOT NULL,active INTEGER NOT NULL)")
  c.execute("CREATE TABLE IF NOT EXISTS app_secrets(app_id TEXT NOT NULL,name TEXT NOT NULL,ciphertext TEXT NOT NULL,updated INTEGER NOT NULL,PRIMARY KEY(app_id,name))")
  c.execute("CREATE TABLE IF NOT EXISTS workload_deployments(id TEXT PRIMARY KEY,app_id TEXT NOT NULL,created INTEGER NOT NULL,runtime TEXT NOT NULL,source_path TEXT NOT NULL,state TEXT NOT NULL,container_name TEXT,port INTEGER,active INTEGER NOT NULL DEFAULT 1)")
  c.execute("CREATE TABLE IF NOT EXISTS app_domains(domain TEXT PRIMARY KEY,app_id TEXT NOT NULL UNIQUE,created INTEGER NOT NULL)")
  c.execute("CREATE TABLE IF NOT EXISTS app_webhooks(app_id TEXT PRIMARY KEY,repository TEXT NOT NULL,repository_url TEXT NOT NULL,branch TEXT NOT NULL,secret_ciphertext TEXT NOT NULL,created INTEGER NOT NULL,enabled INTEGER NOT NULL DEFAULT 1)")
  c.execute("CREATE TABLE IF NOT EXISTS webhook_deliveries(delivery_id TEXT PRIMARY KEY,app_id TEXT NOT NULL,repository TEXT NOT NULL,branch TEXT NOT NULL,status TEXT NOT NULL,created INTEGER NOT NULL,updated INTEGER NOT NULL,error TEXT)")
  c.execute("CREATE TABLE IF NOT EXISTS build_runs(id TEXT PRIMARY KEY,app_id TEXT NOT NULL,created INTEGER NOT NULL,runtime TEXT NOT NULL,status TEXT NOT NULL,log TEXT NOT NULL DEFAULT '')")
  c.execute("CREATE TABLE IF NOT EXISTS workload_resource_limits(app_id TEXT PRIMARY KEY,memory_mib INTEGER NOT NULL,cpu_cores REAL NOT NULL,pids INTEGER NOT NULL,updated INTEGER NOT NULL)")
  c.execute("CREATE TABLE IF NOT EXISTS workload_health_checks(app_id TEXT PRIMARY KEY,path TEXT NOT NULL,expected_status INTEGER,request_timeout_seconds REAL NOT NULL,startup_timeout_seconds REAL NOT NULL,updated INTEGER NOT NULL)")
  c.execute("CREATE TABLE IF NOT EXISTS workload_health_recovery(app_id TEXT PRIMARY KEY,enabled INTEGER NOT NULL DEFAULT 0,failure_threshold INTEGER NOT NULL DEFAULT 3,check_interval_seconds INTEGER NOT NULL DEFAULT 30,cooldown_seconds INTEGER NOT NULL DEFAULT 300,consecutive_failures INTEGER NOT NULL DEFAULT 0,last_check INTEGER,last_recovery INTEGER,recovery_window_started INTEGER,recovery_attempts INTEGER NOT NULL DEFAULT 0,last_status TEXT NOT NULL DEFAULT 'disabled',last_error TEXT)")
  c.execute("CREATE TABLE IF NOT EXISTS app_schedules(id TEXT PRIMARY KEY,app_id TEXT NOT NULL,action TEXT NOT NULL,interval_seconds INTEGER NOT NULL,next_run INTEGER NOT NULL,enabled INTEGER NOT NULL DEFAULT 1,created INTEGER NOT NULL,updated INTEGER NOT NULL,last_run INTEGER,last_status TEXT NOT NULL DEFAULT 'pending',last_error TEXT)")
  c.execute("CREATE INDEX IF NOT EXISTS idx_app_schedules_due ON app_schedules(enabled,next_run)")
  c.execute("CREATE TABLE IF NOT EXISTS workload_metric_samples(id INTEGER PRIMARY KEY AUTOINCREMENT,app_id TEXT NOT NULL,sampled_at INTEGER NOT NULL,cpu_percent REAL,memory_usage_bytes INTEGER,memory_limit_bytes INTEGER,memory_percent REAL,network_rx_bytes INTEGER,network_tx_bytes INTEGER,block_read_bytes INTEGER,block_write_bytes INTEGER,process_count INTEGER)")
  c.execute("CREATE TABLE IF NOT EXISTS app_terminal_ssh_keys(id TEXT PRIMARY KEY,app_id TEXT NOT NULL,key_type TEXT NOT NULL,fingerprint TEXT NOT NULL,public_key TEXT NOT NULL,created INTEGER NOT NULL,UNIQUE(app_id,fingerprint))")
  c.execute("CREATE INDEX IF NOT EXISTS idx_app_terminal_ssh_keys_app ON app_terminal_ssh_keys(app_id,created)")
  c.execute("CREATE INDEX IF NOT EXISTS idx_workload_metric_samples_app_time ON workload_metric_samples(app_id,sampled_at DESC,id DESC)")
  ensure_metrics_alert_schema(c)
  c.commit()
  yield c
  c.commit()
 except Exception:
  c.rollback()
  raise
 finally:
  c.close()

def auth(authorization:str|None=Header(default=None)):
 if not TOKEN: raise HTTPException(503,"Hosting API token is not configured")
 if len(TOKEN.encode("utf-8")) < 32:
  raise HTTPException(503,"Hosting API token must contain at least 32 bytes; generate one with: openssl rand -hex 32")
 scheme,separator,supplied=(authorization or "").partition(" ")
 if not separator or scheme.lower()!="bearer" or not supplied or any(ch.isspace() for ch in supplied):
  raise HTTPException(401,"Authorization must use a Bearer token")
 if not hmac.compare_digest(supplied,TOKEN): raise HTTPException(401,"Invalid hosting token")
class AppDraft(BaseModel):
 name:str=Field(min_length=1,max_length=64)
 slug:str=Field(min_length=1,max_length=48)
 kind:str="website"
 runtime:str="static"
class GitHubDeploy(BaseModel):
 repository_url:str=Field(min_length=1,max_length=300)
 branch:str=Field(default="main",min_length=1,max_length=128)
 access_token:SecretStr|None=Field(default=None,min_length=20,max_length=512)
class RollbackRequest(BaseModel):
 release_id:str=Field(min_length=32,max_length=32,pattern=r"^[a-f0-9]{32}$")
class ResourceLimitsBody(BaseModel):
 memory_mib:int=Field(ge=64,le=8192)
 cpu_cores:float=Field(ge=0.1,le=8.0)
 pids:int=Field(ge=16,le=1024)
class DatabaseCreateBody(BaseModel):
 name:str=Field(min_length=1,max_length=48,pattern=r"^[a-z][a-z0-9_-]{0,47}$")


class DatabaseQueryBody(BaseModel):
 query:str=Field(min_length=1,max_length=4096)
 max_rows:int=Field(default=100,ge=1,le=100)


class HealthCheckBody(BaseModel):
 path:str=Field(default="/",min_length=1,max_length=256,pattern=r"^/[A-Za-z0-9._~!()*+,;=:@/-]*$")
 expected_status:int|None=Field(default=None,ge=200,le=499)
 request_timeout_seconds:float=Field(default=1.0,ge=0.2,le=5.0)
 startup_timeout_seconds:float=Field(default=20.0,ge=1.0,le=120.0)
class HealthRecoveryBody(BaseModel):
 enabled:bool=False
 failure_threshold:int=Field(default=3,ge=2,le=10)
 check_interval_seconds:int=Field(default=30,ge=15,le=300)
 cooldown_seconds:int=Field(default=300,ge=60,le=3600)
class ScheduleDraft(BaseModel):
 action:str=Field(pattern=r"^(start|stop|restart)$")
 interval_seconds:int=Field(ge=300,le=2592000)
class ScheduleUpdate(BaseModel):
 enabled:bool
class SecretBody(BaseModel):
 name:str=Field(min_length=1,max_length=128,pattern=r"^[A-Z_][A-Z0-9_]*$")
 value:str=Field(min_length=1,max_length=MAX_SECRET_VALUE_BYTES)
class SFTPUserDraft(BaseModel):
 username:str=Field(min_length=3,max_length=32,pattern=r"^[a-z][a-z0-9_-]{2,31}$")
 password:str=Field(min_length=16,max_length=128)
 writable:bool=False
class SFTPUserUpdate(BaseModel):
 enabled:bool|None=None
 writable:bool|None=None
 password:str|None=Field(default=None,min_length=16,max_length=128)
class SFTPPublicKeyBody(BaseModel):
 public_key:str=Field(min_length=80,max_length=16384)

def secret_cipher()->Fernet:
 if not SECRET_KEY:
  raise HTTPException(503,"Write-only secret storage is not configured; set POCKETLINK_HOSTING_SECRET_KEY")
 try:
  return Fernet(SECRET_KEY.encode("ascii"))
 except (ValueError,UnicodeEncodeError):
  raise HTTPException(503,"POCKETLINK_HOSTING_SECRET_KEY is invalid; generate it with Fernet.generate_key()")

def secret_store_ready()->bool:
 try:
  secret_cipher()
  return True
 except HTTPException:
  return False
@app.websocket("/api/apps/{aid}/terminal")
async def workload_terminal(websocket: WebSocket, aid: str):
 await websocket.accept()
 authorization=websocket.headers.get("authorization")
 try:
  auth(authorization)
 except HTTPException:
  await websocket.close(code=4401)
  return
 if not _terminal_recovery_ready or not runner.available():
  await websocket.close(code=1013)
  return
 try:
  await asyncio.wait_for(_terminal_semaphore.acquire(),timeout=5)
 except asyncio.TimeoutError:
  await websocket.close(code=4429)
  return
 session_name=None
 process=None
 try:
  application,deployment=workload_row(aid)
  if application["runtime"]=="static":
   await websocket.close(code=4400)
   return
  observed=await asyncio.to_thread(runner.status,aid)
  if observed.get("running") is not True:
   await websocket.close(code=4409)
   return
  source=(ROOT/deployment["source_path"]).resolve()
  if ROOT not in source.parents or not source.is_dir():
   await websocket.close(code=4404)
   return
  session_name=await asyncio.to_thread(
   runner.create_terminal_session,aid,application["runtime"],source
  )
  process=await asyncio.create_subprocess_exec(
   "podman","--remote","--url","unix://"+runner.socket,"attach",session_name,
   stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE,
   stderr=asyncio.subprocess.STDOUT,
  )
  await websocket.send_json({"type":"ready","rows":24,"columns":80})

  async def stream_output():
   total=0
   while True:
    chunk=await process.stdout.read(4096)
    if not chunk:
     return
    total+=len(chunk)
    if total>4*1024*1024:
     raise RuntimeError("Terminal output limit exceeded")
    await websocket.send_bytes(chunk)

  async def stream_input():
   total_input=0
   while True:
    message=await asyncio.wait_for(websocket.receive(),timeout=900)
    if message["type"]=="websocket.disconnect":
     return
    payload=message.get("bytes")
    if payload is not None:
     total_input+=len(payload)
     if len(payload)>64*1024:
      raise RuntimeError("Terminal input frame too large")
     if total_input>1024*1024:
      raise RuntimeError("Terminal input limit exceeded")
     if process.stdin is None:
      return
     process.stdin.write(payload)
     await process.stdin.drain()
     continue
    text=message.get("text")
    if text is None or len(text)>1024:
     raise RuntimeError("Invalid terminal control message")
    try:
     control=json.loads(text)
    except ValueError as error:
     raise RuntimeError("Invalid terminal control message") from error
    if not isinstance(control,dict) or control.get("type")!="resize":
     raise RuntimeError("Unsupported terminal control message")
    rows=control.get("rows")
    columns=control.get("columns")
    if type(rows) is not int or type(columns) is not int:
     raise RuntimeError("Invalid terminal dimensions")
    await asyncio.to_thread(runner.resize_terminal_session,session_name,rows,columns)

  output_task=asyncio.create_task(stream_output())
  input_task=asyncio.create_task(stream_input())
  process_task=asyncio.create_task(process.wait())
  done,pending=await asyncio.wait(
   {output_task,input_task,process_task},return_when=asyncio.FIRST_COMPLETED
  )
  if input_task not in done:
   if process_task in done:
    await output_task
   elif output_task in done:
    await asyncio.wait_for(process_task,timeout=3)
  for task in pending:
   task.cancel()
  await asyncio.gather(*pending,return_exceptions=True)
  for task in done:
   error=task.exception()
   if error is not None:
    raise error
  if process.returncode is not None:
   try:
    await websocket.send_json({"type":"exit","code":process.returncode})
   except Exception:
    pass
 except HTTPException:
  try: await websocket.close(code=4404)
  except Exception: pass
 except Exception:
  try: await websocket.close(code=1011)
  except Exception: pass
 finally:
  if process is not None and process.returncode is None:
   try: process.terminate()
   except ProcessLookupError: pass
   try: await asyncio.wait_for(process.wait(),timeout=3)
   except asyncio.TimeoutError:
    process.kill()
    try: await asyncio.wait_for(process.wait(),timeout=3)
    except asyncio.TimeoutError: pass
  if session_name is not None:
   try: await asyncio.to_thread(runner.remove_terminal_session,session_name)
   except RunnerError: pass
  _terminal_semaphore.release()

@app.get("/health")
def health(): return {"status":"ok","service":"pocketlink-hosting-agent"}
@app.get("/api/capabilities",dependencies=[Depends(auth)])
def capabilities():
 return {
  "platform":"linux",
  "static_websites":True,
  "zip_deployment":True,
  "public_github_deployment":True,
  "write_only_secrets":secret_store_ready(),
  "node_runtime":runner.available() and runner.supports("node"),
  "python_runtime":runner.available() and runner.supports("python"),
  "go_runtime":runner.available() and runner.supports("go"),
  "php_runtime":runner.available() and runner.supports("php"),
  "bun_runtime":runner.available() and runner.supports("bun"),
  "deno_runtime":runner.available() and runner.supports("deno"),
  "telegram_bots":runner.available(),
  "persistent_app_data":True,
  "workload_metrics_history":True,
  "workload_health_recovery":True,
  "workload_health_recovery_opt_in":True,
  "workload_metrics_alerts":True,
  "workload_scheduling":True,
  "workload_scheduling_min_interval_seconds":300,
  "workload_scheduling_max_interval_seconds":2592000,
  "workload_metrics_alert_threshold_percent":90,
  "workload_metrics_alert_consecutive_samples":3,
  "workload_metrics_history_retention_samples":1440,
  "sftp_service":True,
  "sftp_port":SFTP_PORT,
  "ssh_terminal":_ssh_terminal_listener is not None and runner.available() and _terminal_recovery_ready,
  "ssh_terminal_port":SSH_TERMINAL_PORT,
  "ssh_terminal_host_key_fingerprint":_ssh_terminal_fingerprint,
  "ssh_terminal_reason":None if _ssh_terminal_listener is not None and runner.available() and _terminal_recovery_ready else (
   _ssh_terminal_error if _ssh_terminal_listener is None else
   "Rootless Podman is unavailable." if not runner.available() else
   "Terminal session recovery did not complete; restart the hosting agent after fixing Podman."
  ),
  "workload_terminal":runner.available() and _terminal_recovery_ready,
  "workload_terminal_reason":None if runner.available() and _terminal_recovery_ready else (
   "Rootless Podman is unavailable." if not runner.available() else
   "Terminal recovery did not complete; restart the hosting agent after fixing Podman."
  ),
  "custom_domains":CADDY_ENABLED,
  "automatic_https":CADDY_ENABLED,
  "github_webhooks":CADDY_ENABLED and bool(WEBHOOK_DOMAIN),
  "github_webhook_reason":None if CADDY_ENABLED and WEBHOOK_DOMAIN else "Set POCKETLINK_GITHUB_WEBHOOK_DOMAIN and point its DNS to this host to receive GitHub pushes.",
  "dynamic_runtime_reason":None if runner.available() else "Configure the dedicated-user rootless Podman socket and shared data path."
 }
@app.get("/api/apps/{aid}/terminal/ssh-keys",dependencies=[Depends(auth)])
def list_app_terminal_ssh_keys(aid:str):
 with database() as c:
  if not c.execute("SELECT 1 FROM apps WHERE id=?",(aid,)).fetchone():
   raise HTTPException(404,"Application not found")
  rows=c.execute("SELECT id,key_type,fingerprint,created FROM app_terminal_ssh_keys WHERE app_id=? ORDER BY created,id",(aid,)).fetchall()
 return {"items":[dict(row) for row in rows],"username":_app_terminal_ssh_username(aid),"port":SSH_TERMINAL_PORT}


@app.post("/api/apps/{aid}/terminal/ssh-keys",dependencies=[Depends(auth)])
def add_app_terminal_ssh_key(aid:str,body:SFTPPublicKeyBody):
 with database() as c:
  application=c.execute("SELECT id,slug,runtime FROM apps WHERE id=?",(aid,)).fetchone()
 if not application:
  raise HTTPException(404,"Application not found")
 if application["runtime"]=="static":
  raise HTTPException(409,"SSH terminal requires a dynamic workload runtime")
 try:
  canonical,key_type,fingerprint=sftp_store._parse_public_key(body.public_key)
 except SFTPUserError as error:
  raise HTTPException(error.status_code,str(error)) from error
 key_id=uuid.uuid4().hex
 now=int(time.time())
 try:
  with database() as c:
   count=c.execute("SELECT COUNT(*) FROM app_terminal_ssh_keys WHERE app_id=?",(aid,)).fetchone()[0]
   if count>=MAX_APP_TERMINAL_SSH_KEYS:
    raise HTTPException(409,f"An application can have at most {MAX_APP_TERMINAL_SSH_KEYS} SSH keys")
   c.execute("INSERT INTO app_terminal_ssh_keys(id,app_id,key_type,fingerprint,public_key,created) VALUES(?,?,?,?,?,?)",
             (key_id,aid,key_type,fingerprint,canonical,now))
 except sqlite3.IntegrityError as error:
  raise HTTPException(409,"This SSH public key is already registered for the application") from error
 return {"key":{"id":key_id,"key_type":key_type,"fingerprint":fingerprint,"created":now},
         "username":application["slug"],"port":SSH_TERMINAL_PORT}


@app.delete("/api/apps/{aid}/terminal/ssh-keys/{key_id}",dependencies=[Depends(auth)])
def delete_app_terminal_ssh_key(aid:str,key_id:str):
 if not re.fullmatch(r"[a-f0-9]{32}",key_id):
  raise HTTPException(400,"Invalid SSH key identifier")
 with database() as c:
  if not c.execute("SELECT 1 FROM apps WHERE id=?",(aid,)).fetchone():
   raise HTTPException(404,"Application not found")
  deleted=c.execute("DELETE FROM app_terminal_ssh_keys WHERE app_id=? AND id=?",(aid,key_id))
  if deleted.rowcount!=1:
   raise HTTPException(404,"SSH public key not found")
 return {"deleted":True,"key_id":key_id}


def _app_terminal_ssh_username(aid:str)->str|None:
 with database() as c:
  row=c.execute("SELECT slug FROM apps WHERE id=?",(aid,)).fetchone()
 return row["slug"] if row else None


def _validate_app_terminal_ssh_key(username:str,public_key:str)->bool:
 if not isinstance(username,str) or not SLUG.fullmatch(username):
  return False
 try:
  with database() as c:
   rows=c.execute("SELECT k.public_key FROM app_terminal_ssh_keys k JOIN apps a ON a.id=k.app_id WHERE a.slug=?",
                  (username,)).fetchall()
  return any(hmac.compare_digest(public_key.strip(),row["public_key"]) for row in rows)
 except (OSError,sqlite3.Error):
  return False


async def _run_app_terminal_ssh(process):
 global _terminal_semaphore
 session_name=None
 podman_process=None
 acquired=False
 try:
  # SSH terminal is interactive shell-only. Reject exec, subsystem, and no-PTY sessions.
  if process.command is not None or process.subsystem is not None or process.term_type is None:
   process.stderr.write(b"Only an interactive PTY shell is supported; exec and subsystems are disabled.\\r\\n")
   process.exit(126)
   return
  username=process.get_extra_info("username")
  with database() as c:
   application=c.execute("SELECT * FROM apps WHERE slug=?",(username,)).fetchone()
  if not application or application["runtime"]=="static":
   process.stderr.write(b"Unknown dynamic application.\\r\\n")
   process.exit(1)
   return
  if not _terminal_recovery_ready or not runner.available():
   process.stderr.write(b"Workload terminal is unavailable.\\r\\n")
   process.exit(1)
   return
  try:
   await asyncio.wait_for(_terminal_semaphore.acquire(),timeout=5)
   acquired=True
  except asyncio.TimeoutError:
   process.stderr.write(b"Terminal capacity reached.\\r\\n")
   process.exit(1)
   return
  try:
   app, deployment=workload_row(application["id"])
   observed=await asyncio.to_thread(runner.status,application["id"])
   if observed.get("running") is not True:
    process.stderr.write(b"Application is not running.\\r\\n")
    process.exit(1)
    return
   source=(ROOT/deployment["source_path"]).resolve()
   if ROOT not in source.parents or not source.is_dir():
    process.stderr.write(b"Application source is unavailable.\\r\\n")
    process.exit(1)
    return
   session_name=await asyncio.to_thread(runner.create_terminal_session,app["id"],app["runtime"],source)
   podman_process=await asyncio.create_subprocess_exec(
    "podman","--remote","--url","unix://"+runner.socket,"attach",session_name,
    stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE,stderr=asyncio.subprocess.STDOUT,
   )
   width,height,_,_=process.term_size
   await asyncio.to_thread(runner.resize_terminal_session,session_name,
                           max(2,min(200,height or 24)),max(2,min(400,width or 80)))
   async def to_ssh():
    total=0
    while True:
     chunk=await podman_process.stdout.read(4096)
     if not chunk:
      return
     total+=len(chunk)
     if total>4*1024*1024:
      raise RuntimeError("SSH terminal output limit exceeded")
     process.stdout.write(chunk)
     await process.stdout.drain()
   async def to_container():
    total=0
    while True:
     try:
      chunk=await asyncio.wait_for(process.stdin.read(32768),timeout=900)
     except asyncssh.TerminalSizeChanged as changed:
      await asyncio.to_thread(runner.resize_terminal_session,session_name,
                              max(2,min(200,changed.height)),max(2,min(400,changed.width)))
      continue
     if not chunk:
      return
     total+=len(chunk)
     if total>1024*1024:
      raise RuntimeError("SSH terminal input limit exceeded")
     if podman_process.stdin is None:
      return
     podman_process.stdin.write(chunk)
     await podman_process.stdin.drain()
   output_task=asyncio.create_task(to_ssh())
   input_task=asyncio.create_task(to_container())
   exit_task=asyncio.create_task(podman_process.wait())
   done,pending=await asyncio.wait({output_task,input_task,exit_task},return_when=asyncio.FIRST_COMPLETED)
   if exit_task in done and output_task not in done:
    await output_task
   for task in pending:
    task.cancel()
   await asyncio.gather(*pending,return_exceptions=True)
   for task in done:
    failure=task.exception()
    if failure is not None:
     raise failure
   process.exit(podman_process.returncode or 0)
  finally:
   if podman_process is not None and podman_process.returncode is None:
    podman_process.terminate()
    try:
     await asyncio.wait_for(podman_process.wait(),timeout=3)
    except asyncio.TimeoutError:
     podman_process.kill()
     try: await asyncio.wait_for(podman_process.wait(),timeout=3)
     except asyncio.TimeoutError: pass
   if session_name is not None:
    try: await asyncio.to_thread(runner.remove_terminal_session,session_name)
    except RunnerError: pass
 except (asyncssh.Error, OSError, RuntimeError, HTTPException):
  try:
   process.stderr.write(b"SSH terminal session ended unexpectedly.\\r\\n")
   process.exit(1)
  except Exception:
   pass
 finally:
  if acquired:
   _terminal_semaphore.release()


async def _start_ssh_terminal_listener():
 global _ssh_terminal_listener,_ssh_terminal_fingerprint,_ssh_terminal_error
 try:
  _ssh_terminal_listener,_ssh_terminal_fingerprint=await create_terminal_ssh_listener(
   key_path=ROOT/"state"/"ssh-terminal-host-ed25519",
   host=SSH_TERMINAL_HOST,port=SSH_TERMINAL_PORT,
   key_validator=_validate_app_terminal_ssh_key,
   process_factory=_run_app_terminal_ssh,
   connections=_ssh_terminal_connections,
  )
  _ssh_terminal_error=""
 except Exception as error:
  _ssh_terminal_listener=None
  _ssh_terminal_fingerprint=None
  _ssh_terminal_error=str(error)[:500]


async def _stop_ssh_terminal_listener():
 global _ssh_terminal_listener
 if _ssh_terminal_listener is not None:
  _ssh_terminal_listener.close()
  for connection in list(_ssh_terminal_connections):
   connection.close()
  if _ssh_terminal_connections:
   await asyncio.gather(*(connection.wait_closed() for connection in list(_ssh_terminal_connections)),
                        return_exceptions=True)
  await _ssh_terminal_listener.wait_closed()
  _ssh_terminal_listener=None


@app.on_event("startup")
async def start_ssh_terminal_listener():
 await _start_ssh_terminal_listener()


@app.on_event("shutdown")
async def stop_ssh_terminal_listener():
 await _stop_ssh_terminal_listener()


@app.get("/api/sftp/status",dependencies=[Depends(auth)])
def sftp_status():
 return {**sftp_store.status(SFTP_PORT),"host":SFTP_PUBLIC_HOST}


@app.post("/api/sftp/enable",dependencies=[Depends(auth)])
def enable_sftp():
 sftp_store.set_enabled(True)
 return {"enabled":True,"port":SFTP_PORT,"host":SFTP_PUBLIC_HOST}


@app.post("/api/sftp/disable",dependencies=[Depends(auth)])
def disable_sftp():
 sftp_store.set_enabled(False)
 return {"enabled":False}


@app.get("/api/sftp/users",dependencies=[Depends(auth)])
def list_sftp_users():
 return {"items":sftp_store.list_users()}


@app.post("/api/sftp/users",dependencies=[Depends(auth)])
def create_sftp_user(body:SFTPUserDraft):
 try:
  user=sftp_store.create_user(body.username,body.password,body.writable)
 except SFTPUserError as error:
  raise HTTPException(error.status_code,str(error)) from error
 return {"user":user,"created":True}


@app.patch("/api/sftp/users/{username}",dependencies=[Depends(auth)])
def update_sftp_user(username:str,body:SFTPUserUpdate):
 if not re.fullmatch(r"[a-z][a-z0-9_-]{2,31}",username):
  raise HTTPException(400,"Invalid SFTP username")
 try:
  user=sftp_store.update_user(username,**body.dict(exclude_unset=True))
 except SFTPUserError as error:
  raise HTTPException(error.status_code,str(error)) from error
 return {"user":user,"updated":True}


@app.delete("/api/sftp/users/{username}",dependencies=[Depends(auth)])
def delete_sftp_user(username:str):
 if not re.fullmatch(r"[a-z][a-z0-9_-]{2,31}",username):
  raise HTTPException(400,"Invalid SFTP username")
 try:
  sftp_store.delete_user(username)
 except SFTPUserError as error:
  raise HTTPException(error.status_code,str(error)) from error
 return {"deleted":True,"username":username}

@app.get("/api/sftp/users/{username}/keys",dependencies=[Depends(auth)])
def list_sftp_user_keys(username:str):
 try:
  return {"items":sftp_store.list_public_keys(username)}
 except SFTPUserError as error:
  raise HTTPException(error.status_code,str(error)) from error


@app.post("/api/sftp/users/{username}/keys",dependencies=[Depends(auth)])
def add_sftp_user_key(username:str,body:SFTPPublicKeyBody):
 try:
  key=sftp_store.add_public_key(username,body.public_key)
 except SFTPUserError as error:
  raise HTTPException(error.status_code,str(error)) from error
 return {"key":key,"created":True,"password_authentication":"disabled_for_account"}


@app.delete("/api/sftp/users/{username}/keys/{key_id}",dependencies=[Depends(auth)])
def delete_sftp_user_key(username:str,key_id:str):
 if not re.fullmatch(r"[a-f0-9]{32}",key_id):
  raise HTTPException(400,"Invalid SSH key identifier")
 try:
  sftp_store.remove_public_key(username,key_id)
 except SFTPUserError as error:
  raise HTTPException(error.status_code,str(error)) from error
 return {"deleted":True,"key_id":key_id}


@app.post("/api/apps",dependencies=[Depends(auth)])
def create(body:AppDraft):
 if not SLUG.fullmatch(body.slug) or body.slug in RESERVED: raise HTTPException(400,"Invalid or reserved slug")
 if body.kind not in {"website","telegram_bot"} or body.runtime not in {"static","node","python","go","php","bun","deno"}: raise HTTPException(400,"Unsupported workload type")
 if body.kind=="telegram_bot" and body.runtime=="static": raise HTTPException(400,"Telegram bots require a dynamic runtime")
 aid=uuid.uuid4().hex
 app_dir=ROOT/"apps"/aid
 app_dir.mkdir(parents=True,exist_ok=False)
 try:
  with database() as c:
   c.execute("INSERT INTO apps VALUES(?,?,?,?,?,?,?,NULL)",(aid,body.name,body.slug,body.kind,body.runtime,"draft",int(time.time())))
 except sqlite3.IntegrityError as error:
  shutil.rmtree(app_dir,ignore_errors=True)
  raise HTTPException(409,"Slug already exists") from error
 except Exception:
  shutil.rmtree(app_dir,ignore_errors=True)
  raise
 return {"app":{"id":aid,"name":body.name,"slug":body.slug,"kind":body.kind,"runtime":body.runtime,"state":"draft"}}
@app.get("/api/apps/{aid}/secrets",dependencies=[Depends(auth)])
def list_secrets(aid:str):
 with database() as c:
  if not c.execute("SELECT 1 FROM apps WHERE id=?",(aid,)).fetchone():
   raise HTTPException(404,"Application not found")
  rows=c.execute("SELECT name FROM app_secrets WHERE app_id=? ORDER BY name",(aid,)).fetchall()
 return {"items":[{"name":row["name"]} for row in rows]}

@app.post("/api/apps/{aid}/secrets",dependencies=[Depends(auth)])
def put_secret(aid:str,body:SecretBody):
 cipher=secret_cipher()
 plaintext=body.value.encode("utf-8")
 if any(ch in body.value for ch in "\r\n\0"): raise HTTPException(400,"Secret values must not contain newline or NUL characters")
 if len(plaintext)>MAX_SECRET_VALUE_BYTES:
  raise HTTPException(413,"Secret value exceeds the 16 KiB limit")
 encrypted=cipher.encrypt(plaintext).decode("ascii")
 with database() as c:
  if not c.execute("SELECT 1 FROM apps WHERE id=?",(aid,)).fetchone():
   raise HTTPException(404,"Application not found")
  rows=c.execute("SELECT name,ciphertext FROM app_secrets WHERE app_id=?",(aid,)).fetchall()
  current={row["name"]:row["ciphertext"] for row in rows}
  if body.name not in current and len(current)>=MAX_SECRET_COUNT:
   raise HTTPException(413,"An application can store at most 128 secrets")
  total=0
  try:
   for name,value in current.items():
    if name!=body.name:
     total+=len(cipher.decrypt(value.encode("ascii")))
  except (InvalidToken,ValueError,UnicodeEncodeError) as error:
   raise HTTPException(503,"Stored secret could not be decrypted; check the configured encryption key") from error
  if total+len(plaintext)>MAX_SECRET_TOTAL_BYTES:
   raise HTTPException(413,"Application secrets exceed the 256 KiB aggregate limit")
  c.execute("INSERT INTO app_secrets(app_id,name,ciphertext,updated) VALUES(?,?,?,?) ON CONFLICT(app_id,name) DO UPDATE SET ciphertext=excluded.ciphertext,updated=excluded.updated",(aid,body.name,encrypted,int(time.time())))
 return {"stored":True,"name":body.name}

@app.delete("/api/apps/{aid}/secrets/{name}",dependencies=[Depends(auth)])
def delete_secret(aid:str,name:str):
 if not re.fullmatch(r"[A-Z_][A-Z0-9_]{0,127}",name):
  raise HTTPException(400,"Invalid secret name")
 with database() as c:
  if not c.execute("SELECT 1 FROM apps WHERE id=?",(aid,)).fetchone():
   raise HTTPException(404,"Application not found")
  deleted=c.execute("DELETE FROM app_secrets WHERE app_id=? AND name=?",(aid,name))
  if deleted.rowcount!=1:
   raise HTTPException(404,"Secret not found")
 return {"deleted":True,"name":name}


@app.get("/api/apps/{aid}/backup",dependencies=[Depends(auth)])
def download_application_backup(aid:str):
 try:
  with database() as c:
   application=c.execute("SELECT runtime FROM apps WHERE id=?",(aid,)).fetchone()
   if not application: raise HTTPException(404,"Application not found")
   if application["runtime"]!="static":
    try: state=runner.status(aid)
    except RunnerError as error: raise HTTPException(503,"Cannot verify workload state before backup.") from error
    if state.get("running") is True:
     raise HTTPException(409,"Stop the dynamic workload before creating a backup so persistent data is consistent.")
   archive=create_backup(ROOT,c,aid,SECRET_KEY)
 except BackupError as error: raise HTTPException(400,str(error)) from error
 except OSError as error: raise HTTPException(503,"Could not create the application backup on host storage.") from error
 return FileResponse(archive,media_type="application/zip",filename=f"pocketlink-{aid}-backup.zip",
                     background=BackgroundTask(lambda: archive.unlink(missing_ok=True)))


@app.post("/api/apps/restore",dependencies=[Depends(auth)])
def restore_application_backup(file:UploadFile=File(...)):
 if not file.filename or not file.filename.lower().endswith(".zip"):
  raise HTTPException(400,"Upload a PocketLink backup ZIP.")
 try:
  with database() as c: result=restore_backup(ROOT,c,file.file,SECRET_KEY)
 except BackupError as error: raise HTTPException(400,str(error)) from error
 except sqlite3.IntegrityError as error: raise HTTPException(409,"Backup conflicts with existing application or deployment records.") from error
 except OSError as error: raise HTTPException(503,"Could not restore application files to host storage.") from error
 finally: file.file.close()
 if CADDY_ENABLED and result["runtime"]=="static":
  try: rebuild_caddyfile()
  except Exception as error: raise HTTPException(503,"Application was restored, but reverse-proxy configuration needs reconciliation.") from error
 return {"application":result}


@app.get("/api/apps",dependencies=[Depends(auth)])
def list_apps():
 with database() as c: return {"items":[dict(r) for r in c.execute("SELECT * FROM apps ORDER BY created DESC")]}
@app.delete("/api/apps/{aid}",dependencies=[Depends(auth)])
def delete_app(aid:str):
 with _webhook_lifecycle_lock:
  return _delete_app_locked(aid)


def _delete_app_locked(aid:str):
 with database() as c:
  app_row=c.execute("SELECT runtime FROM apps WHERE id=?",(aid,)).fetchone()
 if not app_row: raise HTTPException(404,"Application not found")
 staged=[]
 if app_row["runtime"]!="static":
  try: runner.remove(aid)
  except RunnerError as error: raise HTTPException(503,"Cannot safely delete a running workload while the rootless runner is unavailable.") from error
 try:
  for category in ("apps","sites","workloads","app-data"):
   base=(ROOT/category).resolve()
   target=(base/aid).resolve()
   if base not in target.parents:
    raise HTTPException(400,"Invalid application storage path")
   if target.exists():
    tombstone=base/(".deleting-"+aid+"-"+uuid.uuid4().hex)
    os.replace(target,tombstone)
    staged.append((target,tombstone))
  with database() as c:
   if not c.execute("SELECT 1 FROM apps WHERE id=?",(aid,)).fetchone():
    raise HTTPException(404,"Application not found")
   c.execute("DELETE FROM app_terminal_ssh_keys WHERE app_id=?",(aid,))
   c.execute("DELETE FROM releases WHERE app_id=?",(aid,))
   c.execute("DELETE FROM app_secrets WHERE app_id=?",(aid,))
   c.execute("DELETE FROM workload_deployments WHERE app_id=?",(aid,))
   c.execute("DELETE FROM app_domains WHERE app_id=?",(aid,))
   c.execute("DELETE FROM app_webhooks WHERE app_id=?",(aid,))
   c.execute("DELETE FROM webhook_deliveries WHERE app_id=?",(aid,))
   c.execute("DELETE FROM build_runs WHERE app_id=?",(aid,))
   c.execute("DELETE FROM workload_resource_limits WHERE app_id=?",(aid,))
   c.execute("DELETE FROM workload_health_checks WHERE app_id=?",(aid,))
   c.execute("DELETE FROM workload_health_recovery WHERE app_id=?",(aid,))
   c.execute("DELETE FROM app_schedules WHERE app_id=?",(aid,))
   c.execute("DELETE FROM workload_metric_samples WHERE app_id=?",(aid,))
   c.execute("DELETE FROM apps WHERE id=?",(aid,))
 except Exception:
  for target,tombstone in reversed(staged):
   if tombstone.exists() and not target.exists():
    os.replace(tombstone,target)
  raise
 for _,tombstone in staged:
  shutil.rmtree(tombstone,ignore_errors=True)
 if CADDY_ENABLED: rebuild_caddyfile()
 return {"deleted":True,"app_id":aid}
def extract(upload:UploadFile,dest:Path,strip_github_root:bool=False,require_index:bool=True):
 stage=dest.parent/(".stage-"+uuid.uuid4().hex); stage.mkdir(parents=True); count=total=0; seen=set(); files_seen=set(); dirs_seen=set(); github_root=None
 try:
  with zipfile.ZipFile(upload.file) as z:
   for item in z.infolist():
    count+=1; raw_name=item.filename.replace("\\","/"); raw_path=Path(raw_name)
    if not raw_path.parts: raise HTTPException(400,"Empty archive path")
    if raw_path.is_absolute() or any(x in ("..","") for x in raw_path.parts) or "\\" in item.filename: raise HTTPException(400,"Unsafe archive path")
    name=raw_name; p=raw_path
    if strip_github_root:
     if len(raw_path.parts)<2: continue
     if github_root is None: github_root=raw_path.parts[0]
     if raw_path.parts[0]!=github_root: raise HTTPException(400,"Invalid GitHub archive root")
     name="/".join(raw_path.parts[1:]); p=Path(name)
    canonical=p.as_posix()
    if not p.parts: continue
    if canonical in seen: raise HTTPException(400,"Duplicate archive path")
    for parent in Path(canonical).parents:
     if parent.as_posix()!=".": dirs_seen.add(parent.as_posix())
    if any(parent.as_posix() in files_seen for parent in Path(canonical).parents if parent.as_posix()!="."):
     raise HTTPException(400,"Archive file conflicts with a parent directory")
    if not item.is_dir() and canonical in dirs_seen:
     raise HTTPException(400,"Archive file conflicts with a directory")
    seen.add(canonical)
    if item.is_dir(): dirs_seen.add(canonical)
    else: files_seen.add(canonical)
    if item.flag_bits & 0x1: raise HTTPException(400,"Encrypted archive entries are not supported")
    if count>MAX_FILES: raise HTTPException(413,"Archive has too many entries")
    if ((item.external_attr>>16)&0o170000)==0o120000: raise HTTPException(400,"Archive symlinks are forbidden")
    if item.file_size<0 or total+item.file_size>MAX_BYTES: raise HTTPException(413,"Archive expands beyond size limit")
    target=(stage/name).resolve()
    if stage.resolve() not in target.parents and target!=stage.resolve(): raise HTTPException(400,"Archive path escapes deployment root")
    if item.is_dir(): target.mkdir(parents=True,exist_ok=True); continue
    target.parent.mkdir(parents=True,exist_ok=True)
    written=0
    with z.open(item) as src,target.open("wb") as out:
     while True:
      chunk=src.read(1024*1024)
      if not chunk: break
      written+=len(chunk); total+=len(chunk)
      if total>MAX_BYTES: raise HTTPException(413,"Archive expands beyond size limit")
      out.write(chunk)
    if written!=item.file_size: raise HTTPException(400,"Archive entry size mismatch")
  if require_index and not (stage/"index.html").is_file(): raise HTTPException(400,"Static site ZIP requires root index.html")
  if dest.exists(): shutil.rmtree(dest)
  os.replace(stage,dest); return count,total
 except zipfile.BadZipFile: raise HTTPException(400,"Invalid ZIP archive")
 finally:
  if stage.exists(): shutil.rmtree(stage,ignore_errors=True)

def record_deployment(aid:str,root:Path,rid:str,count:int,size:int)->None:
 staged=[]
 try:
  with database() as c:
   if not c.execute("SELECT 1 FROM apps WHERE id=?",(aid,)).fetchone():
    raise HTTPException(404,"Application not found")
   c.execute("UPDATE releases SET active=0 WHERE app_id=?",(aid,))
   c.execute("INSERT INTO releases VALUES(?,?,?,?,?,1)",(rid,aid,int(time.time()),count,size))
   updated=c.execute("UPDATE apps SET state='active',release=? WHERE id=?",(rid,aid))
   if updated.rowcount != 1:
    raise HTTPException(404,"Application not found")
   old=c.execute("SELECT id FROM releases WHERE app_id=? ORDER BY created DESC LIMIT -1 OFFSET 5",(aid,)).fetchall()
   for release in old:
    target=root/release["id"]
    if target.exists():
     tombstone=root/(".retired-"+release["id"]+"-"+uuid.uuid4().hex)
     os.replace(target,tombstone)
     staged.append((target,tombstone))
    c.execute("DELETE FROM releases WHERE id=?",(release["id"],))
 except Exception:
  for target,tombstone in reversed(staged):
   if tombstone.exists() and not target.exists():
    os.replace(tombstone,target)
  shutil.rmtree(root/rid,ignore_errors=True)
  raise
 for _,tombstone in staged:
  shutil.rmtree(tombstone,ignore_errors=True)

@app.post("/api/apps/{aid}/deploy",dependencies=[Depends(auth)])
def deploy(aid:str,file:UploadFile=File(...)):
 with database() as c: row=c.execute("SELECT * FROM apps WHERE id=?",(aid,)).fetchone()
 if not row: raise HTTPException(404,"Application not found")
 if row["kind"]!="website" or row["runtime"]!="static": raise HTTPException(400,"Static deploy endpoint only supports static websites")
 if not file.filename or not file.filename.lower().endswith(".zip"): raise HTTPException(400,"Upload a ZIP archive")
 file.file.seek(0,os.SEEK_END); upload_size=file.file.tell(); file.file.seek(0)
 if upload_size>MAX_UPLOAD_BYTES: raise HTTPException(413,"ZIP upload exceeds the 64 MiB limit")
 root=ROOT/"sites"/aid; root.mkdir(parents=True,exist_ok=True); rid=uuid.uuid4().hex
 count,size=extract(file,root/rid)
 record_deployment(aid,root,rid,count,size)
 return {"deployment":{"id":rid,"app_id":aid,"site_path":"/sites/"+row["slug"]+"/","file_count":count,"expanded_bytes":size,"active":True}}
class GitHubRedirectHandler(urllib.request.HTTPRedirectHandler):
 def redirect_request(self,request,fp,code,message,headers,new_url):
  target=urlparse(new_url)
  try: port=target.port
  except ValueError: raise HTTPException(400,"GitHub archive redirected to an invalid URL")
  if target.scheme!="https" or target.hostname not in {"github.com","codeload.github.com"} or port not in (None,443) or target.username or target.password:
   raise HTTPException(400,"GitHub archive redirected to an unsupported host")
  redirected=super().redirect_request(request,fp,code,message,headers,new_url)
  if redirected is not None and request.has_header("Authorization") and target.hostname=="codeload.github.com":
   redirected.add_unredirected_header("Authorization",request.get_header("Authorization"))
  return redirected

def fetch_github_archive(repository_url:str,branch:str,access_token:str|None=None)->bytes:
 parsed=urlparse(repository_url)
 try: port=parsed.port
 except ValueError: raise HTTPException(400,"Invalid GitHub repository URL")
 match=re.fullmatch(r"/([A-Za-z0-9_.-]{1,100})/([A-Za-z0-9_.-]{1,100})/?",parsed.path)
 if parsed.scheme!="https" or parsed.hostname!="github.com" or port not in (None,443) or parsed.username or parsed.password or parsed.query or parsed.fragment or not match:
  raise HTTPException(400,"Use a public https://github.com/owner/repository URL")
 if branch in {".",".."} or not re.fullmatch(r"[A-Za-z0-9._/-]{1,128}",branch) or ".." in branch.split("/"):
  raise HTTPException(400,"Invalid Git branch name")
 owner,repo=match.groups()
 url=f"https://github.com/{owner}/{repo}/archive/refs/heads/{quote(branch,safe='')}.zip"
 request_headers={"User-Agent":"PocketLink-Hosting/1.0","Accept":"application/vnd.github+json"}
 if access_token is not None:
  if not re.fullmatch(r"[A-Za-z0-9_\-]{20,512}",access_token):
   raise HTTPException(400,"GitHub access token has an invalid format")
  request_headers["Authorization"]="Bearer "+access_token
 request=urllib.request.Request(url,headers=request_headers)
 try:
  with urllib.request.build_opener(GitHubRedirectHandler()).open(request,timeout=20) as response:
   final=urlparse(response.geturl())
   if final.scheme!="https" or final.hostname not in {"github.com","codeload.github.com"}:
    raise HTTPException(400,"GitHub archive redirected to an unsupported host")
   declared=response.headers.get("Content-Length")
   if declared and int(declared)>64*1024*1024:
    raise HTTPException(413,"GitHub archive exceeds the 64 MiB download limit")
   payload=bytearray()
   while True:
    chunk=response.read(1024*1024)
    if not chunk: break
    payload.extend(chunk)
    if len(payload)>64*1024*1024:
     raise HTTPException(413,"GitHub archive exceeds the 64 MiB download limit")
 except HTTPException: raise
 except Exception as error: raise HTTPException(502,"Could not download the public GitHub branch") from error
 if not payload: raise HTTPException(400,"GitHub returned an empty archive")
 return bytes(payload)

@app.post("/api/apps/{aid}/deploy/github",dependencies=[Depends(auth)])
def deploy_github(aid:str,body:GitHubDeploy):
 with database() as c: row=c.execute("SELECT * FROM apps WHERE id=?",(aid,)).fetchone()
 if not row: raise HTTPException(404,"Application not found")
 if row["kind"]!="website" or row["runtime"]!="static": raise HTTPException(400,"GitHub deploy only supports static websites")
 payload=fetch_github_archive(body.repository_url,body.branch,body.access_token.get_secret_value() if body.access_token else None)
 upload=UploadFile(filename="github.zip",file=io.BytesIO(payload))
 root=ROOT/"sites"/aid; root.mkdir(parents=True,exist_ok=True); rid=uuid.uuid4().hex
 count,size=extract(upload,root/rid,strip_github_root=True)
 record_deployment(aid,root,rid,count,size)
 return {"deployment":{"id":rid,"app_id":aid,"site_path":"/sites/"+row["slug"]+"/","file_count":count,"expanded_bytes":size,"active":True}}

@app.get("/api/apps/{aid}/deployments",dependencies=[Depends(auth)])
def history(aid:str):
 with database() as c:
  application=c.execute("SELECT runtime FROM apps WHERE id=?",(aid,)).fetchone()
  if not application: raise HTTPException(404,"Application not found")
  if application["runtime"]=="static":
   items=[dict(r) for r in c.execute("SELECT * FROM releases WHERE app_id=? ORDER BY created DESC",(aid,))]
  else:
   items=[dict(r) for r in c.execute("SELECT id,app_id,created,runtime,state,container_name,port,active FROM workload_deployments WHERE app_id=? ORDER BY created DESC",(aid,))]
  return {"items":items}
@app.post("/api/apps/{aid}/rollback",dependencies=[Depends(auth)])
def rollback(aid:str,body:RollbackRequest):
 rid=body.release_id
 with database() as c:
  application=c.execute("SELECT * FROM apps WHERE id=?",(aid,)).fetchone()
  if not application: raise HTTPException(404,"Application not found")
  runtime=application["runtime"]
  kind=application["kind"]
  if runtime!="static":
   deployment=c.execute("SELECT * FROM workload_deployments WHERE id=? AND app_id=?",(rid,aid)).fetchone()
   if not deployment: raise HTTPException(404,"Workload release not found")
   source=(ROOT/deployment["source_path"]).resolve()
   if ROOT not in source.parents or not source.is_dir(): raise HTTPException(404,"Workload release source is missing")
  else:
   deployment=c.execute("SELECT * FROM releases WHERE id=? AND app_id=?",(rid,aid)).fetchone()
   if not deployment or not (ROOT/"sites"/aid/rid/"index.html").is_file():
    raise HTTPException(404,"Release not found")
   source=None
 if runtime!="static":
  try:
   result=runner.start(aid,runtime,kind,source,app_secrets(aid),workload_resource_limits(aid),workload_health_check(aid))
  except RunnerError as error:
   with database() as c: c.execute("UPDATE apps SET state='failed' WHERE id=?",(aid,))
   raise HTTPException(503,str(error)) from error
  with database() as c:
   c.execute("UPDATE workload_deployments SET active=0 WHERE app_id=?",(aid,))
   c.execute("UPDATE workload_deployments SET active=1,state='running',container_name=?,port=? WHERE id=?",
             (result["container"],result["port"],rid))
   c.execute("UPDATE apps SET release=?,state='running' WHERE id=?",(rid,aid))
   domain=c.execute("SELECT 1 FROM app_domains WHERE app_id=?",(aid,)).fetchone() if CADDY_ENABLED else None
  restored={"id":rid,"app_id":aid,"runtime":runtime,"state":"running","container_name":result["container"],
            "port":result["port"],"active":True}
 else:
  with database() as c:
   c.execute("UPDATE releases SET active=0 WHERE app_id=?",(aid,))
   c.execute("UPDATE releases SET active=1 WHERE id=?",(rid,))
   c.execute("UPDATE apps SET release=?,state='active' WHERE id=?",(rid,aid))
  restored=dict(deployment)|{"active":True}
  domain=None
 if domain:
  rebuild_caddyfile()
 return {"deployment":restored}
@app.get("/sites/{slug}/{path:path}")
def serve(slug:str,path:str=""):
 with database() as c: r=c.execute("SELECT id,release,state FROM apps WHERE slug=?",(slug,)).fetchone()
 if not r or r["state"]!="active" or not r["release"]: raise HTTPException(404,"Site not found")
 base=(ROOT/"sites"/r["id"]/r["release"]).resolve(); target=(base/(path or "index.html")).resolve()
 if base not in target.parents and target!=base: raise HTTPException(404,"Not found")
 if target.is_dir(): target=target/"index.html"
 missing=not target.is_file()
 if missing: target=base/"404.html"
 if not target.is_file(): raise HTTPException(404,"Not found")
 from fastapi.responses import FileResponse
 response=FileResponse(target,status_code=404 if missing else 200)
 response.headers["X-Content-Type-Options"]="nosniff"
 response.headers["Referrer-Policy"]="strict-origin-when-cross-origin"
 response.headers["Permissions-Policy"]="camera=(), microphone=(), geolocation=()"
 return response
def app_secrets(aid:str)->dict[str,str]:
 cipher=secret_cipher()
 with database() as c: rows=c.execute("SELECT name,ciphertext FROM app_secrets WHERE app_id=?",(aid,)).fetchall()
 try: return {row["name"]:cipher.decrypt(row["ciphertext"].encode("ascii")).decode("utf-8") for row in rows}
 except (InvalidToken,ValueError,UnicodeEncodeError) as error: raise HTTPException(503,"Stored secret could not be decrypted") from error

def app_database_directory(aid:str,create:bool=False)->Path:
 if not re.fullmatch(r"[a-f0-9]{32}",aid):
  raise HTTPException(400,"Invalid application identifier.")
 base=ROOT/"app-data"
 try:
  base.mkdir(parents=True,exist_ok=True,mode=0o700)
  if base.is_symlink():
   raise HTTPException(503,"Application data root must not be a symbolic link.")
  resolved_base=base.resolve(strict=True)
  if ROOT not in resolved_base.parents:
   raise HTTPException(503,"Application data root is outside hosting storage.")
  app_dir=base/aid
  if app_dir.is_symlink():
   raise HTTPException(503,"Application data directory must not be a symbolic link.")
  if create:
   app_dir.mkdir(mode=0o700,exist_ok=True)
  if not app_dir.is_dir():
   raise HTTPException(404,"Application data directory does not exist.")
  resolved_app=app_dir.resolve(strict=True)
  if resolved_app.parent!=resolved_base:
   raise HTTPException(503,"Application data directory is invalid.")
  database_dir=resolved_app/"databases"
  if database_dir.is_symlink():
   raise HTTPException(503,"Application database directory must not be a symbolic link.")
  if create:
   database_dir.mkdir(mode=0o700,exist_ok=True)
  if not database_dir.is_dir():
   if create:
    raise HTTPException(503,"Could not prepare application database storage.")
   return database_dir
  resolved_dir=database_dir.resolve(strict=True)
  if resolved_dir.parent!=resolved_app:
   raise HTTPException(503,"Application database directory is invalid.")
  os.chmod(resolved_dir,0o700)
  return resolved_dir
 except HTTPException:
  raise
 except OSError as error:
  raise HTTPException(503,"Could not prepare application database storage.") from error


def require_dynamic_database_app(aid:str):
 with database() as c:
  application=c.execute("SELECT id,runtime FROM apps WHERE id=?",(aid,)).fetchone()
  deployment=c.execute("SELECT id FROM workload_deployments WHERE app_id=? AND active=1 ORDER BY created DESC LIMIT 1",(aid,)).fetchone()
 if not application:
  raise HTTPException(404,"Application not found.")
 if application["runtime"]=="static":
  raise HTTPException(400,"Static applications do not have managed SQLite databases.")
 if not deployment:
  raise HTTPException(409,"Deploy the application before managing its databases.")


@app.get("/api/apps/{aid}/databases",dependencies=[Depends(auth)])
def list_app_databases(aid:str):
 require_dynamic_database_app(aid)
 directory=app_database_directory(aid,create=True)
 items=[]
 if directory.is_dir():
  for path in sorted(directory.iterdir()):
   if not re.fullmatch(r"[a-z][a-z0-9_-]{0,47}\.sqlite3",path.name) or path.is_symlink() or not path.is_file():
    continue
   stat=path.stat()
   items.append({"name":path.name[:-8],"size_bytes":stat.st_size,"updated_at":int(stat.st_mtime)})
 return {"app_id":aid,"items":items,"storage":"persistent_app_data"}


@app.post("/api/apps/{aid}/databases",dependencies=[Depends(auth)])
def create_app_database(aid:str,body:DatabaseCreateBody):
 require_dynamic_database_app(aid)
 directory=app_database_directory(aid,create=True)
 path=directory/(body.name+".sqlite3")
 flags=os.O_CREAT|os.O_EXCL|os.O_WRONLY
 if hasattr(os,"O_NOFOLLOW"):
  flags|=os.O_NOFOLLOW
 try:
  descriptor=os.open(path,flags,0o600)
  os.close(descriptor)
  connection=sqlite3.connect(path,timeout=5)
  try:
   connection.execute("PRAGMA user_version=1")
   connection.commit()
  finally:
   connection.close()
  os.chmod(path,0o600)
 except FileExistsError as error:
  raise HTTPException(409,"A database with this name already exists.") from error
 except (OSError,sqlite3.Error) as error:
  try: path.unlink(missing_ok=True)
  except OSError: pass
  raise HTTPException(503,"Could not create the application database.") from error
 stat=path.stat()
 return {"app_id":aid,"database":{"name":body.name,"size_bytes":stat.st_size,"updated_at":int(stat.st_mtime)},"created":True}


@app.post("/api/apps/{aid}/databases/{name}/query",dependencies=[Depends(auth)])
def query_app_database(aid:str,name:str,body:DatabaseQueryBody):
 if not re.fullmatch(r"[a-z][a-z0-9_-]{0,47}",name):
  raise HTTPException(400,"Invalid database name.")
 require_dynamic_database_app(aid)
 directory=app_database_directory(aid)
 path=directory/(name+".sqlite3")
 if path.is_symlink() or not path.is_file():
  raise HTTPException(404,"Database not found.")
 query=body.query.strip()
 if not re.match(r"^(SELECT|WITH)\b",query,re.IGNORECASE):
  raise HTTPException(400,"Only read-only SELECT queries are supported.")
 try:
  connection=sqlite3.connect("file:"+quote(str(path))+"?mode=ro",uri=True,timeout=1.0)
  connection.row_factory=sqlite3.Row
  connection.execute("PRAGMA query_only=ON")
  allowed={sqlite3.SQLITE_SELECT,sqlite3.SQLITE_READ,sqlite3.SQLITE_FUNCTION}
  if hasattr(sqlite3,"SQLITE_RECURSIVE"):
   allowed.add(sqlite3.SQLITE_RECURSIVE)
  connection.set_authorizer(lambda action,*_args: sqlite3.SQLITE_OK if action in allowed else sqlite3.SQLITE_DENY)
  deadline=time.monotonic()+2.0
  connection.set_progress_handler(lambda: 1 if time.monotonic()>deadline else 0,1000)
  cursor=connection.execute(query)
  columns=[item[0] for item in (cursor.description or [])]
  if not columns:
   raise HTTPException(400,"The query did not return a result set.")
  rows=[]
  size=0
  truncated=False
  for row in cursor:
   if len(rows)>=body.max_rows:
    truncated=True
    break
   values=[]
   for value in row:
    if isinstance(value,bytes):
     value={"blob_hex":value[:4096].hex(),"truncated":len(value)>4096}
    values.append(value)
   encoded=json.dumps(values,ensure_ascii=False,default=str)
   size+=len(encoded.encode("utf-8"))
   if size>256*1024:
    raise HTTPException(413,"Query results exceed the 256 KiB response limit.")
   rows.append(values)
  return {"app_id":aid,"database":name,"columns":columns,"rows":rows,
          "row_count":len(rows),"truncated":truncated}
 except HTTPException:
  raise
 except sqlite3.OperationalError as error:
  message=str(error)
  if "interrupted" in message.lower():
   raise HTTPException(408,"Query exceeded the 2-second execution limit.") from error
  raise HTTPException(400,"SQLite query failed: "+message[:300]) from error
 except sqlite3.Error as error:
  raise HTTPException(400,"SQLite query failed: "+str(error)[:300]) from error
 finally:
  if "connection" in locals():
   connection.close()


@app.get("/api/apps/{aid}/databases/{name}/schema",dependencies=[Depends(auth)])
def inspect_app_database_schema(aid:str,name:str):
 if not re.fullmatch(r"[a-z][a-z0-9_-]{0,47}",name):
  raise HTTPException(400,"Invalid database name.")
 require_dynamic_database_app(aid)
 directory=app_database_directory(aid)
 path=directory/(name+".sqlite3")
 if path.is_symlink() or not path.is_file():
  raise HTTPException(404,"Database not found.")
 connection=None
 try:
  connection=sqlite3.connect("file:"+quote(str(path))+"?mode=ro",uri=True,timeout=1.0)
  connection.row_factory=sqlite3.Row
  connection.execute("PRAGMA query_only=ON")
  deadline=time.monotonic()+2.0
  connection.set_progress_handler(lambda: 1 if time.monotonic()>deadline else 0,1000)
  found=connection.execute(
   "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name LIMIT 101"
  ).fetchall()
  table_names=[row["name"] for row in found[:100]]
  allowed={sqlite3.SQLITE_SELECT,sqlite3.SQLITE_READ,sqlite3.SQLITE_FUNCTION}
  if hasattr(sqlite3,"SQLITE_RECURSIVE"):
   allowed.add(sqlite3.SQLITE_RECURSIVE)
  def authorize(action,arg1,arg2,_database,_source):
   if action in allowed:
    return sqlite3.SQLITE_OK
   if action==sqlite3.SQLITE_PRAGMA and str(arg1).lower()=="table_info" and arg2 in table_names:
    return sqlite3.SQLITE_OK
   return sqlite3.SQLITE_DENY
  connection.set_authorizer(authorize)
  tables=[]
  for table_name in table_names:
   quoted='"'+table_name.replace('"','""')+'"'
   columns=connection.execute("PRAGMA table_info("+quoted+")").fetchall()
   tables.append({
    "name":table_name,
    "columns":[{
     "name":column["name"],"type":column["type"] or "",
     "not_null":bool(column["notnull"]),"primary_key":bool(column["pk"]),
     "default":column["dflt_value"]
    } for column in columns[:200]],
    "columns_truncated":len(columns)>200
   })
  return {"app_id":aid,"database":name,"tables":tables,
          "table_count":len(tables),"truncated":len(found)>100}
 except sqlite3.OperationalError as error:
  message=str(error)
  if "interrupted" in message.lower():
   raise HTTPException(408,"Schema inspection exceeded the 2-second execution limit.") from error
  raise HTTPException(400,"SQLite schema inspection failed: "+message[:300]) from error
 except sqlite3.Error as error:
  raise HTTPException(400,"SQLite schema inspection failed: "+str(error)[:300]) from error
 finally:
  if connection is not None:
   connection.close()


@app.delete("/api/apps/{aid}/databases/{name}",dependencies=[Depends(auth)])
def delete_app_database(aid:str,name:str):
 if not re.fullmatch(r"[a-z][a-z0-9_-]{0,47}",name):
  raise HTTPException(400,"Invalid database name.")
 require_dynamic_database_app(aid)
 try:
  observed=runner.status(aid)
 except RunnerError as error:
  raise HTTPException(503,"Cannot safely delete a database while workload state is unavailable.") from error
 if observed.get("running") is True:
  raise HTTPException(409,"Stop the application before deleting its database.")
 directory=app_database_directory(aid)
 path=directory/(name+".sqlite3")
 if path.is_symlink() or not path.is_file():
  raise HTTPException(404,"Database not found.")
 for suffix in ("","-journal","-wal","-shm"):
  target=Path(str(path)+suffix)
  if target.is_symlink():
   raise HTTPException(409,"Database sidecar is a symbolic link; refusing deletion.")
 try:
  for suffix in ("-journal","-wal","-shm"):
   Path(str(path)+suffix).unlink(missing_ok=True)
  path.unlink()
 except OSError as error:
  raise HTTPException(503,"Could not delete the application database.") from error
 return {"app_id":aid,"name":name,"deleted":True}


def workload_row(aid:str):
 with database() as c:
  application=c.execute("SELECT * FROM apps WHERE id=?",(aid,)).fetchone()
  deployment=c.execute("SELECT * FROM workload_deployments WHERE app_id=? AND active=1 ORDER BY created DESC LIMIT 1",(aid,)).fetchone()
 if not application: raise HTTPException(404,"Application not found")
 if not deployment: raise HTTPException(409,"Deploy source code before starting this application")
 return application,deployment


def has_workload_resource_override(aid:str)->bool:
 with database() as c:
  return c.execute("SELECT 1 FROM workload_resource_limits WHERE app_id=?",(aid,)).fetchone() is not None


def workload_resource_limits(aid:str)->dict:
 try:
  defaults=runner.resource_limit_defaults()
 except RunnerError as error:
  raise HTTPException(503,str(error)) from error
 with database() as c:
  row=c.execute("SELECT memory_mib,cpu_cores,pids FROM workload_resource_limits WHERE app_id=?",(aid,)).fetchone()
 if not row:
  return defaults
 try:
  return runner.validate_resource_limits(dict(row))
 except RunnerError as error:
  raise HTTPException(503,"Stored application resource limits are invalid for the current host ceilings.") from error


def workload_health_check(aid:str)->dict:
 with database() as c:
  row=c.execute("SELECT path,expected_status,request_timeout_seconds,startup_timeout_seconds FROM workload_health_checks WHERE app_id=?",(aid,)).fetchone()
 if not row:
  return {"path":"/","expected_status":None,"request_timeout_seconds":1.0,"startup_timeout_seconds":20.0}
 return dict(row)


def has_workload_health_check(aid:str)->bool:
 with database() as c:
  return c.execute("SELECT 1 FROM workload_health_checks WHERE app_id=?",(aid,)).fetchone() is not None


def workload_health_recovery(aid:str)->dict:
 with database() as c:
  row=c.execute("SELECT enabled,failure_threshold,check_interval_seconds,cooldown_seconds,"
                "consecutive_failures,last_check,last_recovery,last_status,last_error "
                "FROM workload_health_recovery WHERE app_id=?",(aid,)).fetchone()
 if not row:
  return {"enabled":False,"failure_threshold":3,"check_interval_seconds":30,
          "cooldown_seconds":300,"consecutive_failures":0,"last_check":None,
          "last_recovery":None,"last_status":"disabled","last_error":None}
 result=dict(row); result["enabled"]=bool(result["enabled"])
 return result


@app.get("/api/apps/{aid}/health-recovery",dependencies=[Depends(auth)])
def get_workload_health_recovery(aid:str):
 with database() as c:
  application=c.execute("SELECT runtime,kind FROM apps WHERE id=?",(aid,)).fetchone()
 if not application: raise HTTPException(404,"Application not found")
 if application["runtime"]=="static" or application["kind"]!="website":
  raise HTTPException(400,"Continuous HTTP recovery is available only for dynamic websites.")
 return {"app_id":aid,"recovery":workload_health_recovery(aid),
         "max_attempts_per_hour":3,"requires_running_workload":True}


@app.put("/api/apps/{aid}/health-recovery",dependencies=[Depends(auth)])
def put_workload_health_recovery(aid:str,body:HealthRecoveryBody):
 with database() as c:
  application=c.execute("SELECT runtime,kind FROM apps WHERE id=?",(aid,)).fetchone()
 if not application: raise HTTPException(404,"Application not found")
 if application["runtime"]=="static" or application["kind"]!="website":
  raise HTTPException(400,"Continuous HTTP recovery is available only for dynamic websites.")
 with database() as c:
  c.execute("INSERT INTO workload_health_recovery(app_id,enabled,failure_threshold,check_interval_seconds,cooldown_seconds,"
            "consecutive_failures,last_status,last_error) VALUES(?,?,?,?,?,0,?,NULL) "
            "ON CONFLICT(app_id) DO UPDATE SET enabled=excluded.enabled,"
            "failure_threshold=excluded.failure_threshold,check_interval_seconds=excluded.check_interval_seconds,"
            "cooldown_seconds=excluded.cooldown_seconds,consecutive_failures=0,last_status=excluded.last_status,last_error=NULL",
            (aid,int(body.enabled),body.failure_threshold,body.check_interval_seconds,body.cooldown_seconds,
             "waiting" if body.enabled else "disabled"))
 return {"app_id":aid,"recovery":workload_health_recovery(aid),
         "max_attempts_per_hour":3,"requires_running_workload":True}


def health_recovery_cycle(now:int|None=None)->int:
 """Probe opted-in running websites and perform bounded recovery after consecutive failures."""
 current=int(time.time()) if now is None else now
 with database() as c:
  policies=c.execute(
   "SELECT r.*,a.runtime,a.kind,d.port FROM workload_health_recovery r "
   "JOIN apps a ON a.id=r.app_id JOIN workload_deployments d ON d.app_id=r.app_id AND d.active=1 "
   "WHERE r.enabled=1 AND a.runtime!='static' AND a.kind='website' ORDER BY r.app_id"
  ).fetchall()
 recovered=0
 for policy_row in policies:
  policy=dict(policy_row); aid=policy["app_id"]
  if policy["last_check"] is not None and current-policy["last_check"]<policy["check_interval_seconds"]:
   continue
  try:
   observed=runner.status(aid)
   if observed.get("running") is not True or not isinstance(policy.get("port"),int):
    with database() as c:
     c.execute("UPDATE workload_health_recovery SET consecutive_failures=0,last_check=?,last_status='not_running',last_error=NULL WHERE app_id=?",
               (current,aid))
    continue
   config=workload_health_check(aid)
   try:
    runner._wait_for_http(policy["port"],config,timeout=min(float(config["request_timeout_seconds"]),2.0))
   except RunnerError as probe_error:
    with database() as c:
     c.execute("UPDATE workload_health_recovery SET consecutive_failures=consecutive_failures+1,last_check=?,last_status='unhealthy',last_error=? WHERE app_id=?",
               (current,str(probe_error)[:500],aid))
     state=c.execute("SELECT * FROM workload_health_recovery WHERE app_id=?",(aid,)).fetchone()
    if state["consecutive_failures"]<policy["failure_threshold"]:
     continue
    window=state["recovery_window_started"]; attempts=state["recovery_attempts"]
    if window is None or current-window>=3600:
     window=current; attempts=0
    if attempts>=3:
     with database() as c:
      c.execute("UPDATE workload_health_recovery SET last_status='attempt_limit',last_error=? WHERE app_id=?",
                ("Automatic recovery paused after three attempts in one hour.",aid))
     continue
    if state["last_recovery"] is not None and current-state["last_recovery"]<policy["cooldown_seconds"]:
     continue
    with database() as c:
     claimed=c.execute("UPDATE workload_health_recovery SET last_recovery=?,recovery_window_started=?,"
                       "recovery_attempts=?,last_status='recovering',last_error=NULL "
                       "WHERE app_id=? AND enabled=1 AND last_status!='recovering'",
                       (current,window,attempts+1,aid)).rowcount
    if not claimed: continue
    try:
     start(aid)
     with database() as c:
      c.execute("UPDATE workload_health_recovery SET consecutive_failures=0,last_status='recovered',last_error=NULL WHERE app_id=?",(aid,))
     recovered+=1
    except Exception as recovery_error:
     detail=getattr(recovery_error,"detail",None) or str(recovery_error) or "Automatic recovery failed."
     with database() as c:
      c.execute("UPDATE workload_health_recovery SET last_status='recovery_failed',last_error=? WHERE app_id=?",
                (str(detail)[:500],aid))
   else:
    with database() as c:
     c.execute("UPDATE workload_health_recovery SET consecutive_failures=0,last_check=?,last_status='healthy',last_error=NULL WHERE app_id=?",
               (current,aid))
  except RunnerError as runner_error:
   with database() as c:
    c.execute("UPDATE workload_health_recovery SET last_check=?,last_status='probe_error',last_error=? WHERE app_id=?",
              (current,str(runner_error)[:500],aid))
 return recovered




@app.get("/api/apps/{aid}/health-check",dependencies=[Depends(auth)])
def get_workload_health_check(aid:str):
 with database() as c:
  application=c.execute("SELECT runtime FROM apps WHERE id=?",(aid,)).fetchone()
 if not application: raise HTTPException(404,"Application not found")
 if application["runtime"]=="static": raise HTTPException(400,"Static applications do not have process health checks.")
 return {"app_id":aid,"health_check":workload_health_check(aid),
         "configured":has_workload_health_check(aid),"applies":"next_start_or_restart"}


@app.put("/api/apps/{aid}/health-check",dependencies=[Depends(auth)])
def put_workload_health_check(aid:str,body:HealthCheckBody):
 with database() as c:
  application=c.execute("SELECT runtime FROM apps WHERE id=?",(aid,)).fetchone()
 if not application: raise HTTPException(404,"Application not found")
 if application["runtime"]=="static": raise HTTPException(400,"Static applications do not have process health checks.")
 values=body.dict()
 if values["path"].startswith("//") or any(part in {".",".."} for part in values["path"].split("/")):
  raise HTTPException(400,"Health-check path cannot contain dot segments.")
 with database() as c:
  c.execute("INSERT INTO workload_health_checks(app_id,path,expected_status,request_timeout_seconds,startup_timeout_seconds,updated) VALUES(?,?,?,?,?,?) "
            "ON CONFLICT(app_id) DO UPDATE SET path=excluded.path,expected_status=excluded.expected_status,"
            "request_timeout_seconds=excluded.request_timeout_seconds,startup_timeout_seconds=excluded.startup_timeout_seconds,updated=excluded.updated",
            (aid,values["path"],values["expected_status"],values["request_timeout_seconds"],values["startup_timeout_seconds"],int(time.time())))
 return {"app_id":aid,"health_check":values,"configured":True,"applies":"next_start_or_restart"}


@app.delete("/api/apps/{aid}/health-check",dependencies=[Depends(auth)])
def delete_workload_health_check(aid:str):
 with database() as c:
  application=c.execute("SELECT runtime FROM apps WHERE id=?",(aid,)).fetchone()
 if not application: raise HTTPException(404,"Application not found")
 if application["runtime"]=="static": raise HTTPException(400,"Static applications do not have process health checks.")
 with database() as c:
  c.execute("DELETE FROM workload_health_checks WHERE app_id=?",(aid,))
 return {"app_id":aid,"health_check":workload_health_check(aid),"configured":False,"applies":"next_start_or_restart"}


@app.get("/api/apps/{aid}/resource-limits",dependencies=[Depends(auth)])
def get_workload_resource_limits(aid:str):
 with database() as c:
  application=c.execute("SELECT runtime FROM apps WHERE id=?",(aid,)).fetchone()
 if not application: raise HTTPException(404,"Application not found")
 if application["runtime"]=="static": raise HTTPException(400,"Static applications do not have process resource limits.")
 try:
  ceilings=runner.resource_limit_defaults()
 except RunnerError as error:
  raise HTTPException(503,str(error)) from error
 return {"app_id":aid,"limits":workload_resource_limits(aid),
         "configured":has_workload_resource_override(aid),"applies":"next_start_or_restart",
         "host_ceilings":ceilings}


@app.put("/api/apps/{aid}/resource-limits",dependencies=[Depends(auth)])
def put_workload_resource_limits(aid:str,body:ResourceLimitsBody):
 with database() as c:
  application=c.execute("SELECT runtime FROM apps WHERE id=?",(aid,)).fetchone()
 if not application: raise HTTPException(404,"Application not found")
 if application["runtime"]=="static": raise HTTPException(400,"Static applications do not have process resource limits.")
 try:
  limits=runner.validate_resource_limits(body.dict())
 except RunnerError as error:
  raise HTTPException(400,str(error)) from error
 with database() as c:
  c.execute("INSERT INTO workload_resource_limits(app_id,memory_mib,cpu_cores,pids,updated) VALUES(?,?,?,?,?) "
            "ON CONFLICT(app_id) DO UPDATE SET memory_mib=excluded.memory_mib,cpu_cores=excluded.cpu_cores,"
            "pids=excluded.pids,updated=excluded.updated",
            (aid,limits["memory_mib"],limits["cpu_cores"],limits["pids"],int(time.time())))
 return {"app_id":aid,"limits":limits,"configured":True,"applies":"next_start_or_restart"}


@app.delete("/api/apps/{aid}/resource-limits",dependencies=[Depends(auth)])
def delete_workload_resource_limits(aid:str):
 with database() as c:
  application=c.execute("SELECT runtime FROM apps WHERE id=?",(aid,)).fetchone()
 if not application: raise HTTPException(404,"Application not found")
 if application["runtime"]=="static": raise HTTPException(400,"Static applications do not have process resource limits.")
 try:
  defaults=runner.resource_limit_defaults()
 except RunnerError as error:
  raise HTTPException(503,str(error)) from error
 with database() as c:
  c.execute("DELETE FROM workload_resource_limits WHERE app_id=?",(aid,))
 return {"app_id":aid,"limits":defaults,"configured":False,"applies":"next_start_or_restart"}


@app.post("/api/apps/{aid}/deploy/source",dependencies=[Depends(auth)])
def deploy_source(aid:str,file:UploadFile=File(...),strip_github_root:bool=False):
 with database() as c: row=c.execute("SELECT * FROM apps WHERE id=?",(aid,)).fetchone()
 if not row: raise HTTPException(404,"Application not found")
 if row["runtime"] not in {"node","python","go","php","bun","deno"}: raise HTTPException(400,"Source deployment requires Node.js, Python, Go, PHP, Bun or Deno.")
 if not file.filename or not file.filename.lower().endswith(".zip"): raise HTTPException(400,"Upload a ZIP source archive.")
 file.file.seek(0,os.SEEK_END); size=file.file.tell(); file.file.seek(0)
 if size>MAX_UPLOAD_BYTES: raise HTTPException(413,"Source ZIP exceeds the 64 MiB limit.")
 rid=uuid.uuid4().hex; source=ROOT/"workloads"/aid/rid
 build_id=uuid.uuid4().hex; build_completed=False
 with database() as c:
  c.execute("INSERT INTO build_runs(id,app_id,created,runtime,status,log) VALUES(?,?,?,?, 'building','')",(build_id,aid,int(time.time()),row["runtime"]))
 with database() as c:
  previous=c.execute("SELECT * FROM workload_deployments WHERE app_id=? AND active=1 ORDER BY created DESC LIMIT 1",(aid,)).fetchone()
 previous_source=None
 if previous:
  candidate=(ROOT/previous["source_path"]).resolve()
  if ROOT in candidate.parents and candidate.is_dir():
   previous_source=candidate
 started_attempt=False
 build_cancel_event=threading.Event()
 with _build_cancel_lock:
  _build_cancel_events[build_id]=build_cancel_event
 try:
  count,expanded=extract(file,source,strip_github_root=strip_github_root,require_index=False)
  build_log=runner.build(aid,row["runtime"],row["kind"],source,cancel_event=build_cancel_event) or ""
  with _build_cancel_lock:
   if build_cancel_event.is_set():
    raise RunnerCancelled("Build cancellation requested.")
   _build_cancel_events.pop(build_id,None)
  with database() as c:
   c.execute("UPDATE build_runs SET status='succeeded',log=? WHERE id=?",(build_log[-65536:],build_id))
   stale_builds=c.execute("SELECT id FROM build_runs WHERE app_id=? ORDER BY created DESC LIMIT -1 OFFSET 20",(aid,)).fetchall()
   for stale_build in stale_builds: c.execute("DELETE FROM build_runs WHERE id=?",(stale_build["id"],))
  build_completed=True
  environment=app_secrets(aid)
  started_attempt=True
  result=runner.start(aid,row["runtime"],row["kind"],source,environment,workload_resource_limits(aid),workload_health_check(aid))
 except RunnerCancelled as error:
  with database() as c: c.execute("UPDATE build_runs SET status='cancelled',log=? WHERE id=?",(str(error)[-65536:],build_id))
  shutil.rmtree(source,ignore_errors=True)
  raise HTTPException(409,"Build was cancelled.") from error
 except RunnerError as error:
  if not build_completed:
   with database() as c: c.execute("UPDATE build_runs SET status='failed',log=? WHERE id=?",(str(error)[-65536:],build_id))
  recovery_error=None
  if started_attempt and previous:
   if previous_source is not None:
    try:
     runner.start(aid,row["runtime"],row["kind"],previous_source,environment,workload_resource_limits(aid),workload_health_check(aid))
    except RunnerError as recovery:
     recovery_error=recovery
   else:
    recovery_error=RunnerError("Previous workload source is missing; automatic recovery was not possible.")
  if recovery_error:
   with database() as c:
    c.execute("UPDATE workload_deployments SET state='failed' WHERE id=?",(previous["id"],))
    c.execute("UPDATE apps SET state='failed' WHERE id=?",(aid,))
  shutil.rmtree(source,ignore_errors=True)
  detail=str(error)
  if recovery_error:
   detail += "; previous release recovery also failed: " + str(recovery_error)
  raise HTTPException(503,detail) from error
 except HTTPException as error:
  if not build_completed and error.status_code!=409:
   with database() as c: c.execute("UPDATE build_runs SET status='failed',log=? WHERE id=?",(str(error)[-65536:],build_id))
  shutil.rmtree(source,ignore_errors=True)
  raise
 finally:
  with _build_cancel_lock:
   _build_cancel_events.pop(build_id,None)
 now=int(time.time())
 with database() as c:
  c.execute("UPDATE workload_deployments SET active=0 WHERE app_id=?",(aid,))
  c.execute("INSERT INTO workload_deployments(id,app_id,created,runtime,source_path,state,container_name,port,active) "
            "VALUES(?,?,?,?,?,'running',?,?,1)",
            (rid,aid,now,row["runtime"],str(source.relative_to(ROOT)),result["container"],result["port"]))
  c.execute("UPDATE apps SET state='running',release=? WHERE id=?",(rid,aid))
  stale=c.execute("SELECT id,source_path FROM workload_deployments WHERE app_id=? ORDER BY created DESC LIMIT -1 OFFSET 10",(aid,)).fetchall()
  for item in stale:
   c.execute("DELETE FROM workload_deployments WHERE id=? AND active=0",(item["id"],))
 for item in stale:
  stale_path=(ROOT/item["source_path"]).resolve()
  if ROOT in stale_path.parents:
   shutil.rmtree(stale_path,ignore_errors=True)
 if CADDY_ENABLED:
  with database() as c:
   has_domain=c.execute("SELECT 1 FROM app_domains WHERE app_id=?",(aid,)).fetchone()
  if has_domain: rebuild_caddyfile()
 return {"deployment":{"id":rid,"app_id":aid,"file_count":count,"expanded_bytes":expanded,"state":"running",**result}}

def schedule_payload(row:sqlite3.Row)->dict:
 return {"id":row["id"],"app_id":row["app_id"],"action":row["action"],
         "interval_seconds":row["interval_seconds"],"next_run":row["next_run"],
         "enabled":bool(row["enabled"]),"created":row["created"],"updated":row["updated"],
         "last_run":row["last_run"],"last_status":row["last_status"],"last_error":row["last_error"]}

@app.get("/api/apps/{aid}/schedules",dependencies=[Depends(auth)])
def list_schedules(aid:str):
 with database() as c:
  application=c.execute("SELECT runtime FROM apps WHERE id=?",(aid,)).fetchone()
  if not application: raise HTTPException(404,"Application not found")
  rows=c.execute("SELECT * FROM app_schedules WHERE app_id=? ORDER BY created DESC",(aid,)).fetchall()
 return {"items":[schedule_payload(row) for row in rows]}

@app.post("/api/apps/{aid}/schedules",dependencies=[Depends(auth)])
def create_schedule(aid:str,body:ScheduleDraft):
 application,_=workload_row(aid)
 if application["runtime"]=="static": raise HTTPException(400,"Static websites do not need process schedules.")
 if body.action not in {"start","stop","restart"}: raise HTTPException(400,"Unsupported scheduled action.")
 now=int(time.time()); schedule_id=uuid.uuid4().hex
 with database() as c:
  c.execute("INSERT INTO app_schedules(id,app_id,action,interval_seconds,next_run,enabled,created,updated,last_status) VALUES(?,?,?,?,?,1,?,?,'pending')",
            (schedule_id,aid,body.action,body.interval_seconds,now+body.interval_seconds,now,now))
  row=c.execute("SELECT * FROM app_schedules WHERE id=?",(schedule_id,)).fetchone()
 return {"schedule":schedule_payload(row)}

@app.patch("/api/apps/{aid}/schedules/{schedule_id}",dependencies=[Depends(auth)])
def update_schedule(aid:str,schedule_id:str,body:ScheduleUpdate):
 if not re.fullmatch(r"[a-f0-9]{32}",schedule_id): raise HTTPException(404,"Schedule not found")
 now=int(time.time())
 with database() as c:
  current=c.execute("SELECT interval_seconds FROM app_schedules WHERE id=? AND app_id=?",(schedule_id,aid)).fetchone()
  if not current: raise HTTPException(404,"Schedule not found")
  next_run=now+current["interval_seconds"] if body.enabled else now
  c.execute("UPDATE app_schedules SET enabled=?,next_run=?,updated=?,last_status=?,last_error=NULL WHERE id=? AND app_id=?",
            (int(body.enabled),next_run,now,"pending" if body.enabled else "disabled",schedule_id,aid))
  row=c.execute("SELECT * FROM app_schedules WHERE id=?",(schedule_id,)).fetchone()
 return {"schedule":schedule_payload(row)}

@app.delete("/api/apps/{aid}/schedules/{schedule_id}",dependencies=[Depends(auth)])
def delete_schedule(aid:str,schedule_id:str):
 if not re.fullmatch(r"[a-f0-9]{32}",schedule_id): raise HTTPException(404,"Schedule not found")
 with database() as c:
  changed=c.execute("DELETE FROM app_schedules WHERE id=? AND app_id=?",(schedule_id,aid)).rowcount
 if not changed: raise HTTPException(404,"Schedule not found")
 return {"deleted":True,"id":schedule_id}


@app.post("/api/apps/{aid}/start",dependencies=[Depends(auth)])
def start(aid:str):
 application,deployment=workload_row(aid)
 if application["runtime"]=="static": raise HTTPException(400,"Static websites do not need a process.")
 source=(ROOT/deployment["source_path"]).resolve()
 if ROOT not in source.parents or not source.is_dir(): raise HTTPException(404,"Workload source is missing.")
 try: result=runner.start(aid,application["runtime"],application["kind"],source,app_secrets(aid),workload_resource_limits(aid),workload_health_check(aid))
 except RunnerError as error:
  with database() as c: c.execute("UPDATE workload_deployments SET state='failed' WHERE id=?",(deployment["id"],))
  raise HTTPException(503,str(error)) from error
 with database() as c:
  c.execute("UPDATE workload_deployments SET state='running',container_name=?,port=? WHERE id=?",(result["container"],result["port"],deployment["id"]))
  c.execute("UPDATE apps SET state='running' WHERE id=?",(aid,))
 if CADDY_ENABLED:
  with database() as c: has_domain=c.execute("SELECT 1 FROM app_domains WHERE app_id=?",(aid,)).fetchone()
  if has_domain: rebuild_caddyfile()
 return {"state":"running","container":result["container"],"port":result["port"]}

@app.post("/api/apps/{aid}/stop",dependencies=[Depends(auth)])
def stop(aid:str):
 with database() as c:
  application=c.execute("SELECT runtime FROM apps WHERE id=?",(aid,)).fetchone()
 if not application: raise HTTPException(404,"Application not found")
 if application["runtime"]=="static": raise HTTPException(400,"Static websites do not have a process to stop.")
 try: runner.stop(aid)
 except RunnerError as error: raise HTTPException(503,str(error)) from error
 with database() as c:
  c.execute("UPDATE workload_deployments SET state='stopped' WHERE app_id=? AND active=1",(aid,))
  c.execute("UPDATE apps SET state='stopped' WHERE id=?",(aid,))
 return {"state":"stopped"}

def persist_workload_state(aid: str, observed: str) -> str:
 if observed == "running":
  persisted = "running"
 elif observed in {"created", "configured", "starting"}:
  persisted = "starting"
 elif observed in {"exited", "dead", "unknown"}:
  persisted = "failed"
 else:
  persisted = "stopped"
 with database() as c:
  c.execute("UPDATE workload_deployments SET state=? WHERE app_id=? AND active=1",(persisted,aid))
  c.execute("UPDATE apps SET state=? WHERE id=?",(persisted,aid))
 return persisted


@app.post("/api/apps/{aid}/restart",dependencies=[Depends(auth)])
def restart(aid:str):
 application,deployment=workload_row(aid)
 if application["runtime"]=="static": raise HTTPException(400,"Static websites do not have a process to restart.")
 source=(ROOT/deployment["source_path"]).resolve()
 if ROOT not in source.parents or not source.is_dir():
  raise HTTPException(404,"Workload source is missing.")
 try:
  result=runner.start(aid,application["runtime"],application["kind"],source,app_secrets(aid),workload_resource_limits(aid),workload_health_check(aid))
  state=runner.status(aid)
 except RunnerError as error:
  raise HTTPException(503,str(error)) from error
 with database() as c:
  c.execute("UPDATE workload_deployments SET container_name=?,port=? WHERE id=?",
            (result["container"],result["port"],deployment["id"]))
 observed=state.get("state","unknown")
 persisted=persist_workload_state(aid,observed)
 return {**state,"observed_state":observed,"application_state":persisted,
         "resource_limits":workload_resource_limits(aid)}


@app.get("/api/apps/{aid}/status",dependencies=[Depends(auth)])
def status(aid:str):
 workload_row(aid)
 try: state=runner.status(aid)
 except RunnerError as error: raise HTTPException(503,str(error)) from error
 observed=state.get("state","unknown")
 persisted=persist_workload_state(aid,observed)
 return {"app_id":aid,**state,"observed_state":observed,"application_state":persisted}


@app.get("/api/apps/{aid}/metrics",dependencies=[Depends(auth)])
def workload_metrics(aid:str):
 workload_row(aid)
 try: sample=runner.metrics(aid)
 except RunnerError as error: raise HTTPException(503,str(error)) from error
 if sample.get("available") is True:
  sampled_at=sample.get("sampled_at")
  if not isinstance(sampled_at,int) or sampled_at<0:
   raise HTTPException(503,"Podman returned an invalid workload sample timestamp.")
  fields=("cpu_percent","memory_usage_bytes","memory_limit_bytes","memory_percent",
          "network_rx_bytes","network_tx_bytes","block_read_bytes","block_write_bytes","process_count")
  values=tuple(sample.get(field) for field in fields)
  with database() as c:
   c.execute("INSERT INTO workload_metric_samples(app_id,sampled_at,cpu_percent,memory_usage_bytes,memory_limit_bytes,memory_percent,network_rx_bytes,network_tx_bytes,block_read_bytes,block_write_bytes,process_count) VALUES(?,?,?,?,?,?,?,?,?,?,?)",(aid,sampled_at,*values))
   c.execute("DELETE FROM workload_metric_samples WHERE app_id=? AND id NOT IN (SELECT id FROM workload_metric_samples WHERE app_id=? ORDER BY sampled_at DESC,id DESC LIMIT 1440)",(aid,aid))
   evaluate_metrics_alerts(c,aid,sampled_at,sample)
 return {"app_id":aid,**sample}


@app.get("/api/apps/{aid}/metrics/history",dependencies=[Depends(auth)])
def workload_metrics_history(aid:str,limit:int=100,since:int|None=None):
 workload_row(aid)
 if not 1<=limit<=1000:
  raise HTTPException(400,"Metrics history limit must be between 1 and 1000.")
 if since is not None and since<0:
  raise HTTPException(400,"Metrics history since must be a non-negative Unix timestamp.")
 with database() as c:
  if since is None:
   rows=c.execute("SELECT sampled_at,cpu_percent,memory_usage_bytes,memory_limit_bytes,memory_percent,network_rx_bytes,network_tx_bytes,block_read_bytes,block_write_bytes,process_count FROM workload_metric_samples WHERE app_id=? ORDER BY sampled_at DESC,id DESC LIMIT ?",(aid,limit)).fetchall()
  else:
   rows=c.execute("SELECT sampled_at,cpu_percent,memory_usage_bytes,memory_limit_bytes,memory_percent,network_rx_bytes,network_tx_bytes,block_read_bytes,block_write_bytes,process_count FROM workload_metric_samples WHERE app_id=? AND sampled_at>=? ORDER BY sampled_at DESC,id DESC LIMIT ?",(aid,since,limit)).fetchall()
 return {"app_id":aid,"items":[dict(row) for row in rows],"retention_limit":1440}


@app.get("/api/apps/{aid}/alerts",dependencies=[Depends(auth)])
def workload_alerts(aid:str,limit:int=50):
 workload_row(aid)
 if not 1<=limit<=100:
  raise HTTPException(400,"Alert history limit must be between 1 and 100.")
 with database() as c:
  items=list_metrics_alerts(c,aid,limit)
 return {"app_id":aid,"items":items,"retention_limit":100}


@app.post("/api/apps/{aid}/deploy/source/github",dependencies=[Depends(auth)])
def deploy_source_github(aid:str,body:GitHubDeploy):
 with database() as c: row=c.execute("SELECT * FROM apps WHERE id=?",(aid,)).fetchone()
 if not row: raise HTTPException(404,"Application not found")
 if row["runtime"] not in {"node","python","go","php","bun","deno"}: raise HTTPException(400,"Source deployment requires Node.js, Python, Go, PHP, Bun or Deno.")
 payload=fetch_github_archive(body.repository_url,body.branch,body.access_token.get_secret_value() if body.access_token else None)
 upload=UploadFile(filename="source.zip",file=io.BytesIO(payload))
 return deploy_source(aid,upload,True)

def _webhook_url(aid: str) -> str:
 if CADDY_ENABLED and WEBHOOK_DOMAIN:
  return "https://" + WEBHOOK_DOMAIN + "/webhooks/github/" + aid
 return "/webhooks/github/" + aid


def rebuild_caddyfile():
 if not CADDY_ENABLED: raise HTTPException(503,"Caddy is not enabled.")
 lines=[]
 with database() as c:
  rows=c.execute("SELECT d.domain,a.slug,a.runtime,w.port FROM app_domains d JOIN apps a ON a.id=d.app_id LEFT JOIN workload_deployments w ON w.app_id=a.id AND w.active=1").fetchall()
 domains={row["domain"] for row in rows}
 if WEBHOOK_DOMAIN:
  if not re.fullmatch(r"(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}",WEBHOOK_DOMAIN):
   raise HTTPException(500,"POCKETLINK_GITHUB_WEBHOOK_DOMAIN is not a valid public hostname.")
  if WEBHOOK_DOMAIN in domains:
   raise HTTPException(409,"The GitHub webhook hostname cannot also be assigned to an application.")
 for row in rows:
  if row["runtime"]=="static":
   lines.extend([row["domain"]+" {","  rewrite * /sites/"+row["slug"]+"{uri}","  reverse_proxy 127.0.0.1:8090","}",""])
  elif row["port"]:
   lines.extend([row["domain"]+" {","  reverse_proxy 127.0.0.1:"+str(row["port"]),"}",""])
  else: raise HTTPException(409,"Start the website before attaching its domain.")
 if WEBHOOK_DOMAIN:
  lines.extend([WEBHOOK_DOMAIN+" {","  @github path /webhooks/github/*","  handle @github {",
                "    reverse_proxy 127.0.0.1:8090","  }","  handle {",
                '    respond "Not found" 404',"  }","}",""])
 if not lines:
  lines=[":80 {",'  respond "PocketLink Hosting"','}',""]
 directory=ROOT/"caddy"
 directory.mkdir(parents=True,exist_ok=True)
 target=directory/"Caddyfile"
 temporary=directory/("Caddyfile."+uuid.uuid4().hex)
 temporary.write_text(chr(10).join(lines),encoding="utf-8")
 os.chmod(temporary,0o644)
 os.replace(temporary,target)

@app.post("/api/apps/{aid}/domain",dependencies=[Depends(auth)])
def set_domain(aid:str,body:dict):
 domain=str(body.get("domain","")).strip().lower().rstrip(".")
 if domain=="localhost" or domain.endswith(".localhost") or not re.fullmatch(r"(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}",domain):
  raise HTTPException(400,"Enter a valid public DNS hostname.")
 with database() as c:
  row=c.execute("SELECT * FROM apps WHERE id=?",(aid,)).fetchone()
  if not row: raise HTTPException(404,"Application not found")
  if row["kind"]!="website": raise HTTPException(400,"Telegram bots cannot have website domains.")
  if not CADDY_ENABLED: raise HTTPException(503,"Custom domains and automatic HTTPS are not enabled.")
  try: c.execute("INSERT INTO app_domains(domain,app_id,created) VALUES(?,?,?)",(domain,aid,int(time.time())))
  except sqlite3.IntegrityError as error: raise HTTPException(409,"This application or domain already has a custom domain.") from error
 try: rebuild_caddyfile()
 except Exception:
  with database() as c: c.execute("DELETE FROM app_domains WHERE app_id=?",(aid,))
  raise
 return {"domain":domain,"https_url":"https://"+domain,"tls":"automatic"}

@app.delete("/api/apps/{aid}/domain",dependencies=[Depends(auth)])
def delete_domain(aid:str):
 with database() as c:
  if not c.execute("SELECT 1 FROM apps WHERE id=?",(aid,)).fetchone(): raise HTTPException(404,"Application not found")
  c.execute("DELETE FROM app_domains WHERE app_id=?",(aid,))
 if CADDY_ENABLED: rebuild_caddyfile()
 return {"deleted":True}

@app.post("/api/apps/{aid}/builds/{build_id}/cancel",dependencies=[Depends(auth)])
def cancel_build(aid:str,build_id:str):
 if not re.fullmatch(r"[a-f0-9]{32}",build_id):
  raise HTTPException(400,"Invalid build identifier")
 with database() as c:
  row=c.execute("SELECT status FROM build_runs WHERE id=? AND app_id=?",(build_id,aid)).fetchone()
 if not row:
  raise HTTPException(404,"Build not found")
 if row["status"]!="building":
  raise HTTPException(409,"Only a running build can be cancelled")
 with _build_cancel_lock:
  event=_build_cancel_events.get(build_id)
  if event is None:
   raise HTTPException(409,"Build is no longer cancellable; refresh build history")
  event.set()
  with database() as c:
   c.execute("UPDATE build_runs SET status='cancelling' WHERE id=? AND app_id=? AND status='building'",(build_id,aid))
 return {"build_id":build_id,"cancel_requested":True}

@app.get("/api/apps/{aid}/builds",dependencies=[Depends(auth)])
def build_history(aid:str):
 with database() as c:
  if not c.execute("SELECT 1 FROM apps WHERE id=?",(aid,)).fetchone(): raise HTTPException(404,"Application not found")
  items=[dict(r) for r in c.execute("SELECT id,created,runtime,status,log FROM build_runs WHERE app_id=? ORDER BY created DESC LIMIT 20",(aid,))]
  return {"items":items}

@app.get("/api/apps/{aid}/logs",dependencies=[Depends(auth)])
def logs(aid:str,tail:int=200):
 workload_row(aid)
 try: output=runner.logs(aid,tail)
 except RunnerError as error: raise HTTPException(503,str(error)) from error
 return {"logs":output,"truncated":len(output)>=65536}


class GitHubWebhookConfig(BaseModel):
 repository_url: str = Field(min_length=1, max_length=300)
 branch: str = Field(default="main", min_length=1, max_length=128)


def _github_repository(repository_url: str) -> tuple[str, str]:
 parsed = urlparse(repository_url)
 try:
  port = parsed.port
 except ValueError as error:
  raise HTTPException(400, "Invalid GitHub repository URL") from error
 match = re.fullmatch(r"/([A-Za-z0-9_.-]{1,100})/([A-Za-z0-9_.-]{1,100})/?", parsed.path)
 if (parsed.scheme != "https" or parsed.hostname != "github.com" or port not in (None, 443)
     or parsed.username or parsed.password or parsed.query or parsed.fragment or not match):
  raise HTTPException(400, "Use a public https://github.com/owner/repository URL")
 return match.group(1).lower(), match.group(2).removesuffix(".git").lower()


def _valid_github_branch(branch: str) -> bool:
 return (bool(re.fullmatch(r"[A-Za-z0-9._/-]{1,128}", branch))
         and branch not in {".", ".."} and ".." not in branch.split("/")
         and not branch.startswith("/") and not branch.endswith("/")
         and "//" not in branch and not branch.endswith(".lock")
         and all(part and not part.startswith(".") and not part.endswith(".") for part in branch.split("/"))
         and "@{" not in branch)


@app.post("/api/apps/{aid}/webhook", dependencies=[Depends(auth)])
def configure_github_webhook(aid: str, body: GitHubWebhookConfig):
 owner, repository = _github_repository(body.repository_url)
 if not _valid_github_branch(body.branch):
  raise HTTPException(400, "Invalid Git branch name")
 cipher = secret_cipher()
 secret = secrets.token_urlsafe(48)
 encrypted = cipher.encrypt(secret.encode("utf-8")).decode("ascii")
 canonical_url = f"https://github.com/{owner}/{repository}"
 with _webhook_lifecycle_lock:
  with database() as c:
   row = c.execute("SELECT kind,runtime FROM apps WHERE id=?", (aid,)).fetchone()
   if not row:
    raise HTTPException(404, "Application not found")
   if row["runtime"] == "static" and row["kind"] != "website":
    raise HTTPException(400, "Static deployments are only supported for websites")
   c.execute(
    "UPDATE webhook_deliveries SET status='cancelled',updated=?,error=? "
    "WHERE app_id=? AND status IN ('queued','processing')",
    (int(time.time()), "Webhook was reconfigured before deployment.", aid),
   )
   c.execute(
    "INSERT INTO app_webhooks(app_id,repository,repository_url,branch,secret_ciphertext,created,enabled) "
    "VALUES(?,?,?,?,?,?,1) ON CONFLICT(app_id) DO UPDATE SET repository=excluded.repository,"
    "repository_url=excluded.repository_url,branch=excluded.branch,secret_ciphertext=excluded.secret_ciphertext,"
    "created=excluded.created,enabled=1",
    (aid, f"{owner}/{repository}", canonical_url, body.branch, encrypted, int(time.time())))
 return {"configured": True, "repository": f"{owner}/{repository}", "branch": body.branch,
         "webhook_url": _webhook_url(aid), "secret": secret,
         "secret_notice": "Copy this secret now. It is encrypted at rest and cannot be retrieved again."}


@app.get("/api/apps/{aid}/webhook", dependencies=[Depends(auth)])
def get_github_webhook(aid: str):
 with database() as c:
  if not c.execute("SELECT 1 FROM apps WHERE id=?", (aid,)).fetchone():
   raise HTTPException(404, "Application not found")
  row = c.execute("SELECT repository,branch,created,enabled FROM app_webhooks WHERE app_id=?", (aid,)).fetchone()
  deliveries = c.execute("SELECT delivery_id,status,created,updated,error FROM webhook_deliveries "
                         "WHERE app_id=? ORDER BY created DESC LIMIT 20", (aid,)).fetchall()
 if not row:
  return {"configured": False, "deliveries": [dict(item) for item in deliveries]}
 return {"configured": bool(row["enabled"]), "repository": row["repository"],
         "branch": row["branch"], "created": row["created"],
         "webhook_url": _webhook_url(aid),
         "deliveries": [dict(item) for item in deliveries]}


@app.delete("/api/apps/{aid}/webhook", dependencies=[Depends(auth)])
def delete_github_webhook(aid: str):
 with _webhook_lifecycle_lock:
  with database() as c:
   if not c.execute("SELECT 1 FROM apps WHERE id=?", (aid,)).fetchone():
    raise HTTPException(404, "Application not found")
   c.execute("DELETE FROM app_webhooks WHERE app_id=?", (aid,))
   c.execute("DELETE FROM webhook_deliveries WHERE app_id=?", (aid,))
 return {"deleted": True}


def process_github_delivery(aid: str, delivery_id: str, repository_url: str, branch: str) -> None:
 try:
  payload = fetch_github_archive(repository_url, branch)
  # Serialize the final validity check and deployment with webhook changes. A
  # revoke/reconfigure waits for an in-flight deployment, then prevents any
  # fetched or queued delivery from deploying under the old configuration.
  with _webhook_lifecycle_lock:
   with database() as c:
    delivery = c.execute(
     "SELECT status,repository,branch FROM webhook_deliveries WHERE delivery_id=? AND app_id=?",
     (delivery_id, aid),
    ).fetchone()
    config = c.execute(
     "SELECT repository,branch FROM app_webhooks WHERE app_id=? AND enabled=1",
     (aid,),
    ).fetchone()
    row = c.execute("SELECT kind,runtime FROM apps WHERE id=?", (aid,)).fetchone()
   expected_repository = repository_url.removeprefix("https://github.com/").lower()
   if (not delivery or delivery["status"] != "processing" or not config or not row
       or config["repository"].lower() != expected_repository
       or config["branch"] != branch
       or delivery["repository"].lower() != expected_repository
       or delivery["branch"] != branch):
    with database() as c:
     c.execute(
      "UPDATE webhook_deliveries SET status='cancelled',updated=?,error=? "
      "WHERE delivery_id=? AND app_id=? AND status IN ('queued','processing')",
      (int(time.time()), "Webhook was revoked or reconfigured before deployment.", delivery_id, aid),
     )
    return
   upload = UploadFile(filename="source.zip", file=io.BytesIO(payload))
   if row["runtime"] == "static":
    root = ROOT / "sites" / aid
    root.mkdir(parents=True, exist_ok=True)
    release_id = uuid.uuid4().hex
    count, expanded = extract(upload, root / release_id, strip_github_root=True)
    record_deployment(aid, root, release_id, count, expanded)
   else:
    deploy_source(aid, upload, True)
   with database() as c:
    c.execute("UPDATE webhook_deliveries SET status='completed',updated=?,error=NULL "
              "WHERE delivery_id=? AND app_id=? AND status='processing'",
              (int(time.time()), delivery_id, aid))
 except Exception as failure:
  error = (str(failure) or failure.__class__.__name__)[:500]
  with _webhook_lifecycle_lock:
   with database() as c:
    c.execute("UPDATE webhook_deliveries SET status='failed',updated=?,error=? "
              "WHERE delivery_id=? AND app_id=? AND status='processing'",
              (int(time.time()), error, delivery_id, aid))


@app.post("/webhooks/github/{aid}")
async def github_push_webhook(aid: str, request: Request,
                              x_hub_signature_256: str | None = Header(default=None),
                              x_github_event: str | None = Header(default=None),
                              x_github_delivery: str | None = Header(default=None)):
 if x_github_event != "push":
  return {"accepted": False, "reason": "unsupported_event"}
 if not x_github_delivery or not re.fullmatch(r"[A-Fa-f0-9-]{20,64}", x_github_delivery):
  raise HTTPException(400, "Missing or invalid GitHub delivery identifier")
 raw = await request.body()
 if len(raw) > 1024 * 1024:
  raise HTTPException(413, "GitHub webhook payload exceeds 1 MiB")
 with database() as c:
  config = c.execute("SELECT repository,repository_url,branch,secret_ciphertext FROM app_webhooks "
                     "WHERE app_id=? AND enabled=1", (aid,)).fetchone()
  app_row = c.execute("SELECT id FROM apps WHERE id=?", (aid,)).fetchone()
 if not app_row or not config:
  raise HTTPException(404, "Webhook is not configured")
 try:
  secret = secret_cipher().decrypt(config["secret_ciphertext"].encode("ascii"))
 except (InvalidToken, ValueError, UnicodeEncodeError) as error:
  raise HTTPException(503, "Webhook signing secret cannot be decrypted") from error
 expected = "sha256=" + hmac.new(secret, raw, "sha256").hexdigest()
 if not x_hub_signature_256 or not hmac.compare_digest(expected, x_hub_signature_256):
  raise HTTPException(401, "Invalid GitHub webhook signature")
 try:
  payload = json.loads(raw)
 except (ValueError, UnicodeDecodeError) as error:
  raise HTTPException(400, "Invalid GitHub webhook JSON") from error
 if not isinstance(payload, dict):
  raise HTTPException(400, "GitHub webhook payload must be a JSON object")
 repository = payload.get("repository") or {}
 if not isinstance(repository, dict):
  raise HTTPException(400, "GitHub webhook repository metadata is invalid")
 ref = payload.get("ref")
 if str(repository.get("full_name", "")).lower() != config["repository"].lower():
  raise HTTPException(403, "Webhook repository does not match the configured repository")
 if ref != "refs/heads/" + config["branch"] or payload.get("deleted") is True:
  return {"accepted": False, "reason": "branch_not_deployed"}
 now = int(time.time())
 with database() as c:
  # Serialize admission so concurrent valid deliveries cannot overrun either
  # queue bound. Existing duplicates remain idempotent even when the queue is full.
  c.execute("BEGIN IMMEDIATE")
  existing = c.execute("SELECT status FROM webhook_deliveries WHERE delivery_id=?",
                       (x_github_delivery,)).fetchone()
  if existing and existing["status"] != "failed":
   return {"accepted": True, "duplicate": True, "status": existing["status"]}
  pending_app = c.execute(
   "SELECT COUNT(*) FROM webhook_deliveries WHERE app_id=? AND status IN ('queued','processing')",
   (aid,),
  ).fetchone()[0]
  pending_global = c.execute(
   "SELECT COUNT(*) FROM webhook_deliveries WHERE status IN ('queued','processing')"
  ).fetchone()[0]
  if pending_app >= MAX_WEBHOOK_PENDING_PER_APP or pending_global >= MAX_WEBHOOK_PENDING_GLOBAL:
   raise HTTPException(429, "Webhook delivery queue is full; retry this delivery later.")
  if existing:
   c.execute("UPDATE webhook_deliveries SET status='queued',updated=?,error=NULL WHERE delivery_id=?",
             (now, x_github_delivery))
  else:
   c.execute("INSERT INTO webhook_deliveries(delivery_id,app_id,repository,branch,status,created,updated,error) "
             "VALUES(?,?,?,?,?,?,?,NULL)",
             (x_github_delivery, aid, config["repository"], config["branch"], "queued", now, now))
 with database() as c:
  c.execute("DELETE FROM webhook_deliveries WHERE app_id=? AND status IN ('completed','failed') "
            "AND delivery_id NOT IN (SELECT delivery_id FROM webhook_deliveries WHERE app_id=? "
            "AND status IN ('completed','failed') ORDER BY created DESC LIMIT 500)", (aid, aid))
 return {"accepted": True, "duplicate": False, "status": "queued"}

_webhook_lifecycle_lock = threading.RLock()
_webhook_stop = threading.Event()
_webhook_thread: threading.Thread | None = None


def _claim_webhook_delivery() -> sqlite3.Row | None:
 with database() as c:
  c.execute("BEGIN IMMEDIATE")
  row = c.execute("SELECT delivery_id,app_id,repository,branch FROM webhook_deliveries "
                  "WHERE status='queued' ORDER BY created,delivery_id LIMIT 1").fetchone()
  if not row:
   return None
  changed = c.execute("UPDATE webhook_deliveries SET status='processing',updated=?,error=NULL "
                      "WHERE delivery_id=? AND status='queued'",
                      (int(time.time()), row["delivery_id"])).rowcount
  return row if changed == 1 else None


def _webhook_worker() -> None:
 while not _webhook_stop.is_set():
  try:
   job = _claim_webhook_delivery()
   if job is None:
    _webhook_stop.wait(0.5)
    continue
   process_github_delivery(job["app_id"], job["delivery_id"],
                           "https://github.com/" + job["repository"], job["branch"])
  except Exception:
   _webhook_stop.wait(1)


def recover_interrupted_builds() -> None:
 """Mark builds left active by a previous agent process as interrupted."""
 with database() as c:
  interrupted=c.execute(
   "SELECT id FROM build_runs WHERE status IN ('building','cancelling')"
  ).fetchall()
 for row in interrupted:
  build_id=row["id"]
  cleanup="not attempted"
  if re.fullmatch(r"[a-f0-9]{32}",build_id) and runner.available():
   try:
    runner._call(["rm","-f","pl-build-"+build_id],timeout=30,check=False)
    cleanup="attempted"
   except RunnerError:
    cleanup="failed"
  elif not runner.available():
   cleanup="not attempted because rootless Podman is unavailable"
  message="Hosting agent restarted before this build completed; build marked failed. Orphan container cleanup: "+cleanup+"."
  with database() as c:
   c.execute(
    "UPDATE build_runs SET status='failed',log=? WHERE id=? AND status IN ('building','cancelling')",
    (message[-65536:],build_id)
   )


@app.on_event("startup")
def recover_build_worker_state() -> None:
 recover_interrupted_builds()


@app.on_event("startup")
def start_webhook_worker() -> None:
 global _webhook_thread
 _webhook_stop.clear()
 with database() as c:
  c.execute("UPDATE webhook_deliveries SET status='queued',updated=? WHERE status='processing'",
            (int(time.time()),))
 if _webhook_thread is None or not _webhook_thread.is_alive():
  _webhook_thread = threading.Thread(target=_webhook_worker, name="pocketlink-webhook-worker", daemon=True)
  _webhook_thread.start()


@app.on_event("shutdown")
def stop_webhook_worker() -> None:
 _webhook_stop.set()
 if _webhook_thread is not None:
  _webhook_thread.join(timeout=5)


def run_scheduled_action(schedule:dict)->None:
 aid=schedule["app_id"]
 action=schedule["action"]
 if action=="start":
  observed=runner.status(aid)
  if observed.get("running") is True:
   persist_workload_state(aid, "running")
   return
  start(aid)
 elif action=="stop":
  stop(aid)
 elif action=="restart":
  restart(aid)
 else:
  raise RuntimeError("Unsupported stored schedule action")


def _schedule_worker()->None:
 while not _schedule_stop.wait(5):
  now=int(time.time())
  try:
   with database() as c:
    due=c.execute("SELECT * FROM app_schedules WHERE enabled=1 AND next_run<=? ORDER BY next_run LIMIT 10",(now,)).fetchall()
   for row in due:
    schedule=dict(row)
    with database() as c:
     claimed=c.execute("UPDATE app_schedules SET next_run=?,last_run=?,last_status='running',last_error=NULL WHERE id=? AND enabled=1 AND next_run<=?",
                       (now+schedule["interval_seconds"],now,schedule["id"],now)).rowcount
    if not claimed: continue
    try:
     run_scheduled_action(schedule)
     status="success"; error=None
    except Exception as failure:
     detail=getattr(failure,"detail",None) or str(failure) or "Scheduled action failed"
     status="failed"; error=str(detail)[:1000]
    with database() as c:
     c.execute("UPDATE app_schedules SET last_status=?,last_error=?,updated=? WHERE id=?",
               (status,error,int(time.time()),schedule["id"]))
  except Exception:
   # A transient database error must not terminate the daemon worker.
   continue


@app.on_event("startup")
def start_schedule_worker()->None:
 global _schedule_thread
 _schedule_stop.clear()
 with database() as c:
  c.execute("UPDATE app_schedules SET last_status='failed',last_error='Hosting agent restarted while this action was running' WHERE last_status='running'")
 if _schedule_thread is None or not _schedule_thread.is_alive():
  _schedule_thread=threading.Thread(target=_schedule_worker,name="pocketlink-schedule-worker",daemon=True)
  _schedule_thread.start()


@app.on_event("shutdown")
def stop_schedule_worker()->None:
 _schedule_stop.set()
 if _schedule_thread is not None:
  _schedule_thread.join(timeout=5)


_health_recovery_stop=threading.Event()
_health_recovery_thread:threading.Thread|None=None


def _health_recovery_worker()->None:
 while not _health_recovery_stop.wait(5):
  try:
   health_recovery_cycle()
  except Exception:
   continue


@app.on_event("startup")
def start_health_recovery_worker()->None:
 global _health_recovery_thread
 _health_recovery_stop.clear()
 if _health_recovery_thread is None or not _health_recovery_thread.is_alive():
  _health_recovery_thread=threading.Thread(target=_health_recovery_worker,
      name="pocketlink-health-recovery",daemon=True)
  _health_recovery_thread.start()


@app.on_event("shutdown")
def stop_health_recovery_worker()->None:
 _health_recovery_stop.set()
 if _health_recovery_thread is not None:
  _health_recovery_thread.join(timeout=5)


@app.on_event("startup")
def recover_terminal_sessions() -> None:
 global _terminal_recovery_ready
 _terminal_recovery_ready=False
 if not runner.available():
  return
 try:
  runner.cleanup_terminal_sessions()
  _terminal_recovery_ready=True
 except RunnerError:
  _terminal_recovery_ready=False


@app.on_event("startup")
def configure_caddy_ingress() -> None:
 if CADDY_ENABLED:
  rebuild_caddyfile()