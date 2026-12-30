"""Safe, same-host PocketLink application backup and restore."""
from __future__ import annotations
import hashlib,json,os,re,shutil,sqlite3,stat,tempfile,time,uuid,zipfile
from pathlib import Path,PurePosixPath
from typing import BinaryIO
from cryptography.fernet import Fernet,InvalidToken
FORMAT_VERSION=1
MAX_ARCHIVE_BYTES=1024*1024*1024
MAX_EXPANDED_BYTES=512*1024*1024
MAX_ARCHIVE_FILES=10000
MAX_METADATA_BYTES=4*1024*1024
TABLES=("apps","releases","app_secrets","workload_deployments","app_domains","app_webhooks","webhook_deliveries","build_runs","workload_resource_limits","workload_health_checks","workload_health_recovery","workload_metric_samples","workload_metric_alerts","app_schedules","app_terminal_ssh_keys")
CATEGORIES=("apps","sites","workloads","app-data")

def _safe_directory(root:Path,name:str,create:bool=False)->Path:
    base=Path(root).resolve()
    path=base/name
    if path.is_symlink(): raise BackupError("Application storage contains a symbolic-link directory.")
    if create: path.mkdir(parents=True,exist_ok=True)
    if path.exists():
        resolved=path.resolve(strict=True)
        if resolved.parent!=base or not resolved.is_dir():
            raise BackupError("Application storage directory is outside the hosting data root.")
        return resolved
    return path

def _safe_application_path(root:Path,category:str,aid:str,create_parent:bool=False)->Path:
    parent=_safe_directory(root,category,create_parent)
    target=parent/aid
    if target.is_symlink(): raise BackupError("Application storage contains a symbolic link.")
    if target.exists():
        resolved=target.resolve(strict=True)
        if resolved.parent!=parent or not resolved.is_dir():
            raise BackupError("Application storage path is outside its category directory.")
        return resolved
    return target
class BackupError(ValueError): pass

def _key_fingerprint(key:str)->str:
    try: Fernet(key.encode("ascii"))
    except (ValueError,UnicodeEncodeError) as error: raise BackupError("A valid POCKETLINK_HOSTING_SECRET_KEY is required.") from error
    return hashlib.sha256(key.encode("ascii")).hexdigest()

def _verify_secrets(rows:list[dict],key:str,column:str)->None:
    cipher=Fernet(key.encode("ascii"))
    for row in rows:
        try: cipher.decrypt(row[column].encode("ascii"))
        except (InvalidToken,ValueError,UnicodeEncodeError,KeyError,AttributeError) as error:
            raise BackupError("Encrypted application credentials cannot be verified with this host key.") from error

def _rows(connection:sqlite3.Connection,aid:str)->dict[str,list[dict]]:
    result={}
    for table in TABLES:
        if not {r[1] for r in connection.execute(f"PRAGMA table_info({table})")}:
            raise BackupError(f"Required hosting table is missing: {table}.")
        found=(connection.execute("SELECT * FROM apps WHERE id=?",(aid,)).fetchall()
               if table=="apps" else connection.execute(f"SELECT * FROM {table} WHERE app_id=?",(aid,)).fetchall())
        result[table]=[dict(row) for row in found]
        if table in {"workload_metric_samples","workload_metric_alerts"}:
            for item in result[table]: item.pop("id",None)
    if len(result["apps"])!=1: raise BackupError("Application was not found.")
    for item in result["workload_deployments"]:
        path=PurePosixPath(item["source_path"])
        if path.is_absolute() or path.parts[:2] != ("workloads",aid) or ".." in path.parts:
            raise BackupError("Deployment metadata references an unsafe storage path.")
    return result

def _write_tree(root:Path,archive:zipfile.ZipFile,prefix:str)->tuple[int,int]:
    archive.writestr(prefix+"/",b""); count=size=0
    if not root.exists(): return count,size
    if root.is_symlink() or not root.is_dir(): raise BackupError("Application storage contains an unsupported filesystem entry.")
    for path in sorted(root.rglob("*")):
        if path.is_symlink(): raise BackupError("Application backups do not include symbolic links.")
        count+=1
        if count>MAX_ARCHIVE_FILES: raise BackupError("Application storage contains too many filesystem entries.")
        name=prefix+"/"+path.relative_to(root).as_posix()
        if path.is_dir(): archive.writestr(name+"/",b"")
        elif path.is_file():
            size+=path.stat().st_size
            if size>MAX_EXPANDED_BYTES: raise BackupError("Application storage exceeds the backup size limit.")
            archive.write(path,name)
        else: raise BackupError("Application storage contains an unsupported filesystem entry.")
    return count,size

