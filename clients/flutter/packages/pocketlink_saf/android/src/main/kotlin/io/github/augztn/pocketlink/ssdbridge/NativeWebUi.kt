// SPDX-License-Identifier: GPL-3.0-only
package io.github.augztn.pocketlink.ssdbridge

import fi.iki.elonen.NanoHTTPD

/** Same-origin browser client for PocketLink's authenticated native storage API. */
internal object NativeWebUi {
    fun response(): NanoHTTPD.Response =
        NanoHTTPD.newFixedLengthResponse(
            NanoHTTPD.Response.Status.OK,
            "text/html; charset=utf-8",
            HTML
        ).apply {
            addHeader("Cache-Control", "no-store")
            addHeader("Content-Security-Policy", "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; img-src 'self' data: blob:; media-src 'self' blob:; frame-src 'self' blob:; base-uri 'none'; frame-ancestors 'none'")
            addHeader("X-Content-Type-Options", "nosniff")
            addHeader("Referrer-Policy", "no-referrer")
            addHeader("X-Frame-Options", "DENY")
        }

    private val HTML = """
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="color-scheme" content="dark light">
<title>PocketLink</title>
<style>
:root{color-scheme:dark;--bg:#101114;--surface:#181a20;--surface2:#1e2027;--line:#30333d;--text:#f0f1f5;--muted:#a0a8b8;--accent:#a6a2ff;--accent-soft:#29283f;--ok:#4ade80;--bad:#f87171;--radius:15px;font:14px/1.5 system-ui,-apple-system,"Segoe UI",sans-serif}
:root[data-theme="light"]{color-scheme:light;--bg:#f5f6f8;--surface:#fff;--surface2:#f0f1f4;--line:#e1e4e9;--text:#191b20;--muted:#626b7b;--accent:#4f46e5;--accent-soft:#eeedff;--ok:#137035;--bad:#c62828}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);min-height:100vh}button,input,select{font:inherit;color:inherit}button{cursor:pointer}button:focus-visible,input:focus-visible,select:focus-visible{outline:2px solid var(--accent);outline-offset:2px}a{color:inherit;text-decoration:none}
.shell{min-height:100vh;display:grid;grid-template-columns:232px minmax(0,1fr)}.sidebar{position:sticky;top:0;height:100vh;padding:20px 13px;background:var(--surface);border-right:1px solid var(--line);display:flex;flex-direction:column;gap:18px}
.brand{display:flex;align-items:center;gap:10px;padding:3px 8px 14px;font-size:17px;font-weight:700;letter-spacing:-.3px}.logo{width:32px;height:32px;border-radius:11px;background:var(--accent-soft);color:var(--accent);display:grid;place-items:center;font-size:13px;font-weight:800}.brand small{display:block;font-size:11px;font-weight:450;color:var(--muted);letter-spacing:0}
.nav-label{padding:0 10px;color:var(--muted);font-size:10px;font-weight:700;letter-spacing:.1em;text-transform:uppercase}.nav-item{display:flex;align-items:center;gap:11px;padding:10px 12px;border-radius:10px;color:var(--muted);font-weight:550}.nav-item.active{background:var(--accent-soft);color:var(--accent)}.nav-icon{width:20px;text-align:center;font-size:16px}.side-bottom{margin-top:auto;border-top:1px solid var(--line);padding:14px 8px 2px;color:var(--muted);font-size:12px}.side-bottom strong{color:var(--text);font-weight:600}
.main{min-width:0}.topbar{height:64px;padding:0 clamp(16px,3vw,36px);display:flex;align-items:center;justify-content:space-between;border-bottom:1px solid var(--line);background:var(--surface);gap:12px}.top-left,.top-actions{display:flex;align-items:center;gap:10px;min-width:0}.top-title{font-weight:650;font-size:15px}.connection{display:flex;align-items:center;gap:7px;color:var(--muted);font-size:12px}.dot{width:7px;height:7px;border-radius:50%;background:var(--ok)}
.icon-btn,.btn{border:1px solid var(--line);background:var(--surface);border-radius:9px;min-height:36px;padding:0 12px;display:inline-flex;align-items:center;justify-content:center;gap:7px;font-size:13px;font-weight:550}.icon-btn{width:38px;padding:0}.btn.primary{background:var(--accent);border-color:var(--accent);color:#101114}.btn.quiet{background:transparent}.btn.danger{color:var(--bad)}.btn:disabled{opacity:.5;cursor:not-allowed}
.content{max-width:1200px;margin:0 auto;padding:30px clamp(16px,3vw,38px) 50px}.page-heading{display:flex;align-items:flex-end;justify-content:space-between;gap:16px;flex-wrap:wrap;margin-bottom:22px}.page-heading h1{font-size:25px;line-height:1.2;margin:0 0 5px;letter-spacing:-.5px}.page-heading p{margin:0;color:var(--muted);font-size:13px}
.storage-row{display:grid;grid-template-columns:minmax(210px,1fr) minmax(180px,2fr) auto;gap:12px;align-items:center;margin-bottom:16px}.storage-select{min-height:42px;border:1px solid var(--line);background:var(--surface);border-radius:11px;padding:0 12px;width:100%}.storage-meta{display:flex;align-items:center;gap:10px;min-width:0;color:var(--muted);font-size:12px}.storage-meta strong{color:var(--text);font-weight:600}.capacity{height:5px;background:var(--line);border-radius:9px;overflow:hidden;flex:1;max-width:170px}.capacity span{display:block;height:100%;background:var(--accent);width:0}
.card{background:var(--surface);border:1px solid var(--line);border-radius:var(--radius);min-width:0}.file-toolbar{padding:13px 15px;display:flex;align-items:center;gap:10px;flex-wrap:wrap;border-bottom:1px solid var(--line)}.search{min-width:150px;flex:1;max-width:360px;min-height:36px;border:1px solid var(--line);border-radius:9px;background:var(--bg);padding:0 12px}.crumbs{display:flex;align-items:center;gap:7px;flex-wrap:wrap;color:var(--muted);font-size:12px;padding:13px 16px;border-bottom:1px solid var(--line)}.crumbs button{border:0;background:none;color:var(--accent);padding:0}.crumbs span:last-child{color:var(--text);font-weight:600}
.file-head,.file-row{display:grid;grid-template-columns:minmax(0,1fr) 120px 160px 92px;align-items:center;gap:12px;padding:11px 16px}.file-head{font-size:11px;color:var(--muted);font-weight:650;border-bottom:1px solid var(--line)}.file-row{min-height:62px;border-bottom:1px solid var(--line)}.file-row:last-child{border-bottom:0}.file-main{display:flex;align-items:center;gap:12px;min-width:0}.file-icon{width:38px;height:38px;border-radius:10px;background:var(--surface2);display:grid;place-items:center;flex:none;font-size:17px}.file-name{min-width:0}.file-name strong{display:block;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-size:13px;font-weight:600}.file-name small{display:block;color:var(--muted);font-size:11px;margin-top:2px}.file-size,.file-date{color:var(--muted);font-size:12px}.file-actions{display:flex;justify-content:flex-end;gap:5px}.small-btn{border:1px solid var(--line);background:var(--surface2);border-radius:8px;padding:6px 9px;font-size:11px}.empty{padding:54px 18px;text-align:center;color:var(--muted)}.empty strong{display:block;color:var(--text);font-size:14px;margin-bottom:4px}
.status{font-size:12px;color:var(--muted);min-height:20px;margin:12px 2px}.status.error{color:var(--bad)}.status.success{color:var(--ok)}
.login-wrap{min-height:calc(100vh - 64px);display:grid;place-items:center;padding:24px}.login-card{width:min(420px,100%);padding:28px}.login-card h1{margin:0 0 8px;font-size:24px}.login-card p{color:var(--muted);font-size:13px;margin:0 0 22px}.field{display:block;margin:14px 0 6px;color:var(--muted);font-size:12px}.field-input{width:100%;min-height:42px;border:1px solid var(--line);border-radius:10px;background:var(--bg);padding:0 12px}.login-card .btn{width:100%;margin-top:20px;min-height:42px}.login-note{font-size:11px;color:var(--muted);margin-top:18px}.legal-notice{margin:18px 0 0;padding-top:14px;border-top:1px solid var(--line);font-size:11px;line-height:1.6;color:var(--muted)}.legal-notice a{color:var(--accent);text-decoration:underline}
.modal-backdrop{position:fixed;inset:0;background:#0009;z-index:60;display:none;align-items:center;justify-content:center;padding:20px}.modal-backdrop.open{display:flex}.preview{width:min(900px,100%);max-height:90vh;background:var(--surface);border:1px solid var(--line);border-radius:16px;overflow:hidden;display:flex;flex-direction:column}.preview-head{padding:12px 16px;display:flex;justify-content:space-between;align-items:center;border-bottom:1px solid var(--line)}.preview-body{padding:16px;overflow:auto;display:grid;place-items:center;min-height:200px}.preview-body img,.preview-body video{max-width:100%;max-height:72vh}.preview-body iframe{width:100%;height:72vh;border:0}
.mobile-menu{display:none}
@media(max-width:850px){.shell{display:block}.sidebar{position:fixed;z-index:50;left:0;top:0;bottom:0;width:min(290px,85vw);transform:translateX(-105%);transition:transform .2s;box-shadow:0 12px 40px #0007}.sidebar.open{transform:translateX(0)}.mobile-menu{display:inline-flex}.storage-row{grid-template-columns:1fr auto}.storage-meta{grid-column:1/-1}.content{padding-top:22px}}
@media(max-width:600px){.file-head{display:none}.file-row{grid-template-columns:minmax(0,1fr) auto;gap:8px;padding:11px 12px}.file-size{display:none}.file-date{display:none}.file-actions{grid-column:2;grid-row:1}.file-main{grid-column:1;grid-row:1}.page-heading h1{font-size:22px}.topbar{height:58px}.content{padding-left:12px;padding-right:12px}.file-toolbar{padding:10px}.login-card{padding:22px}.storage-row{grid-template-columns:1fr}.storage-meta{grid-column:auto}}
</style>
</head>
<body>
<div id="loginView" class="login-wrap">
<section class="card login-card">
<div class="brand" style="padding:0 0 22px"><div class="logo">PL</div><div>PocketLink<small>Private storage, wherever you are</small></div></div>
<h1>Sign in</h1><p>Use your PocketLink server credentials to access your files.</p>
<form id="loginForm">
<label class="field" for="username">Username</label><input class="field-input" id="username" value="admin" autocomplete="username" required>
<label class="field" for="password">Password</label><input class="field-input" id="password" type="password" autocomplete="current-password" required>
<button class="btn primary" id="loginButton" type="submit">Continue</button>
<div id="loginError" class="status error" role="alert"></div>
</form>
<div class="login-note">Your password is sent only to this PocketLink server over the current connection. Use Tailscale or HTTPS for remote access.</div>
<div class="legal-notice">PocketLink · Copyright © 2026 Augztn. Licensed under <a href="https://www.gnu.org/licenses/gpl-3.0.txt" target="_blank" rel="noopener noreferrer">GNU GPL-3.0-only</a>. This program comes WITHOUT ANY WARRANTY, to the extent permitted by law.</div>
</section>
</div>
<div id="appView" class="shell" hidden>
<aside id="sidebar" class="sidebar">
<div class="brand"><div class="logo">PL</div><div>PocketLink<small>Personal file server</small></div></div>
<div class="nav-label">Workspace</div>
<a class="nav-item active" href="#" aria-current="page"><span class="nav-icon">▦</span>Files</a>
<div class="side-bottom"><div><span class="dot" style="display:inline-block;margin-right:7px"></span><strong>Server connected</strong></div><div style="margin-top:5px">Authenticated browser session</div></div>
</aside>
<div class="main">
<header class="topbar">
<div class="top-left"><button class="icon-btn mobile-menu" id="menuButton" aria-label="Open navigation">☰</button><div class="top-title">File manager</div><div class="connection"><span class="dot"></span>Connected</div></div>
<div class="top-actions"><button class="icon-btn" id="themeButton" title="Toggle theme" aria-label="Toggle theme">◐</button><button class="btn quiet" id="logoutButton">Sign out</button></div>
</header>
<main class="content">
<div class="page-heading"><div><h1>Your files</h1><p>Browse and manage files stored on your PocketLink host.</p></div><button class="btn primary" id="uploadButton">＋ Upload files</button></div>
<div class="storage-row">
<select id="storageSelect" class="storage-select" aria-label="Storage location"><option value="internal">Phone storage</option></select>
<div class="storage-meta"><strong id="storageName">Phone storage</strong><span id="storageStatus">Internal shared storage</span><div class="capacity"><span id="capacityFill"></span></div><span id="capacityText"></span></div>
<button class="btn" id="refreshButton">↻ Refresh</button>
</div>
<section class="card">
<div class="file-toolbar">
<input id="searchInput" class="search" type="search" placeholder="Search this folder…" aria-label="Search files">
<button class="btn" id="upButton">↑ Up</button><button class="btn" id="newFolderButton">＋ New folder</button>
<label class="btn" for="fileInput">Upload<input id="fileInput" type="file" multiple hidden></label>

</div>
<nav id="breadcrumbs" class="crumbs" aria-label="Folder path"><span>/</span></nav>
<div class="file-head"><span>Name</span><span>Size</span><span>Modified</span><span></span></div>
<div id="fileList"><div class="empty"><strong>Loading files…</strong>Connecting to storage</div></div>
</section>
<div id="status" class="status" role="status" aria-live="polite"></div>
<div class="legal-notice">PocketLink · Copyright © 2026 Augztn. Licensed under <a href="https://www.gnu.org/licenses/gpl-3.0.txt" target="_blank" rel="noopener noreferrer">GNU GPL-3.0-only</a>. This program comes WITHOUT ANY WARRANTY, to the extent permitted by law.</div>
</main>
</div>
</div>
<div id="previewModal" class="modal-backdrop" role="dialog" aria-modal="true" aria-label="File preview">
<div class="preview"><div class="preview-head"><strong id="previewTitle">Preview</strong><button class="icon-btn" id="closePreview" aria-label="Close preview">×</button></div><div id="previewBody" class="preview-body"></div></div>
</div>
<script>
(function(){
'use strict';
var credential=null,currentPath='',currentVolume='internal',volumes=[],allItems=[],previewUrl=null;
var $=function(id){return document.getElementById(id)};
var loginView=$('loginView'),appView=$('appView');
function authHeaders(extra){var h=extra||{};if(credential)h.Authorization='Basic '+credential;return h}
function api(url,options){options=options||{};options.headers=authHeaders(options.headers||{});return fetch(url,options).then(function(r){if(r.status===401){credential=null;showLogin('Your session expired. Sign in again.');throw new Error('Unauthorized')}if(!r.ok)return r.json().catch(function(){return {detail:'Request failed'}}).then(function(x){throw new Error(x.detail||'Request failed')});return r})}
function q(value){return encodeURIComponent(value||'')}
function queryPath(path){return '?path='+q(path)}
function endpoint(base,path,volume){var params=[];if(volume&&volume!=='internal')params.push('volume='+q(volume));params.push('path='+q(path));return base+'?'+params.join('&')}
function activeVolume(){return volumes.find(function(v){return v.id===currentVolume})}
function showLogin(message){appView.hidden=true;loginView.style.display='grid';$('loginError').textContent=message||'';$('password').value=''}
function showApp(){$('password').value='';loginView.style.display='none';appView.hidden=false;loadVolumes().then(loadFiles).catch(showError)}
function setStatus(message,type){$('status').textContent=message||'';$('status').className='status'+(type?' '+type:'')}
function showError(e){setStatus(e&&e.message?e.message:String(e),'error')}
function loadVolumes(){return api('/api/storage/volumes').then(function(r){return r.json()}).then(function(data){volumes=data.items||[];var select=$('storageSelect');select.textContent='';var internal=document.createElement('option');internal.value='internal';internal.textContent='Phone storage';select.appendChild(internal);volumes.forEach(function(v){var o=document.createElement('option');o.value=v.id;o.textContent=v.name+(v.available?'':' (unavailable)');o.disabled=!v.available;select.appendChild(o)});if(currentVolume!=='internal'&&!volumes.some(function(v){return v.id===currentVolume&&v.available}))currentVolume='internal';select.value=currentVolume;renderStorageMeta()})}
function renderStorageMeta(){var v=activeVolume(),writable=currentVolume==='internal'||!!(v&&v.available&&v.writable);$('uploadButton').disabled=!writable;$('fileInput').disabled=!writable;$('newFolderButton').disabled=!writable;if(currentVolume==='internal'){$('storageName').textContent='Phone storage';$('storageStatus').textContent='Internal shared storage';$('capacityFill').style.width='0';$('capacityText').textContent='';return}if(!v){$('storageName').textContent='Storage unavailable';$('storageStatus').textContent='Reconnect the drive or grant access';$('capacityFill').style.width='0';$('capacityText').textContent='';return}$('storageName').textContent=v.name;$('storageStatus').textContent=v.writable?'Available · Writable':v.available?'Available · Read only':'Unavailable';$('capacityFill').style.width=(v.usage_percent||0)+'%';$('capacityText').textContent=typeof v.available_bytes==='number'?formatSize(v.available_bytes)+' free':''}
function loadFiles(){setStatus('');$('fileList').innerHTML='<div class="empty"><strong>Loading files…</strong>Please wait</div>';renderBreadcrumbs();var url=currentVolume==='internal'?'/api/files/'+queryPath(currentPath):endpoint('/api/storage/list',currentPath,currentVolume);return api(url).then(function(r){return r.json()}).then(function(data){allItems=data.items||[];renderFiles();renderBreadcrumbs();renderStorageMeta();setStatus(allItems.length+' items','success')})}
function renderBreadcrumbs(){var root=$('breadcrumbs');root.textContent='';var home=document.createElement('button');home.textContent=currentVolume==='internal'?'Phone storage':(activeVolume()?.name||'Storage');home.onclick=function(){currentPath='';loadFiles()};root.appendChild(home);var parts=currentPath?currentPath.split('/').filter(Boolean):[];var path='';parts.forEach(function(part,index){var sep=document.createElement('span');sep.textContent='›';root.appendChild(sep);path=path?path+'/'+part:part;var b=document.createElement('button');b.textContent=part;var target=path;b.onclick=function(){currentPath=target;loadFiles()};root.appendChild(b)})}
function renderFiles(){var root=$('fileList');root.textContent='';var search=$('searchInput').value.trim().toLowerCase();var items=allItems.filter(function(x){return !search||x.name.toLowerCase().includes(search)});if(!items.length){var empty=document.createElement('div');empty.className='empty';var strong=document.createElement('strong');strong.textContent=search?'No matching files':'This folder is empty';empty.appendChild(strong);empty.appendChild(document.createTextNode(search?'Try another search.':'Upload files or create a folder to get started.'));root.appendChild(empty);return}
items.forEach(function(item){var row=document.createElement('div');row.className='file-row';var main=document.createElement('div');main.className='file-main';var icon=document.createElement('div');icon.className='file-icon';icon.textContent=item.type==='directory'?'📁':fileIcon(item.name);var name=document.createElement('div');name.className='file-name';var title=document.createElement('strong');title.textContent=item.name;var meta=document.createElement('small');meta.textContent=item.type==='directory'?'Folder':formatSize(item.size);name.appendChild(title);name.appendChild(meta);main.appendChild(icon);main.appendChild(name);if(item.type==='directory'){main.style.cursor='pointer';main.setAttribute('role','button');main.tabIndex=0;main.onclick=function(){openFolder(item.name)};main.onkeydown=function(e){if(e.key==='Enter'||e.key===' '){e.preventDefault();openFolder(item.name)}}}row.appendChild(main);var size=document.createElement('div');size.className='file-size';size.textContent=item.type==='directory'?'—':formatSize(item.size);row.appendChild(size);var date=document.createElement('div');date.className='file-date';date.textContent=formatDate(item.modified);row.appendChild(date);var actions=document.createElement('div');actions.className='file-actions';if(item.type==='directory'){var open=makeButton('Open',function(){openFolder(item.name)});actions.appendChild(open)}else{var preview=makeButton('View',function(){previewFile(item.name)});actions.appendChild(preview);var dl=makeButton('↓',function(){downloadFile(item.name)});dl.title='Download';actions.appendChild(dl)}var more=makeButton('⋯',function(){manageItem(item)});more.title='More actions';actions.appendChild(more);row.appendChild(actions);root.appendChild(row)})}
function makeButton(label,fn){var b=document.createElement('button');b.className='small-btn';b.textContent=label;b.onclick=fn;return b}
function openFolder(name){currentPath=currentPath?currentPath+'/'+name:name;loadFiles()}
function filePath(name){return currentPath?currentPath+'/'+name:name}
function fileUrl(name,inline){var path=filePath(name);return currentVolume==='internal'?'/api/files/'+(inline?'stream':'download')+queryPath(path):endpoint('/api/storage/download',path,currentVolume)}
function downloadFile(name){api(fileUrl(name,false)).then(function(r){return r.blob()}).then(function(blob){var u=URL.createObjectURL(blob),a=document.createElement('a');a.href=u;a.download=name;a.click();setTimeout(function(){URL.revokeObjectURL(u)},30000)}).catch(showError)}
function previewFile(name){var ext=name.split('.').pop().toLowerCase();var mime=({'jpg':'image','jpeg':'image','png':'image','gif':'image','webp':'image','mp4':'video','webm':'video','mkv':'video','mp3':'audio','m4a':'audio','ogg':'audio','wav':'audio','pdf':'pdf'})[ext];if(!mime){setStatus('Preview is not available for this file type. Use Download instead.');return}api(fileUrl(name,true)).then(function(r){return r.blob()}).then(function(blob){if(previewUrl)URL.revokeObjectURL(previewUrl);previewUrl=URL.createObjectURL(blob);$('previewTitle').textContent=name;var body=$('previewBody');body.textContent='';var el;if(mime==='image'){el=document.createElement('img');el.alt=name;el.src=previewUrl}else if(mime==='video'||mime==='audio'){el=document.createElement(mime);el.controls=true;el.src=previewUrl}else{el=document.createElement('iframe');el.title=name;el.src=previewUrl}body.appendChild(el);$('previewModal').classList.add('open')}).catch(showError)}
function closePreview(){$('previewModal').classList.remove('open');$('previewBody').textContent='';if(previewUrl)URL.revokeObjectURL(previewUrl);previewUrl=null}
function manageItem(item){var action=prompt('Enter R to rename or D to delete "'+item.name+'".');if(!action)return;if(action.toLowerCase()==='r'){var newName=prompt('New name',item.name);if(!newName||newName===item.name)return;var body={path:filePath(item.name),new_name:newName};var url;if(currentVolume==='internal')url='/api/files/rename';else{url='/api/storage/rename';body.volume=currentVolume}api(url,{method:currentVolume==='internal'?'PATCH':'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)}).then(loadFiles).catch(showError)}else if(action.toLowerCase()==='d'){if(!confirm('Delete '+item.name+'?'))return;var url=currentVolume==='internal'?'/api/files/item'+queryPath(filePath(item.name)):endpoint('/api/storage/item',filePath(item.name),currentVolume);api(url,{method:'DELETE'}).then(loadFiles).catch(showError)}}
function createFolder(){var name=prompt('New folder name');if(!name)return;var body={path:currentPath,name:name},url='/api/files/mkdir';if(currentVolume!=='internal'){body.volume=currentVolume;url='/api/storage/mkdir'}api(url,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)}).then(loadFiles).catch(showError)}
function uploadFiles(files){var queue=Promise.resolve();Array.from(files||[]).forEach(function(file){queue=queue.then(function(){var form=new FormData();form.append('file',file,file.name);var url=currentVolume==='internal'?'/api/files/upload'+queryPath(currentPath):endpoint('/api/storage/upload',currentPath,currentVolume);return api(url,{method:'POST',body:form})})});queue.then(loadFiles).catch(showError)}
function formatSize(n){if(!n)return '0 B';var units=['B','KB','MB','GB','TB'],i=0;while(n>=1024&&i<units.length-1){n/=1024;i++}return n.toFixed(i?1:0)+' '+units[i]}
function formatDate(value){if(!value)return '—';var d=new Date(value);return isNaN(d.getTime())?'—':d.toLocaleDateString()}
function fileIcon(name){var ext=name.split('.').pop().toLowerCase();if(['jpg','jpeg','png','gif','webp'].includes(ext))return '▧';if(['mp3','m4a','ogg','wav','flac'].includes(ext))return '♫';if(['mp4','mkv','webm','mov'].includes(ext))return '▶';if(ext==='pdf')return 'PDF';return '▤'}
function refresh(){loadVolumes().then(loadFiles).catch(showError)}
$('loginForm').addEventListener('submit',function(e){e.preventDefault();var user=$('username').value,password=$('password').value;var button=$('loginButton');button.disabled=true;$('loginError').textContent='';credential=btoa(unescape(encodeURIComponent(user+':'+password)));password='';api('/api/auth/check').then(showApp).catch(function(err){credential=null;if(err.message==='Unauthorized')$('loginError').textContent='Incorrect username or password.';else $('loginError').textContent=err.message}).finally(function(){button.disabled=false})});
$('logoutButton').onclick=function(){credential=null;currentPath='';currentVolume='internal';showLogin('')};
$('storageSelect').onchange=function(){currentVolume=this.value;currentPath='';renderStorageMeta();loadFiles().catch(showError)};
$('searchInput').oninput=renderFiles;
$('upButton').onclick=function(){if(!currentPath)return;var i=currentPath.lastIndexOf('/');currentPath=i<0?'':currentPath.slice(0,i);loadFiles()};
$('newFolderButton').onclick=createFolder;
$('uploadButton').onclick=function(){$('fileInput').click()};
$('fileInput').onchange=function(){uploadFiles(this.files);this.value=''};

$('refreshButton').onclick=refresh;
$('themeButton').onclick=function(){var light=document.documentElement.dataset.theme!=='light';document.documentElement.dataset.theme=light?'light':'dark';try{localStorage.setItem('pocketlink-web-theme',light?'light':'dark')}catch(e){}};
$('menuButton').onclick=function(){$('sidebar').classList.toggle('open')};
$('closePreview').onclick=closePreview;
$('previewModal').onclick=function(e){if(e.target===$('previewModal'))closePreview()};
document.addEventListener('keydown',function(e){if(e.key==='Escape')closePreview()});
try{var theme=localStorage.getItem('pocketlink-web-theme');if(theme==='light')document.documentElement.dataset.theme='light'}catch(e){}
})();
</script>
</body>
</html>
""".trimIndent()
}
