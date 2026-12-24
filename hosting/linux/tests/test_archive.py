import io,zipfile,pytest
from fastapi import HTTPException
from app.main import extract
class Upload:
 def __init__(self,b): self.file=io.BytesIO(b)
def archive(entries):
 b=io.BytesIO()
 with zipfile.ZipFile(b,'w') as z:
  for n,v in entries: z.writestr(n,v)
 return b.getvalue()
def test_extract(tmp_path):
 n,s=extract(Upload(archive([('index.html','ok'),('x.css','a')])),tmp_path/'release')
 assert n==2 and s==3 and (tmp_path/'release'/'index.html').read_text()=='ok'
def test_reject_traversal(tmp_path):
 with pytest.raises(HTTPException): extract(Upload(archive([('../bad','x'),('index.html','ok')])),tmp_path/'release')
def test_requires_index(tmp_path):
 with pytest.raises(HTTPException): extract(Upload(archive([('sub/index.html','ok')])),tmp_path/'release')
