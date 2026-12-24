from __future__ import annotations
import hmac, os, re, shutil, sqlite3, time, uuid, zipfile
from pathlib import Path
from contextlib import contextmanager
from fastapi import FastAPI, Depends, Header, HTTPException, UploadFile, File
from pydantic import BaseModel, Field
ROOT=Path(os.getenv("POCKETLINK_HOSTING_DATA","/srv/data")).resolve()
DB=ROOT/"state"/"hosting.sqlite3"; TOKEN=os.getenv("POCKETLINK_HOSTING_TOKEN","")
MAX_BYTES=512*1024*1024; MAX_FILES=10000
SLUG=re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,46}[a-z0-9])?$")
RESERVED={"api","auth","health","login","mcp","share","static","hosting"}
app=FastAPI(title="PocketLink Hosting Agent",version="1.0.0")
@contextmanager
def database():
 ROOT.mkdir(parents=True,exist_ok=True); DB.parent.mkdir(parents=True,exist_ok=True)
 c=sqlite3.connect(DB); c.row_factory=sqlite3.Row
 try:
  c.execute("PRAGMA foreign_keys=ON")
  c.execute("CREATE TABLE IF NOT EXISTS apps(id TEXT PRIMARY KEY,name TEXT NOT NULL,slug TEXT UNIQUE NOT NULL,kind TEXT NOT NULL,runtime TEXT NOT NULL,state TEXT NOT NULL,created INTEGER NOT NULL,release TEXT)")
  c.execute("CREATE TABLE IF NOT EXISTS releases(id TEXT PRIMARY KEY,app_id TEXT NOT NULL,created INTEGER NOT NULL,files INTEGER NOT NULL,bytes INTEGER NOT NULL,active INTEGER NOT NULL)")
  c.commit()
  yield c
  c.commit()
 except Exception:
  c.rollback()
  raise
 finally:
  c.close()

def auth(authorization:str|None=Header(default=None)):
 supplied=(authorization or "").removeprefix("Bearer ")
 if not TOKEN: raise HTTPException(503,"Hosting API token is not configured")
 if not hmac.compare_digest(supplied,TOKEN): raise HTTPException(401,"Invalid hosting token")
class AppDraft(BaseModel):
 name:str=Field(min_length=1,max_length=64)
 slug:str=Field(min_length=1,max_length=48)
 kind:str="website"
 runtime:str="static"
@app.get("/health")
def health(): return {"status":"ok","service":"pocketlink-hosting-agent"}
@app.post("/api/apps",dependencies=[Depends(auth)])
def create(body:AppDraft):
 if not SLUG.fullmatch(body.slug) or body.slug in RESERVED: raise HTTPException(400,"Invalid or reserved slug")
 if body.kind not in {"website","telegram_bot"} or body.runtime not in {"static","node","python"}: raise HTTPException(400,"Unsupported workload type")
 if body.kind=="telegram_bot" and body.runtime=="static": raise HTTPException(400,"Telegram bots require Node.js or Python")
 aid=uuid.uuid4().hex
 with database() as c:
  try: c.execute("INSERT INTO apps VALUES(?,?,?,?,?,?,?,NULL)",(aid,body.name,body.slug,body.kind,body.runtime,"draft",int(time.time())))
  except sqlite3.IntegrityError: raise HTTPException(409,"Slug already exists")
 (ROOT/"apps"/aid).mkdir(parents=True,exist_ok=True)
 return {"app":{"id":aid,"name":body.name,"slug":body.slug,"kind":body.kind,"runtime":body.runtime,"state":"draft"}}
@app.get("/api/apps",dependencies=[Depends(auth)])
def list_apps():
 with database() as c: return {"items":[dict(r) for r in c.execute("SELECT * FROM apps ORDER BY created DESC")]}
def extract(upload:UploadFile,dest:Path):
 stage=dest.parent/(".stage-"+uuid.uuid4().hex); stage.mkdir(parents=True); count=total=0; seen=set()
 try:
  with zipfile.ZipFile(upload.file) as z:
   for item in z.infolist():
    count+=1; name=item.filename.replace("\\","/"); p=Path(name); canonical=str(p)
    if not p.parts: raise HTTPException(400,"Empty archive path")
    if canonical in seen: raise HTTPException(400,"Duplicate archive path")
    seen.add(canonical)
    if item.flag_bits & 0x1: raise HTTPException(400,"Encrypted archive entries are not supported")
    if count>MAX_FILES: raise HTTPException(413,"Archive has too many entries")
    if p.is_absolute() or any(x in ("..","") for x in p.parts) or "\\" in item.filename: raise HTTPException(400,"Unsafe archive path")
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
  if not (stage/"index.html").is_file(): raise HTTPException(400,"Static site ZIP requires root index.html")
  if dest.exists(): shutil.rmtree(dest)
  os.replace(stage,dest); return count,total
 except zipfile.BadZipFile: raise HTTPException(400,"Invalid ZIP archive")
 finally:
  if stage.exists(): shutil.rmtree(stage,ignore_errors=True)
