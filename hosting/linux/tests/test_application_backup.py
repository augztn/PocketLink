import io,sqlite3,zipfile,json,hashlib,os,stat,os,stat
import pytest
from cryptography.fernet import Fernet
from app.application_backup import BackupError,create_backup,restore_backup,FORMAT_VERSION
from app.metrics_alerts import ensure_schema as ensure_alert_schema
APP_ID="a"*32
KEY=Fernet.generate_key().decode("ascii")

def _database():
    db=sqlite3.connect(":memory:"); db.row_factory=sqlite3.Row
    db.executescript("""
    CREATE TABLE apps(id TEXT PRIMARY KEY,name TEXT NOT NULL,slug TEXT UNIQUE NOT NULL,kind TEXT NOT NULL,runtime TEXT NOT NULL,state TEXT NOT NULL,created INTEGER NOT NULL,release TEXT);
    CREATE TABLE releases(id TEXT PRIMARY KEY,app_id TEXT NOT NULL,created INTEGER NOT NULL,files INTEGER NOT NULL,bytes INTEGER NOT NULL,active INTEGER NOT NULL);
    CREATE TABLE app_secrets(app_id TEXT NOT NULL,name TEXT NOT NULL,ciphertext TEXT NOT NULL,updated INTEGER NOT NULL,PRIMARY KEY(app_id,name));
    CREATE TABLE workload_deployments(id TEXT PRIMARY KEY,app_id TEXT NOT NULL,created INTEGER NOT NULL,runtime TEXT NOT NULL,source_path TEXT NOT NULL,state TEXT NOT NULL,container_name TEXT,port INTEGER,active INTEGER NOT NULL DEFAULT 1);
    CREATE TABLE app_domains(domain TEXT PRIMARY KEY,app_id TEXT NOT NULL UNIQUE,created INTEGER NOT NULL);
    CREATE TABLE app_webhooks(app_id TEXT PRIMARY KEY,repository TEXT NOT NULL,repository_url TEXT NOT NULL,branch TEXT NOT NULL,secret_ciphertext TEXT NOT NULL,created INTEGER NOT NULL,enabled INTEGER NOT NULL DEFAULT 1);
    CREATE TABLE webhook_deliveries(delivery_id TEXT PRIMARY KEY,app_id TEXT NOT NULL,repository TEXT NOT NULL,branch TEXT NOT NULL,status TEXT NOT NULL,created INTEGER NOT NULL,updated INTEGER NOT NULL,error TEXT);
    CREATE TABLE build_runs(id TEXT PRIMARY KEY,app_id TEXT NOT NULL,created INTEGER NOT NULL,runtime TEXT NOT NULL,status TEXT NOT NULL,log TEXT NOT NULL DEFAULT '');
    CREATE TABLE workload_resource_limits(app_id TEXT PRIMARY KEY,memory_mib INTEGER NOT NULL,cpu_cores REAL NOT NULL,pids INTEGER NOT NULL,updated INTEGER NOT NULL);
    CREATE TABLE workload_health_checks(app_id TEXT PRIMARY KEY,path TEXT NOT NULL,expected_status INTEGER,request_timeout_seconds REAL NOT NULL,startup_timeout_seconds REAL NOT NULL,updated INTEGER NOT NULL);
    CREATE TABLE workload_health_recovery(app_id TEXT PRIMARY KEY,enabled INTEGER NOT NULL DEFAULT 0,failure_threshold INTEGER NOT NULL DEFAULT 3,check_interval_seconds INTEGER NOT NULL DEFAULT 30,cooldown_seconds INTEGER NOT NULL DEFAULT 300,consecutive_failures INTEGER NOT NULL DEFAULT 0,last_check INTEGER,last_recovery INTEGER,recovery_window_started INTEGER,recovery_attempts INTEGER NOT NULL DEFAULT 0,last_status TEXT NOT NULL DEFAULT 'disabled',last_error TEXT);
    CREATE TABLE workload_metric_samples(id INTEGER PRIMARY KEY AUTOINCREMENT,app_id TEXT NOT NULL,sampled_at INTEGER NOT NULL,cpu_percent REAL,memory_usage_bytes INTEGER,memory_limit_bytes INTEGER,memory_percent REAL,network_rx_bytes INTEGER,network_tx_bytes INTEGER,block_read_bytes INTEGER,block_write_bytes INTEGER,process_count INTEGER);
    CREATE TABLE app_schedules(id TEXT PRIMARY KEY,app_id TEXT NOT NULL,action TEXT NOT NULL,interval_seconds INTEGER NOT NULL,next_run INTEGER NOT NULL,enabled INTEGER NOT NULL DEFAULT 1,created INTEGER NOT NULL,updated INTEGER NOT NULL,last_run INTEGER,last_status TEXT NOT NULL DEFAULT 'pending',last_error TEXT);
    CREATE TABLE app_terminal_ssh_keys(id TEXT PRIMARY KEY,app_id TEXT NOT NULL,key_type TEXT NOT NULL,fingerprint TEXT NOT NULL,public_key TEXT NOT NULL,created INTEGER NOT NULL,UNIQUE(app_id,fingerprint));
    """)
    ensure_alert_schema(db); return db

