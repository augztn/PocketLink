package io.github.augztn.pocketlink.ssdbridge

import fi.iki.elonen.NanoHTTPD

/** Minimal browser client served by the same origin as the authenticated native API. */
internal object NativeWebUi {
    fun response(): NanoHTTPD.Response =
        NanoHTTPD.newFixedLengthResponse(
            NanoHTTPD.Response.Status.OK,
            "text/html; charset=utf-8",
            HTML
        ).apply {
            addHeader("Cache-Control", "no-store")
            addHeader("Content-Security-Policy", "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; frame-ancestors 'none'")
            addHeader("X-Content-Type-Options", "nosniff")
            addHeader("Referrer-Policy", "no-referrer")
            addHeader("X-Frame-Options", "DENY")
        }

    private val HTML = """
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="color-scheme" content="dark">
<title>PocketLink</title>
<style>
:root{font-family:system-ui,-apple-system,sans-serif;color:#f4f4f5;background:#101114;font-synthesis:none}
*{box-sizing:border-box}body{margin:0;min-height:100vh;background:radial-gradient(ellipse at 50% -20%,#252936 0,transparent 55%),#101114}
main{width:min(920px,100%);margin:auto;padding:28px 18px 64px}.brand{display:flex;align-items:center;gap:12px;margin:14px 0 34px}.mark{width:42px;height:42px;border-radius:14px;background:#272a33;display:grid;place-items:center;font-weight:800;color:#c5d2ff}.brand strong{font-size:19px;letter-spacing:.2px}.brand small{display:block;color:#9699a4;font-size:12px;margin-top:2px}
.panel{background:#191b20;border:1px solid #2b2e36;border-radius:22px;padding:24px;box-shadow:0 18px 60px #0005}.login{max-width:420px;margin:9vh auto}.muted{color:#9b9eaa}.login h1{font-size:25px;margin:0 0 8px}.login p{font-size:14px;line-height:1.5;margin:0 0 24px}
label{display:block;font-size:13px;color:#b9bbc4;margin:16px 0 7px}input{width:100%;border:1px solid #353944;background:#111318;color:#fff;padding:13px 14px;border-radius:12px;font:inherit;outline:none}input:focus{border-color:#8b9fe8}
button,.button{border:0;border-radius:12px;padding:11px 15px;background:#d8e0ff;color:#171923;font:600 14px system-ui;cursor:pointer;text-decoration:none;display:inline-flex;align-items:center;justify-content:center;gap:7px}button.secondary{background:#292d36;color:#eceef5;border:1px solid #393d48}button.danger{background:#42252a;color:#ffdadd}button:disabled{opacity:.5;cursor:wait}
form button{width:100%;margin-top:22px;padding:13px}.error{color:#ff9a9f;font-size:13px;min-height:20px;margin-top:12px}
#app{display:none}.toolbar{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap;margin-bottom:18px}.toolbar h1{font-size:24px;margin:0}.actions{display:flex;gap:8px;flex-wrap:wrap}.path{font-size:13px;color:#aeb2bf;overflow-wrap:anywhere;margin:12px 0 18px}
.file{display:flex;align-items:center;gap:13px;padding:14px 2px;border-bottom:1px solid #2b2e36}.file:last-child{border:0}.fileicon{width:40px;height:40px;border-radius:12px;background:#262a34;display:grid;place-items:center;font-size:18px}.filename{min-width:0;flex:1}.filename strong{display:block;font-size:14px;overflow-wrap:anywhere}.filename small{display:block;color:#9397a3;font-size:12px;margin-top:4px}.file button{padding:8px 11px;font-size:12px}.empty{text-align:center;padding:40px 10px;color:#9699a4}.notice{font-size:12px;color:#9296a2;margin-top:18px}
@media(max-width:520px){main{padding:18px 13px 40px}.panel{padding:18px;border-radius:18px}.login{margin:7vh auto}.toolbar h1{font-size:21px}.file{gap:9px}.fileicon{width:36px;height:36px}}
</style>
</head>
<body>
<main>
<header class="brand"><div class="mark">PL</div><div><strong>PocketLink</strong><small>Private files, on your devices</small></div></header>
<section id="login" class="panel login">
<h1>Sign in to PocketLink</h1>
<p class="muted">Enter the server password to browse files. Your password is used only for this browser session.</p>
<form id="loginForm">
<label for="username">Username</label><input id="username" value="admin" autocomplete="username" required>
<label for="password">Password</label><input id="password" type="password" autocomplete="current-password" required>
<button id="loginButton" type="submit">Continue</button>
<div id="loginError" class="error" role="alert"></div>
</form>
<div class="notice">Use this page only over Tailscale or a trusted HTTPS connection.</div>
</section>
<section id="app" class="panel">
<div class="toolbar"><div><h1>Files</h1><div class="muted" style="font-size:13px;margin-top:5px">Internal shared storage</div></div>
<div class="actions">
<button class="secondary" id="upButton">Up</button>
<button class="secondary" id="newFolder">New folder</button>
<label class="button" style="margin:0">Upload<input id="uploadInput" type="file" multiple hidden></label>
<button class="secondary" id="logout">Sign out</button>
</div></div>
<div id="path" class="path">/</div>
<div id="files"><div class="empty">Loading files…</div></div>
<div id="appError" class="error" role="alert"></div>
</section>
</main>
<script>
(function(){
'use strict';
var credential=null,currentPath='';
var login=document.getElementById('login'),app=document.getElementById('app');
function authHeaders(extra){var headers=extra||{};if(credential)headers.Authorization='Basic '+credential;return headers}
function api(url,options){options=options||{};options.headers=authHeaders(options.headers||{});return fetch(url,options).then(function(response){if(response.status===401){credential=null;showLogin('Your session ended. Sign in again.');throw new Error('Unauthorized')}if(!response.ok)return response.json().catch(function(){return {detail:'Request failed'}}).then(function(body){throw new Error(body.detail||'Request failed')});return response})}
function showLogin(message){app.style.display='none';login.style.display='block';document.getElementById('loginError').textContent=message||'';document.getElementById('password').value='';}
function showApp(){login.style.display='none';app.style.display='block';loadFiles()}
function encodedPath(path){return encodeURIComponent(path)}
function loadFiles(){document.getElementById('path').textContent='/'+currentPath;document.getElementById('appError').textContent='';api('/api/files/?path='+encodedPath(currentPath)).then(function(r){return r.json()}).then(function(data){renderFiles(data.items||[])}).catch(function(e){document.getElementById('appError').textContent=e.message})}
function renderFiles(items){var root=document.getElementById('files');root.textContent='';if(!items.length){var empty=document.createElement('div');empty.className='empty';empty.textContent='This folder is empty';root.appendChild(empty);return}
items.forEach(function(item){var row=document.createElement('div');row.className='file';var icon=document.createElement('div');icon.className='fileicon';icon.textContent=item.type==='directory'?'📁':'📄';var name=document.createElement('div');name.className='filename';var title=document.createElement('strong');title.textContent=item.name;var meta=document.createElement('small');meta.textContent=item.type==='directory'?'Folder':formatSize(item.size);name.appendChild(title);name.appendChild(meta);row.appendChild(icon);row.appendChild(name);
if(item.type==='directory'){var open=document.createElement('button');open.className='secondary';open.textContent='Open';open.onclick=function(){currentPath=currentPath?currentPath+'/'+item.name:item.name;loadFiles()};row.appendChild(open)}
else{var download=document.createElement('button');download.textContent='Download';download.onclick=function(){downloadFile(item.name)};row.appendChild(download)}
var more=document.createElement('button');more.className='secondary';more.textContent='⋯';more.title='Rename or delete';more.onclick=function(){manageItem(item)};row.appendChild(more);root.appendChild(row)})}
function formatSize(bytes){if(!bytes)return '0 B';var units=['B','KB','MB','GB','TB'],i=0;while(bytes>=1024&&i<units.length-1){bytes/=1024;i++}return bytes.toFixed(i?1:0)+' '+units[i]}
function filePath(name){return currentPath?currentPath+'/'+name:name}
function downloadFile(name){var url='/api/files/download?path='+encodedPath(filePath(name));api(url).then(function(r){return r.blob()}).then(function(blob){var a=document.createElement('a'),objectUrl=URL.createObjectURL(blob);a.href=objectUrl;a.download=name;a.click();URL.revokeObjectURL(objectUrl)}).catch(function(e){document.getElementById('appError').textContent=e.message})}
function manageItem(item){var choice=prompt('Type R to rename or D to delete "'+item.name+'".');if(!choice)return;if(choice.toLowerCase()==='r'){var name=prompt('New name',item.name);if(!name)return;api('/api/files/rename',{method:'PATCH',headers:{'Content-Type':'application/json'},body:JSON.stringify({path:filePath(item.name),new_name:name})}).then(loadFiles).catch(showError)}else if(choice.toLowerCase()==='d'){if(!confirm('Delete '+item.name+'?'))return;api('/api/files/item?path='+encodedPath(filePath(item.name)),{method:'DELETE'}).then(loadFiles).catch(showError)}}
function showError(e){document.getElementById('appError').textContent=e.message}
document.getElementById('loginForm').addEventListener('submit',function(event){event.preventDefault();var username=document.getElementById('username').value,password=document.getElementById('password').value;var button=document.getElementById('loginButton');button.disabled=true;document.getElementById('loginError').textContent='';credential=btoa(unescape(encodeURIComponent(username+':'+password)));password='';api('/api/auth/check').then(function(){currentPath='';showApp()}).catch(function(e){credential=null;document.getElementById('loginError').textContent=e.message==='Unauthorized'?'Incorrect username or password.':e.message}).finally(function(){button.disabled=false})});
document.getElementById('logout').onclick=function(){credential=null;currentPath='';showLogin('')};
document.getElementById('upButton').onclick=function(){if(!currentPath)return;currentPath=currentPath.includes('/')?currentPath.substring(0,currentPath.lastIndexOf('/')):'';loadFiles()};
document.getElementById('newFolder').onclick=function(){var name=prompt('Folder name');if(!name)return;api('/api/files/mkdir',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({path:currentPath,name:name})}).then(loadFiles).catch(showError)};
document.getElementById('uploadInput').onchange=function(event){var files=Array.from(event.target.files||[]);var queue=Promise.resolve();files.forEach(function(file){queue=queue.then(function(){var form=new FormData();form.append('file',file,file.name);return api('/api/files/upload?path='+encodedPath(currentPath),{method:'POST',body:form})})});queue.then(loadFiles).catch(showError).finally(function(){event.target.value=''})};
})();
</script>
</body>
</html>
""".trimIndent()
}