@app.post("/api/apps/{aid}/deploy",dependencies=[Depends(auth)])
def deploy(aid:str,file:UploadFile=File(...)):
 with database() as c: row=c.execute("SELECT * FROM apps WHERE id=?",(aid,)).fetchone()
 if not row: raise HTTPException(404,"Application not found")
 if row["kind"]!="website" or row["runtime"]!="static": raise HTTPException(400,"Static deploy endpoint only supports static websites")
 if not file.filename or not file.filename.lower().endswith(".zip"): raise HTTPException(400,"Upload a ZIP archive")
 root=ROOT/"sites"/aid; root.mkdir(parents=True,exist_ok=True); rid=uuid.uuid4().hex
 count,size=extract(file,root/rid)
 with database() as c:
  c.execute("UPDATE releases SET active=0 WHERE app_id=?",(aid,))
  c.execute("INSERT INTO releases VALUES(?,?,?,?,?,1)",(rid,aid,int(time.time()),count,size))
  c.execute("UPDATE apps SET state='active',release=? WHERE id=?",(rid,aid))
  old=c.execute("SELECT id FROM releases WHERE app_id=? ORDER BY created DESC LIMIT -1 OFFSET 5",(aid,)).fetchall()
  for r in old: shutil.rmtree(root/r["id"],ignore_errors=True); c.execute("DELETE FROM releases WHERE id=?",(r["id"],))
 return {"deployment":{"id":rid,"app_id":aid,"file_count":count,"expanded_bytes":size,"active":True}}
@app.get("/api/apps/{aid}/deployments",dependencies=[Depends(auth)])
def history(aid:str):
 with database() as c: return {"items":[dict(r) for r in c.execute("SELECT * FROM releases WHERE app_id=? ORDER BY created DESC",(aid,))]}
@app.post("/api/apps/{aid}/rollback",dependencies=[Depends(auth)])
def rollback(aid:str,body:dict):
 rid=body.get("release_id")
 with database() as c:
  r=c.execute("SELECT * FROM releases WHERE id=? AND app_id=?",(rid,aid)).fetchone()
  if not r or not (ROOT/"sites"/aid/rid/"index.html").is_file(): raise HTTPException(404,"Release not found")
  c.execute("UPDATE releases SET active=0 WHERE app_id=?",(aid,)); c.execute("UPDATE releases SET active=1 WHERE id=?",(rid,)); c.execute("UPDATE apps SET release=?,state='active' WHERE id=?",(rid,aid))
 return {"deployment":dict(r)|{"active":True}}
@app.get("/sites/{slug}/{path:path}")
def serve(slug:str,path:str=""):
 with database() as c: r=c.execute("SELECT id,release,state FROM apps WHERE slug=?",(slug,)).fetchone()
 if not r or r["state"]!="active" or not r["release"]: raise HTTPException(404,"Site not found")
 base=(ROOT/"sites"/r["id"]/r["release"]).resolve(); target=(base/(path or "index.html")).resolve()
 if base not in target.parents and target!=base: raise HTTPException(404,"Not found")
 if target.is_dir(): target=target/"index.html"
 if not target.is_file(): target=base/"404.html"
 if not target.is_file(): raise HTTPException(404,"Not found")
 from fastapi.responses import FileResponse
 return FileResponse(target)
@app.post("/api/apps/{aid}/start",dependencies=[Depends(auth)])
def start(aid:str):
 with database() as c: r=c.execute("SELECT * FROM apps WHERE id=?",(aid,)).fetchone()
 if not r: raise HTTPException(404,"Application not found")
 if r["runtime"]=="static": raise HTTPException(400,"Static websites do not need a process")
 raise HTTPException(501,"Dynamic Node/Python execution and Telegram bot supervision are not enabled; no untrusted code is executed by this control plane")