def _seed(root,db):
    root.mkdir(parents=True,exist_ok=True); encrypted=Fernet(KEY.encode()).encrypt(b"secret").decode()
    with db:
        db.execute("INSERT INTO apps VALUES(?,?,?,?,?,?,?,?)",(APP_ID,"Demo","demo","website","node","running",10,"d"*32))
        db.execute("INSERT INTO workload_deployments VALUES(?,?,?,?,?,?,?,?,1)",("d"*32,APP_ID,10,"node",f"workloads/{APP_ID}/"+"d"*32,"running","pocketlink-"+APP_ID,43210))
        db.execute("INSERT INTO app_secrets VALUES(?,?,?,?)",(APP_ID,"TOKEN",encrypted,10))
        db.execute("INSERT INTO app_webhooks VALUES(?,?,?,?,?,?,1)",(APP_ID,"owner/repo","https://github.com/owner/repo","main",encrypted,10))
        db.execute("INSERT INTO workload_resource_limits VALUES(?,?,?,?,?)",(APP_ID,512,1.0,128,10))
        db.execute("INSERT INTO workload_health_checks VALUES(?,?,?,?,?,?)",(APP_ID,"/health/ready",204,2.5,45.0,10))
         db.execute("INSERT INTO workload_health_recovery(app_id,enabled,failure_threshold,check_interval_seconds,cooldown_seconds,last_status) VALUES(?,?,?,?,?,?)",(APP_ID,1,4,45,600,"healthy"))
        db.execute("INSERT INTO workload_metric_samples(app_id,sampled_at,cpu_percent) VALUES(?,?,?)",(APP_ID,10,95.0))
        db.execute("INSERT INTO workload_metric_alerts(app_id,metric,threshold_percent,observed_value,status,started_at) VALUES(?,?,?,?,?,?)",(APP_ID,"cpu_percent",90.0,95.0,"active",10))
        db.execute("INSERT INTO app_schedules(id,app_id,action,interval_seconds,next_run,enabled,created,updated,last_status) VALUES(?,?,?,?,?,1,?,?,?)",("e"*32,APP_ID,"restart",3600,3610,10,10,"pending"))
        db.execute("INSERT INTO app_terminal_ssh_keys VALUES(?,?,?,?,?,?)",("f"*32,APP_ID,"ssh-ed25519","SHA256:test","ssh-ed25519 AAAA-test-key",10))
    (root/"apps"/APP_ID).mkdir(parents=True)
    source=root/"workloads"/APP_ID/("d"*32); source.mkdir(parents=True); (source/"main.py").write_text("print('ok')"); os.chmod(source/"main.py",0o755)
    data=root/"app-data"/APP_ID; data.mkdir(parents=True); (data/"db.sqlite").write_bytes(b"persistent-data")

def test_backup_restore_round_trip_preserves_data_and_encrypted_credentials(tmp_path):
    src=tmp_path/"src"; db=_database(); _seed(src,db); backup=create_backup(src,db,APP_ID,KEY)
    dst=tmp_path/"dst"; restored_db=_database()
    with backup.open("rb") as stream: result=restore_backup(dst,restored_db,stream,KEY)
    assert result["restored"] and result["state"]=="stopped"
    assert (dst/"workloads"/APP_ID/("d"*32)/"main.py").read_text()=="print('ok')"
    assert stat.S_IMODE((dst/"workloads"/APP_ID/("d"*32)/"main.py").stat().st_mode)==0o755
    assert stat.S_IMODE((dst/"workloads"/APP_ID/("d"*32)/"main.py").stat().st_mode)==0o755
    assert (dst/"app-data"/APP_ID/"db.sqlite").read_bytes()==b"persistent-data"
    assert restored_db.execute("SELECT COUNT(*) FROM app_secrets").fetchone()[0]==1
    assert tuple(restored_db.execute("SELECT key_type,fingerprint FROM app_terminal_ssh_keys").fetchone())==("ssh-ed25519","SHA256:test")
    assert restored_db.execute("SELECT COUNT(*) FROM workload_metric_samples").fetchone()[0]==1
    health=restored_db.execute("SELECT path,expected_status,request_timeout_seconds,startup_timeout_seconds FROM workload_health_checks").fetchone()
    assert tuple(health)==("/health/ready",204,2.5,45.0)
    recovery=restored_db.execute("SELECT enabled,failure_threshold,check_interval_seconds,cooldown_seconds,last_status FROM workload_health_recovery").fetchone()
    assert tuple(recovery)==(1,4,45,600,"healthy")
    assert restored_db.execute("SELECT COUNT(*) FROM workload_metric_alerts").fetchone()[0]==1
    schedule=restored_db.execute("SELECT action,interval_seconds,enabled FROM app_schedules").fetchone()
    assert tuple(schedule)==("restart",3600,0)
    assert restored_db.execute("SELECT last_status FROM app_schedules").fetchone()[0]=="disabled"
    assert tuple(restored_db.execute("SELECT state,container_name,port FROM workload_deployments").fetchone())==("stopped",None,None)
    backup.unlink()

