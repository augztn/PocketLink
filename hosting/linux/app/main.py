"""PocketLink Linux static hosting control plane."""
from __future__ import annotations
import hmac, json, os, shutil, sqlite3, time, uuid, zipfile
from pathlib import Path
from fastapi import FastAPI, Depends, Header, HTTPException, UploadFile, File
from pydantic import BaseModel, Field
ROOT=Path(os.getenv("POCKETLINK_HOSTING_DATA","/srv/data")).resolve(); DB=ROOT/"state"/"hosting.sqlite3"; TOKEN=os.getenv("POCKETLINK_HOSTING_TOKEN",""); KEY=os.getenv("POCKETLINK_HOSTING_FERNET_KEY","")
MAX_EXPANDED=512*1024*1024; MAX_FILES=10000
app=FastAPI(title="PocketLink Hosting Agent",version="1.0.0")
def database():
 ROOT.mkdir(parents=True,exist_ok=True); DB.parent.mkdir(parents=True,exist_ok=True); c=sqlite3.connect(DB); c.row_factory=sqlite3.Row
 c.execute("CREATE TABLE IF NOT EXISTS apps(id TEXT PRIMARY KEY,name TEXT,slug TEXT UNIQUE,kind TEXT,runtime TEXT,state TEXT,created INTEGER,release TEXT)")
 c.execute("CREATE TABLE IF NOT EXISTS releases(id TEXT PRIMARY KEY,app_id TEXT,created INTEGER,files INTEGER,bytes INTEGER,active INTEGER)"); c.commit(); return c
def auth(authorization:str|None=Header(default=None)):
 supplied=(authorization or "").removeprefix("Bearer ")
 if not TOKEN: raise HTTPException(503,"Hosting API token is not configured")
 if not hmac.compare_digest(supplied,TOKEN): raise HTTPException(401,"Invalid hosting token")
class AppDraft(BaseModel):
 name:str=Field(min_length=1,max_length=64); slug:str=Field(pattern=r"^[a-z0-9](?:[a-z0-9-]{0,46}[a-z0-9])?$"); kind:str="website"; runtime:str="static"
class Secret(BaseModel): key:str=Field(pattern=r"^[A-Z][A-Z0-9_]{0,63}$"); value:str=Field(min_length=1,max_length=4096)
@app.get("/health")
def health(): return {"status":"ok","service":"pocketlink-hosting-agent"}
@app.post("/api/apps",dependencies=[Depends(auth)])
def create(body:AppDraft):
 if body.slug in {"api","auth","health","login","mcp","share","static","hosting"}: raise HTTPException(400,"Reserved application slug")
 if body.kind not in {"website","telegram_bot"} or body.runtime not in {"static","node","python"}: raise HTTPException(400,"Unsupported workload type")
 if body.kind=="telegram_bot" and body.runtime=="static": raise HTTPException(400,"Telegram bots require a code runtime")
 aid=uuid.uuid4().hex
 with database() as c:
  try: c.execute("INSERT INTO apps VALUES(?,?,?,?,?,?,?,NULL)",(aid,body.name,body.slug,body.kind,body.runtime,"draft",int(time.time())))
  except sqlite3.IntegrityError: raise HTTPException(409,"Application slug already exists")
 (ROOT/"apps"/aid).mkdir(parents=True,exist_ok=True)
 return {"app":{"id":aid,"name":body.name,"slug":body.slug,"kind":body.kind,"runtime":body.runtime,"state":"draft"}}
@app.get("/api/apps",dependencies=[Depends(auth)])
def list_apps():
 with database() as c: return {"items":[dict(x) for x in c.execute("SELECT * FROM apps ORDER BY created DESC")]}
def unpack(upload:UploadFile,dest:Path):
 stage=dest.parent/(".stage-"+uuid.uuid4().hex); stage.mkdir(parents=True); count=total=0
 try:
  with zipfile.ZipFile(upload.file) as z:
   for item in z.infolist():
    count+=1; name=item.filename.replace("\\","/"); p=Path(name)
    if count>MAX_FILES: raise HTTPException(413,"Too many archive entries")
    if p.is_absolute() or any(x in ("..","") for x in p.parts) or "\\" in item.filename: raise HTTPException(400,"Unsafe archive path")
    if ((item.external_attr>>16)&0o170000)==0o120000: raise HTTPException(400,"Symbolic links are not allowed")
    total+=max(item.file_size,0)
    if total>MAX_EXPANDED: raise HTTPException(413,"Expanded archive exceeds limit")
    target=(stage/name).resolve()
    if stage.resolve() not in target.parents and target!=stage.resolve(): raise HTTPException(400,"Archive path escapes deployment")
    if item.is_dir(): target.mkdir(parents=True,exist_ok=True); continue
    target.parent.mkdir(parents=True,exist_ok=True)
    with z.open(item) as src,target.open("wb") as out: shutil.copyfileobj(src,out,1024*1024)
  if not (stage/"index.html").is_file(): raise HTTPException(400,"Static website ZIP needs root index.html")
  if dest.exists(): shutil.rmtree(dest)
  os.replace(stage,dest); return count,total
 except zipfile.BadZipFile: raise HTTPException(400,"Invalid ZIP archive")
 finally:
  if stage.exists(): shutil.rmtree(stage,ignore_errors=True)