def create_backup(root:Path,connection:sqlite3.Connection,aid:str,key:str)->Path:
    if not re.fullmatch(r"[a-f0-9]{32}",aid): raise BackupError("Invalid application identifier.")
    fingerprint=_key_fingerprint(key); rows=_rows(connection,aid)
    _verify_secrets(rows["app_secrets"],key,"ciphertext")
    _verify_secrets(rows["app_webhooks"],key,"secret_ciphertext")
    app=rows["apps"][0]; state=_safe_directory(root,"state",True)
    fd,name=tempfile.mkstemp(prefix=f"pocketlink-{aid}-",suffix=".zip",dir=state); os.close(fd); output=Path(name)
    manifest={"format":"pocketlink-application-backup","format_version":FORMAT_VERSION,"application_id":aid,
              "created_at":int(time.time()),"secret_key_sha256":fingerprint,
              "application":{"name":app["name"],"slug":app["slug"],"runtime":app["runtime"],"kind":app["kind"]}}
    try:
        with zipfile.ZipFile(output,"w",zipfile.ZIP_DEFLATED,compresslevel=6) as archive:
            manifest_data=json.dumps(manifest,separators=(",",":")).encode("utf-8")
            rows_data=json.dumps(rows,separators=(",",":")).encode("utf-8")
            if len(manifest_data)>MAX_METADATA_BYTES or len(rows_data)>MAX_METADATA_BYTES:
                raise BackupError("Backup metadata exceeds the 4 MiB safety limit.")
            archive.writestr("manifest.json",manifest_data)
            archive.writestr("database.json",rows_data)
            count=size=0
            for category in CATEGORIES:
                files,bytes_used=_write_tree(_safe_application_path(root,category,aid),archive,f"payload/{category}/{aid}")
                count+=files; size+=bytes_used
                if count>MAX_ARCHIVE_FILES or size>MAX_EXPANDED_BYTES: raise BackupError("Application storage exceeds backup safety limits.")
        if output.stat().st_size>MAX_ARCHIVE_BYTES: raise BackupError("Backup exceeds the 1 GiB archive limit.")
        return output
    except Exception:
        output.unlink(missing_ok=True); raise

def _insert(connection:sqlite3.Connection,table:str,rows:list[dict])->None:
    columns={r[1] for r in connection.execute(f"PRAGMA table_info({table})")}
    for row in rows:
        if not isinstance(row,dict) or not row or not set(row).issubset(columns):
            raise BackupError(f"Backup database records are invalid for {table}.")
        names=list(row)
        connection.execute(f"INSERT INTO {table} ({','.join(names)}) VALUES ({','.join('?' for _ in names)})",tuple(row[n] for n in names))