def test_restore_accepts_older_version_one_backup_without_schedule_or_health_probe_records(tmp_path):
    src=tmp_path/"legacy-src"; db=_database(); _seed(src,db)
    backup=create_backup(src,db,APP_ID,KEY)
    legacy=io.BytesIO()
    with zipfile.ZipFile(backup,"r") as original, zipfile.ZipFile(legacy,"w",zipfile.ZIP_DEFLATED) as output:
        for item in original.infolist():
            payload=original.read(item.filename)
            if item.filename=="database.json":
                rows=json.loads(payload)
                rows.pop("app_schedules",None)
                rows.pop("workload_health_checks",None)
                rows.pop("workload_health_recovery",None)
                rows.pop("app_terminal_ssh_keys",None)
                payload=json.dumps(rows).encode("utf-8")
            output.writestr(item.filename,payload)
    restored=_database()
    result=restore_backup(tmp_path/"legacy-dst",restored,io.BytesIO(legacy.getvalue()),KEY)
    assert result["restored"] is True
    assert restored.execute("SELECT COUNT(*) FROM app_schedules").fetchone()[0]==0
    assert restored.execute("SELECT COUNT(*) FROM workload_health_checks").fetchone()[0]==0
    assert restored.execute("SELECT COUNT(*) FROM workload_health_recovery").fetchone()[0]==0
    assert restored.execute("SELECT COUNT(*) FROM app_terminal_ssh_keys").fetchone()[0]==0
    backup.unlink()


def test_restore_rejects_different_secret_key_before_writing(tmp_path):
    src=tmp_path/"src"; db=_database(); _seed(src,db); backup=create_backup(src,db,APP_ID,KEY)
    dst=tmp_path/"dst"
    with backup.open("rb") as stream,pytest.raises(BackupError,match="different hosting secret key"):
        restore_backup(dst,_database(),stream,Fernet.generate_key().decode())
    assert not (dst/"apps"/APP_ID).exists(); backup.unlink()

def test_restore_never_overwrites_existing_app_or_data(tmp_path):
    src=tmp_path/"src"; db=_database(); _seed(src,db); backup=create_backup(src,db,APP_ID,KEY)
    dst=tmp_path/"dst"; target_db=_database(); _seed(dst,target_db)
    with backup.open("rb") as stream,pytest.raises(BackupError,match="never overwrites"):
        restore_backup(dst,target_db,stream,KEY)
    assert (dst/"app-data"/APP_ID/"db.sqlite").read_bytes()==b"persistent-data"; backup.unlink()

def test_restore_rejects_path_traversal(tmp_path):
    archive=io.BytesIO()
    rows={table:[] for table in ("apps","releases","app_secrets","workload_deployments","app_domains","app_webhooks","webhook_deliveries","build_runs","workload_resource_limits","workload_metric_samples","workload_metric_alerts","app_schedules","workload_health_checks","workload_health_recovery","app_terminal_ssh_keys")}
    rows["apps"]=[{"id":APP_ID,"name":"Demo","slug":"demo","kind":"website","runtime":"static","state":"draft","created":1,"release":None}]
    manifest={"format":"pocketlink-application-backup","format_version":FORMAT_VERSION,"application_id":APP_ID,"secret_key_sha256":hashlib.sha256(KEY.encode()).hexdigest()}
    with zipfile.ZipFile(archive,"w") as output:
        output.writestr("manifest.json",json.dumps(manifest))
        output.writestr("database.json",json.dumps(rows))
        output.writestr("payload/apps/"+APP_ID+"/../../escape",b"bad")
    with pytest.raises(BackupError): restore_backup(tmp_path/"dst",_database(),io.BytesIO(archive.getvalue()),KEY)
    assert not (tmp_path/"escape").exists()

def test_backup_rejects_symlinked_category_root(tmp_path):
    root=tmp_path/"src"; root.mkdir()
    outside=tmp_path/"outside"; outside.mkdir()
    (root/"apps").symlink_to(outside,target_is_directory=True)
    db=_database()
    db.execute("INSERT INTO apps VALUES(?,?,?,?,?,?,?,?)",(APP_ID,"Demo","demo","website","static","draft",1,None))
    with pytest.raises(BackupError,match="symbolic-link directory"):
        create_backup(root,db,APP_ID,KEY)
    assert list(outside.iterdir())==[]

def test_restore_rejects_symlinked_category_root_without_writing_outside(tmp_path):
    src=tmp_path/"src"; db=_database(); _seed(src,db); backup=create_backup(src,db,APP_ID,KEY)
    dst=tmp_path/"dst"; dst.mkdir()
    outside=tmp_path/"outside"; outside.mkdir()
    (dst/"apps").symlink_to(outside,target_is_directory=True)
    with backup.open("rb") as stream,pytest.raises(BackupError,match="symbolic-link directory"):
        restore_backup(dst,_database(),stream,KEY)
    assert list(outside.iterdir())==[]
    assert not list((dst/"state").glob("restore-*"))
    backup.unlink()