@app.post("/api/apps/{aid}/deploy",dependencies=[Depends(auth)])
def deploy(aid:str,file:UploadFile=File(...)):
 with database() as c: row=c.execute("SELECT * FROM apps WHERE id=?",(aid,)).fetchone()
 if not row: raise HTTPException(404,"Application not found")
 if row["kind"]!="website" or row["runtime"]!="static": raise HTTPException(400,"This endpoint deploys static websites only")
 if not file.filename or not file.filename.lower().endswith(".zip"): raise HTTPException(400,"Upload a ZIP archive")
 root=ROOT/"sites"/aid; root.mkdir(parents=True,exist_ok=True); rid=uuid.uuid4().hex; count,size=unpack(file,root/rid)
 with database() as c:
  c.execute("UPDATE releases SET active=0 WHERE app_id=?",(aid,)); c.execute("INSERT INTO releases VALUES(?,?,?,?,?,1)",(rid,aid,int(time.time()),count,size)); c.execute("UPDATE apps SET state='active',release=? WHERE id=?",(rid,aid))
  old=c.execute("SELECT id FROM releases WHERE app_id=? ORDER BY created DESC LIMIT -1 OFFSET 5",(aid,)).fetchall()
  for x in old: shutil.rmtree(root/x["id"],ignore_errors=True); c.execute("DELETE FROM releases WHERE id=?",(x["id"],))
 return {"deployment":{"id":rid,"app_id":aid,"file_count":count,"expanded_bytes":size,"active":True}}
@app.get("/api/apps/{aid}/deployments",dependencies=[Depends(auth)])
def history(aid:str):
 with database() as c: return {"items":[dict(x) for x in c.execute("SELECT * FROM releases WHERE app_id=? ORDER BY created DESC",(aid,))]}
@app.post("/api/apps/{aid}/rollback",dependencies=[Depends(auth)])
def rollback(aid:str,body:dict):
 rid=body.get("release_id")
 with database() as c:
  r=c.execute("SELECT * FROM releases WHERE id=? AND app_id=?",(rid,aid)).fetchone()
  if not r or not (ROOT/"sites"/aid/rid/"index.html").is_file(): raise HTTPException(404,"Release not found")
  c.execute("UPDATE releases SET active=0 WHERE app_id=?",(aid,)); c.execute("UPDATE releases SET active=1 WHERE id=?",(rid,)); c.execute("UPDATE apps SET release=?,state='active' WHERE id=?",(rid,aid))
 return {"deployment":dict(r)|{"active":True}}
@app.post("/api/apps/{aid}/secrets",dependencies=[Depends(auth)])
def save_secret(aid:str,body:Secret):
 if not KEY: raise HTTPException(503,"Fernet encryption key is not configured")
 from cryptography.fernet import Fernet
 folder=ROOT/"apps"/aid/"secrets"; folder.mkdir(parents=True,exist_ok=True); p=folder/"secrets.json"
 data=json.loads(p.read_text()) if p.exists() else {}; data[body.key]=Fernet(KEY.encode()).encrypt(body.value.encode()).decode(); p.write_text(json.dumps(data)); os.chmod(p,0o600)
 return {"items":sorted(data)}
@app.get("/api/apps/{aid}/secrets",dependencies=[Depends(auth)])
def secrets_list(aid:str):
 p=ROOT/"apps"/aid/"secrets"/"secrets.json"; return {"items":sorted(json.loads(p.read_text())) if p.exists() else []}
@app.delete("/api/apps/{aid}/secrets/{key}",dependencies=[Depends(auth)])
def remove_secret(aid:str,key:str):
 p=ROOT/"apps"/aid/"secrets"/"secrets.json"
 if p.exists():
  data=json.loads(p.read_text()); data.pop(key,None); p.write_text(json.dumps(data)); os.chmod(p,0o600)
 return {"items":sorted(json.loads(p.read_text())) if p.exists() else []}
@app.post("/api/apps/{aid}/start",dependencies=[Depends(auth)])
def start(aid:str):
 with database() as c: row=c.execute("SELECT * FROM apps WHERE id=?",(aid,)).fetchone()
 if not row: raise HTTPException(404,"Application not found")
 if row["runtime"]=="static": raise HTTPException(400,"Static sites are served directly")
 raise HTTPException(501,"Dynamic execution is intentionally disabled until the isolated rootless workload runner is installed")
@app.get("/sites/{slug}/{path:path}")
def serve(slug:str,path:str=""):
 with database() as c: row=c.execute("SELECT id,release,state FROM apps WHERE slug=?",(slug,)).fetchone()
 if not row or row["state"]!="active" or not row["release"]: raise HTTPException(404,"Site not found")
 base=(ROOT/"sites"/row["id"]/row["release"]).resolve(); target=(base/(path or "index.html")).resolve()
 if base not in target.parents and target!=base: raise HTTPException(404,"Not found")
 if target.is_dir(): target=target/"index.html"
 if not target.is_file(): target=base/"404.html"
 if not target.is_file(): raise HTTPException(404,"Not found")
 from fastapi.responses import FileResponse
 return FileResponse(target)