def restore_backup(root:Path,connection:sqlite3.Connection,upload:BinaryIO,key:str)->dict:
    fingerprint=_key_fingerprint(key); upload.seek(0,os.SEEK_END); compressed=upload.tell(); upload.seek(0)
    if compressed<=0 or compressed>MAX_ARCHIVE_BYTES: raise BackupError("Backup must be between 1 byte and 1 GiB.")
    try: archive=zipfile.ZipFile(upload)
    except (zipfile.BadZipFile,OSError) as error: raise BackupError("Uploaded file is not a valid backup ZIP.") from error
    with archive:
        infos=archive.infolist(); names=[i.filename for i in infos]
        if len(infos)>MAX_ARCHIVE_FILES or len(names)!=len(set(names)) or sum(i.file_size for i in infos)>MAX_EXPANDED_BYTES:
            raise BackupError("Backup exceeds archive limits or contains duplicate entries.")
        if "manifest.json" not in names or "database.json" not in names: raise BackupError("Backup metadata is missing.")
        try:
            if archive.getinfo("manifest.json").file_size>MAX_METADATA_BYTES or archive.getinfo("database.json").file_size>MAX_METADATA_BYTES:
                raise BackupError("Backup metadata exceeds its size limit.")
            manifest=json.loads(archive.read("manifest.json")); rows=json.loads(archive.read("database.json"))
        except (ValueError,UnicodeDecodeError,KeyError,zipfile.BadZipFile) as error: raise BackupError("Backup metadata is invalid.") from error
        if not isinstance(manifest,dict) or manifest.get("format")!="pocketlink-application-backup" or manifest.get("format_version")!=FORMAT_VERSION:
            raise BackupError("Unsupported PocketLink backup format.")
        aid=manifest.get("application_id")
        if not isinstance(aid,str) or not re.fullmatch(r"[a-f0-9]{32}",aid): raise BackupError("Invalid application identifier in backup.")
        if manifest.get("secret_key_sha256")!=fingerprint: raise BackupError("Backup uses a different hosting secret key; configure the original key before restoring.")
        if isinstance(rows,dict) and set(rows).issubset(set(TABLES)):
            # Version 1 backups may predate schedules, HTTP probes, or app-scoped SSH keys.
            optional_legacy_tables={"app_schedules","workload_health_checks","workload_health_recovery","app_terminal_ssh_keys"}
            missing=set(TABLES)-set(rows)
            if missing.issubset(optional_legacy_tables):
                for table in missing:
                    rows[table]=[]
        if not isinstance(rows,dict) or set(rows)!=set(TABLES) or not isinstance(rows["apps"],list) or len(rows["apps"])!=1:
            raise BackupError("Backup database records are incomplete.")
        app=rows["apps"][0]
        if not isinstance(app,dict) or app.get("id")!=aid or not re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,46}[a-z0-9])?",str(app.get("slug",""))):
            raise BackupError("Backup application metadata is invalid.")
        if app.get("kind") not in {"website","telegram_bot"} or app.get("runtime") not in {"static","node","python","go","php","bun","deno"}:
            raise BackupError("Backup application runtime is invalid.")
        for table in TABLES:
            if not isinstance(rows[table],list): raise BackupError(f"Backup records are invalid for {table}.")
            if table!="apps" and any(not isinstance(r,dict) or r.get("app_id")!=aid for r in rows[table]):
                raise BackupError(f"Backup records contain an invalid application reference in {table}.")
        _verify_secrets(rows["app_secrets"],key,"ciphertext"); _verify_secrets(rows["app_webhooks"],key,"secret_ciphertext")
        if connection.execute("SELECT 1 FROM apps WHERE id=?",(aid,)).fetchone(): raise BackupError("An application with this ID already exists; restore never overwrites an existing app.")
        if connection.execute("SELECT 1 FROM apps WHERE slug=?",(app["slug"],)).fetchone(): raise BackupError("An application already uses this slug.")
        expected={f"payload/{category}/{aid}" for category in CATEGORIES}
        state=_safe_directory(root,"state",True)
        stage=state/("restore-"+uuid.uuid4().hex); moved=[]
        try:
            stage.mkdir(parents=True,exist_ok=False); total=0
            for info in infos:
                if info.filename in {"manifest.json","database.json"}: continue
                path=PurePosixPath(info.filename)
                if path.is_absolute() or ".." in path.parts or "\\" in info.filename or "\0" in info.filename:
                    raise BackupError("Backup contains an unsafe filesystem path.")
                if not any(path.as_posix()==base or path.as_posix().startswith(base+"/") for base in expected):
                    raise BackupError("Backup contains an unexpected filesystem path.")
                mode=(info.external_attr>>16)&0o170000
                if mode==stat.S_IFLNK or mode not in {0,stat.S_IFREG,stat.S_IFDIR}:
                    raise BackupError("Backup archives cannot contain symbolic links or special files.")
                target=stage.joinpath(*path.parts)
                if info.is_dir():
                    target.mkdir(parents=True,exist_ok=True)
                    directory_mode=stat.S_IMODE(info.external_attr>>16)&0o755
                    if directory_mode: os.chmod(target,directory_mode)
                    continue
                target.parent.mkdir(parents=True,exist_ok=True)
                with archive.open(info) as source,target.open("xb") as destination:
                    while True:
                        chunk=source.read(1024*1024)
                        if not chunk: break
                        total+=len(chunk)
                        if total>MAX_EXPANDED_BYTES: raise BackupError("Backup expands beyond 512 MiB.")
                        destination.write(chunk)
                file_mode=stat.S_IMODE(info.external_attr>>16)&0o755
                os.chmod(target,file_mode or 0o644)
            for category in CATEGORIES:
                staged=stage/"payload"/category/aid; staged.mkdir(parents=True,exist_ok=True)
                target=_safe_application_path(root,category,aid,create_parent=True)
                if target.exists(): raise BackupError("Application storage already exists; restore will not overwrite files.")
                os.replace(staged,target); moved.append(target)
            for schedule in rows["app_schedules"]:
                schedule["enabled"]=0
                schedule["last_status"]="disabled"
                schedule["last_error"]=None
            for deployment in rows["workload_deployments"]:
                path=PurePosixPath(deployment.get("source_path",""))
                if path.is_absolute() or path.parts[:2] != ("workloads",aid) or ".." in path.parts:
                    raise BackupError("Backup deployment metadata references an unsafe source path.")
                deployment["state"]="stopped"; deployment["container_name"]=None; deployment["port"]=None
            app["state"]="active" if app["runtime"]=="static" and app.get("release") else "stopped" if app["runtime"]!="static" else "draft"
            with connection:
                for table in TABLES: _insert(connection,table,rows[table])
            return {"app_id":aid,"name":app["name"],"slug":app["slug"],"runtime":app["runtime"],"state":app["state"],"restored":True}
        except Exception:
            for target in reversed(moved): shutil.rmtree(target,ignore_errors=True)
            raise
        finally: shutil.rmtree(stage,ignore_errors=True)
