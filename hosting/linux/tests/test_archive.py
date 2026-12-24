import io, zipfile
import pytest
from fastapi import HTTPException
from app.main import unpack
class Upload:
 def __init__(self,b): self.file=io.BytesIO(b)
def archive(items):
 b=io.BytesIO()
 with zipfile.ZipFile(b,"w") as z:
  for n,v in items: z.writestr(n,v)
 return b.getvalue()
def test_extract(tmp_path):
 n,s=unpack(Upload(archive([("index.html","ok"),("a.css","x")])),tmp_path/"r")
 assert n==2 and s==3 and (tmp_path/"r"/"index.html").read_text()=="ok"
def test_reject_traversal(tmp_path):
 with pytest.raises(HTTPException): unpack(Upload(archive([("../escape","x"),("index.html","ok")])),tmp_path/"r")
def test_require_index(tmp_path):
 with pytest.raises(HTTPException): unpack(Upload(archive([("nested/index.html","ok")])),tmp_path/"r")
