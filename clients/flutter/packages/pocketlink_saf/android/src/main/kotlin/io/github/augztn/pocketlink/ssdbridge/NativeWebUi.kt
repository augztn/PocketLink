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
            addHeader("Content-Security-Policy", "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; img-src 'self' data: blob: https://*.ytimg.com https://*.googleusercontent.com https://*.ggpht.com; media-src 'self' blob:; frame-src 'self' blob:; base-uri 'none'; frame-ancestors 'none'")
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
:root{color-scheme:dark;--bg:#000;--surface:#15161b;--surface2:#1e1f24;--line:#2d303a;--text:#f3f4fa;--muted:#a3a8b8;--accent:#536dfe;--accent-soft:#1b2144;--ok:#4ade80;--bad:#f87171;--radius:16px;--radius-control:11px;--glass-surface:color-mix(in srgb,var(--surface) 86%,transparent);--glass-border:color-mix(in srgb,var(--line) 82%,transparent);--glass-blur:22px;--shadow-floating:0 18px 54px #0009;--ease-standard:cubic-bezier(.2,.75,.25,1);--duration-fast:140ms;--duration-ui:220ms;--focus-ring:0 0 0 3px color-mix(in srgb,var(--accent) 28%,transparent);font:14px/1.5 system-ui,-apple-system,"Segoe UI",sans-serif}
:root[data-theme="light"]{color-scheme:light;--bg:#f5f6f8;--surface:#fff;--surface2:#f0f1f4;--line:#e1e4e9;--text:#191b20;--muted:#626b7b;--accent:#4f46e5;--accent-soft:#eeedff;--glass-surface:color-mix(in srgb,#fff 88%,transparent);--glass-border:color-mix(in srgb,var(--line) 82%,transparent);--shadow-floating:0 18px 54px #18203322;--ok:#137035;--bad:#c62828}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);min-height:100vh}button,input,select{font:inherit;color:inherit}button{cursor:pointer}button:focus-visible,input:focus-visible,select:focus-visible{outline:2px solid var(--accent);outline-offset:2px}a{color:inherit;text-decoration:none}
.shell{min-height:100vh;display:grid;grid-template-columns:232px minmax(0,1fr)}.shell[hidden]{display:none}.sidebar{position:sticky;top:0;height:100vh;padding:20px 13px;background:var(--surface);border-right:1px solid var(--line);display:flex;flex-direction:column;gap:18px}
.brand{display:flex;align-items:center;gap:10px;padding:3px 8px 14px;font-size:17px;font-weight:700;letter-spacing:-.3px}.logo{width:32px;height:32px;border-radius:11px;background:var(--accent-soft);color:var(--accent);display:grid;place-items:center;font-size:13px;font-weight:800}.brand small{display:block;font-size:11px;font-weight:450;color:var(--muted);letter-spacing:0}
.nav-label{padding:0 10px;color:var(--muted);font-size:10px;font-weight:700;letter-spacing:.1em;text-transform:uppercase}.nav-item{display:flex;align-items:center;gap:11px;padding:10px 12px;border-radius:10px;color:var(--muted);font-weight:550}.nav-item.active{background:var(--accent-soft);color:var(--accent)}.nav-icon{width:20px;text-align:center;font-size:16px}.side-bottom{margin-top:auto;border-top:1px solid var(--line);padding:14px 8px 2px;color:var(--muted);font-size:12px}.side-bottom strong{color:var(--text);font-weight:600}
.main{min-width:0}.topbar{height:64px;padding:0 clamp(16px,3vw,36px);display:flex;align-items:center;justify-content:space-between;border-bottom:1px solid var(--line);background:var(--surface);gap:12px}.top-left,.top-actions{display:flex;align-items:center;gap:10px;min-width:0}.top-title{font-weight:650;font-size:15px}.connection{display:flex;align-items:center;gap:7px;color:var(--muted);font-size:12px}.dot{width:7px;height:7px;border-radius:50%;background:var(--ok)}
.icon-btn,.btn{border:1px solid var(--line);background:var(--surface);border-radius:9px;min-height:36px;padding:0 12px;display:inline-flex;align-items:center;justify-content:center;gap:7px;font-size:13px;font-weight:550}.icon-btn{width:38px;padding:0}.btn.primary{background:var(--accent);border-color:var(--accent);color:#101114}.btn.quiet{background:transparent}.btn.danger{color:var(--bad)}.btn:disabled{opacity:.5;cursor:not-allowed}
.content{max-width:1200px;margin:0 auto;padding:30px clamp(16px,3vw,38px) 50px}.page-heading{display:flex;align-items:flex-end;justify-content:space-between;gap:16px;flex-wrap:wrap;margin-bottom:22px}.page-heading h1{font-size:25px;line-height:1.2;margin:0 0 5px;letter-spacing:-.5px}.page-heading p{margin:0;color:var(--muted);font-size:13px}
.storage-row{display:grid;grid-template-columns:minmax(210px,1fr) minmax(180px,2fr) auto;gap:12px;align-items:center;margin-bottom:16px}.storage-select{min-height:42px;border:1px solid var(--line);background:var(--surface);border-radius:11px;padding:0 12px;width:100%}.storage-meta{display:flex;align-items:center;gap:10px;min-width:0;color:var(--muted);font-size:12px}.storage-meta strong{color:var(--text);font-weight:600}.capacity{height:5px;background:var(--line);border-radius:9px;overflow:hidden;flex:1;max-width:170px}.capacity span{display:block;height:100%;background:var(--accent);width:0}
.card{background:var(--surface);border:1px solid var(--line);border-radius:var(--radius);min-width:0}.file-toolbar{padding:13px 15px;display:flex;align-items:center;gap:10px;flex-wrap:wrap;border-bottom:1px solid var(--line)}.search{min-width:150px;flex:1;max-width:360px;min-height:36px;border:1px solid var(--line);border-radius:9px;background:var(--bg);padding:0 12px}.crumbs{display:flex;align-items:center;gap:7px;flex-wrap:wrap;color:var(--muted);font-size:12px;padding:13px 16px;border-bottom:1px solid var(--line)}.crumbs button{border:0;background:none;color:var(--accent);padding:0}.crumbs span:last-child{color:var(--text);font-weight:600}
.file-head,.file-row{display:grid;grid-template-columns:minmax(0,1fr) 120px 160px 92px;align-items:center;gap:12px;padding:11px 16px}.file-head{font-size:11px;color:var(--muted);font-weight:650;border-bottom:1px solid var(--line)}.file-row{min-height:62px;border-bottom:1px solid var(--line)}.file-row:last-child{border-bottom:0}.file-main{display:flex;align-items:center;gap:12px;min-width:0}.file-icon{width:38px;height:38px;border-radius:10px;background:var(--surface2);display:grid;place-items:center;flex:none;font-size:17px}.file-name{min-width:0}.file-name strong{display:block;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-size:13px;font-weight:600}.file-name small{display:block;color:var(--muted);font-size:11px;margin-top:2px}.file-size,.file-date{color:var(--muted);font-size:12px}.file-actions{display:flex;justify-content:flex-end;gap:5px}.small-btn{border:1px solid var(--line);background:var(--surface2);border-radius:8px;padding:6px 9px;font-size:11px}.empty{padding:54px 18px;text-align:center;color:var(--muted)}.empty strong{display:block;color:var(--text);font-size:14px;margin-bottom:4px}
.status{font-size:12px;color:var(--muted);min-height:20px;margin:12px 2px}.status.error{color:var(--bad)}.status.success{color:var(--ok)}
.login-wrap{min-height:calc(100vh - 64px);display:grid;place-items:center;padding:24px}.login-card{width:min(420px,100%);padding:28px}.login-card h1{margin:0 0 8px;font-size:24px}.login-card p{color:var(--muted);font-size:13px;margin:0 0 22px}.field{display:block;margin:14px 0 6px;color:var(--muted);font-size:12px}.field-input{width:100%;min-height:42px;border:1px solid var(--line);border-radius:10px;background:var(--bg);padding:0 12px}.password-field{position:relative}.password-field .field-input{padding-right:52px}.password-toggle{position:absolute;right:5px;top:50%;transform:translateY(-50%);width:38px;height:34px;display:grid;place-items:center;border:0;border-radius:8px;background:transparent;color:var(--muted)}.password-toggle:hover{background:var(--surface2);color:var(--text)}.password-toggle svg{width:19px;height:19px;fill:none;stroke:currentColor;stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round}.password-toggle:focus-visible{outline:2px solid var(--accent);outline-offset:1px}.login-card .btn{width:100%;margin-top:20px;min-height:42px}.login-note{font-size:11px;color:var(--muted);margin-top:18px}.legal-notice{margin:18px 0 0;padding-top:14px;border-top:1px solid var(--line);font-size:11px;line-height:1.6;color:var(--muted)}.legal-notice a{color:var(--accent);text-decoration:underline}
.modal-backdrop{position:fixed;inset:0;background:#0009;z-index:60;display:none;align-items:center;justify-content:center;padding:20px}.modal-backdrop.open{display:flex}.preview{width:min(900px,100%);max-height:90vh;background:var(--surface);border:1px solid var(--line);border-radius:16px;overflow:hidden;display:flex;flex-direction:column}.preview-head{padding:12px 16px;display:flex;justify-content:space-between;align-items:center;border-bottom:1px solid var(--line)}.preview-body{padding:16px;overflow:auto;display:grid;place-items:center;min-height:200px}.preview-body img,.preview-body video{max-width:100%;max-height:72vh}.preview-body iframe{width:100%;height:72vh;border:0}
.mobile-menu{display:none}
@media(max-width:850px){.shell{display:block}.sidebar{position:fixed;z-index:50;left:0;top:0;bottom:0;width:min(290px,85vw);transform:translateX(-105%);transition:transform .2s;box-shadow:0 12px 40px #0007}.sidebar.open{transform:translateX(0)}.mobile-menu{display:inline-flex}.storage-row{grid-template-columns:1fr auto}.storage-meta{grid-column:1/-1}.content{padding-top:22px}}
@media(max-width:600px){.file-head{display:none}.file-row{grid-template-columns:minmax(0,1fr) auto;gap:8px;padding:11px 12px}.file-size{display:none}.file-date{display:none}.file-actions{grid-column:2;grid-row:1}.file-main{grid-column:1;grid-row:1}.page-heading h1{font-size:22px}.topbar{height:58px}.content{padding-left:12px;padding-right:12px}.file-toolbar{padding:10px}.login-card{padding:22px}.storage-row{grid-template-columns:1fr}.storage-meta{grid-column:auto}}

.nav-group{display:grid;gap:3px}.nav-item{width:100%;border:0;background:transparent;text-align:left;font:inherit}.nav-item:hover{background:var(--surface2);color:var(--text)}.nav-item.active{background:var(--accent-soft);color:var(--accent)}
.workspace-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(190px,1fr));gap:13px;margin:18px 0}
/* Overview dashboard: real host telemetry, compact storage health and direct navigation. */
.dashboard-hero{position:relative;overflow:hidden;padding:clamp(20px,3vw,30px);border:1px solid var(--glass-border);border-radius:20px;background:radial-gradient(ellipse at 92% 8%,color-mix(in srgb,var(--accent) 20%,transparent),transparent 48%),var(--glass-surface);backdrop-filter:blur(var(--glass-blur));box-shadow:var(--shadow-floating)}
.dashboard-hero:after{content:"";position:absolute;width:220px;height:220px;right:-100px;top:-130px;border:1px solid color-mix(in srgb,var(--accent) 24%,transparent);border-radius:50%;pointer-events:none}
.dashboard-eyebrow{color:var(--accent);font-size:10px;font-weight:750;letter-spacing:.13em;text-transform:uppercase}.dashboard-hero h2{font-size:clamp(20px,3vw,27px);letter-spacing:-.6px;margin:8px 0 5px}.dashboard-hero p{max-width:620px;color:var(--muted);font-size:13px;margin:0}.dashboard-hero-actions{display:flex;gap:8px;flex-wrap:wrap;margin-top:18px}
.dashboard-metrics{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:12px;margin:14px 0}.dashboard-metrics .metric-card{background:var(--glass-surface);border-color:var(--glass-border);backdrop-filter:blur(var(--glass-blur));min-width:0}.dashboard-metrics .metric-card strong{font-size:clamp(17px,2vw,22px);overflow-wrap:anywhere}.dashboard-layout{display:grid;grid-template-columns:minmax(0,1.25fr) minmax(260px,.75fr);gap:13px;margin:14px 0}.dashboard-panel{padding:17px;background:var(--glass-surface);border-color:var(--glass-border);backdrop-filter:blur(var(--glass-blur));min-width:0}.dashboard-panel-head{display:flex;align-items:center;justify-content:space-between;gap:10px;margin-bottom:12px}.dashboard-panel-head h2{font-size:14px;margin:0}.dashboard-panel-head small{color:var(--muted);font-size:11px}.dashboard-storage-list{display:grid;gap:13px}.dashboard-storage-item{min-width:0}.dashboard-storage-top{display:flex;align-items:center;justify-content:space-between;gap:12px;font-size:12px}.dashboard-storage-top strong{overflow-wrap:anywhere}.dashboard-storage-top span{color:var(--muted);white-space:nowrap}.dashboard-storage-meta{display:flex;justify-content:space-between;gap:8px;color:var(--muted);font-size:10px;margin-top:5px}.dashboard-bar{height:6px;margin-top:7px;background:var(--line);border-radius:20px;overflow:hidden}.dashboard-bar span{display:block;height:100%;background:var(--accent);border-radius:inherit;transition:width var(--duration-ui) var(--ease-standard)}.dashboard-bar.unknown span{width:0!important}.dashboard-quick-grid{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:8px}.dashboard-quick{min-height:58px;display:flex;align-items:center;justify-content:space-between;gap:8px;padding:10px 11px;border:1px solid var(--line);border-radius:11px;background:var(--surface2);text-align:left;font-size:12px;font-weight:600}.dashboard-quick:after{content:"↗";color:var(--muted)}.dashboard-quick:hover{border-color:var(--accent);color:var(--accent)}.dashboard-status-list{display:grid;gap:0}.dashboard-status-row{display:flex;align-items:center;justify-content:space-between;gap:12px;padding:9px 0;border-bottom:1px solid var(--line);font-size:12px}.dashboard-status-row:last-child{border:0}.dashboard-status-row span{color:var(--muted)}.dashboard-state{display:inline-flex;align-items:center;gap:6px;color:var(--ok);font-size:11px;font-weight:650}.dashboard-state:before{content:"";width:6px;height:6px;border-radius:50%;background:currentColor}.dashboard-state.neutral{color:var(--muted)}.dashboard-note{color:var(--muted);font-size:11px;line-height:1.55;margin:12px 0 0}
@media(max-width:850px){.dashboard-metrics{grid-template-columns:repeat(2,minmax(0,1fr))}.dashboard-layout{grid-template-columns:1fr}}
@media(max-width:420px){.dashboard-hero{padding:18px}.dashboard-quick-grid{grid-template-columns:1fr 1fr}.dashboard-panel{padding:14px}}
.ai-manager{margin:14px 0;padding:17px;background:var(--glass-surface);border:1px solid var(--glass-border);backdrop-filter:blur(var(--glass-blur))}
.ai-manager-head{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap}.ai-manager-head h2{font-size:15px;margin:0}.ai-manager-actions,.ai-model-actions{display:flex;gap:7px;flex-wrap:wrap}
.ai-runtime-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(130px,1fr));gap:9px;margin:12px 0}.ai-runtime-stat{padding:10px;border:1px solid var(--line);border-radius:11px;background:var(--surface2)}.ai-runtime-stat small{display:block;color:var(--muted);font-size:10px}.ai-runtime-stat strong{display:block;margin-top:3px;font-size:12px;overflow-wrap:anywhere}
.ai-manager-form{display:flex;gap:8px;flex-wrap:wrap;margin:12px 0}.ai-manager-form input,.ai-manager-form select{min-width:0;flex:1;min-height:38px;padding:0 10px;border:1px solid var(--line);border-radius:9px;background:var(--surface)}
.ai-model-list{display:grid;gap:9px;margin-top:12px}.ai-model-card{padding:12px;border:1px solid var(--line);border-radius:12px;background:var(--surface2)}.ai-model-card strong{overflow-wrap:anywhere}.ai-model-meta{font-size:11px;color:var(--muted);margin:4px 0 9px}.ai-manager-status{min-height:18px;margin:8px 0;color:var(--muted);font-size:11px}.ai-manager-status.error{color:var(--bad)}
@media(max-width:600px){.ai-manager{padding:13px}.ai-manager-form{display:grid;grid-template-columns:1fr}.ai-manager-form input,.ai-manager-form select{width:100%}}
.metric-card{padding:17px}.metric-card small{display:block;color:var(--muted);font-size:11px}.metric-card strong{display:block;font-size:23px;letter-spacing:-.4px;margin:5px 0}.metric-card span{font-size:11px;color:var(--muted)}.section-title{font-size:15px;font-weight:650;margin:22px 0 10px}.feature-toolbar{display:flex;gap:9px;align-items:center;flex-wrap:wrap;margin:14px 0}.feature-toolbar input{min-height:38px;border:1px solid var(--line);border-radius:9px;background:var(--surface);padding:0 11px;min-width:180px;flex:1}.media-grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(170px,1fr));gap:13px}.media-card{overflow:hidden}.media-thumb{width:100%;aspect-ratio:4/3;object-fit:cover;background:var(--surface2);display:block}.media-thumb-fallback{display:grid;place-items:center;color:var(--muted);font-size:24px;border:1px dashed var(--line);object-fit:initial}.media-card-body{padding:12px}.media-card-body strong{display:block;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font-size:12px}.media-card-body small{display:block;color:var(--muted);font-size:11px;margin:4px 0 9px}.media-card audio,.media-card video{width:100%;margin-top:8px}.job-list{display:grid;gap:10px}.job-card{padding:14px}.job-head{display:flex;justify-content:space-between;gap:10px;align-items:flex-start}.job-head strong{font-size:13px;overflow-wrap:anywhere}.job-meta{color:var(--muted);font-size:11px;margin:5px 0}.job-actions{display:flex;gap:6px;flex-wrap:wrap;margin-top:10px}.progress-track{height:6px;background:var(--line);border-radius:8px;overflow:hidden}.progress-track span{display:block;height:100%;background:var(--accent)}.host-panel{padding:16px}.host-panel h2{font-size:15px;margin:0 0 12px}.kv{display:flex;justify-content:space-between;gap:14px;padding:8px 0;border-bottom:1px solid var(--line);font-size:12px}.kv:last-child{border:0}.kv span{color:var(--muted)}.muted-copy{color:var(--muted);font-size:12px}.pill{display:inline-flex;align-items:center;border:1px solid var(--line);border-radius:20px;padding:3px 8px;font-size:10px;color:var(--muted)}.empty-inline{padding:34px 16px;text-align:center;color:var(--muted);background:var(--surface);border:1px dashed var(--line);border-radius:12px}.content[aria-busy="true"]{cursor:progress}
@media(max-width:600px){.workspace-grid{grid-template-columns:repeat(2,minmax(0,1fr));gap:9px}.metric-card{padding:13px}.metric-card strong{font-size:19px}.media-grid{grid-template-columns:repeat(2,minmax(0,1fr))}}

.explore-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(190px,1fr));gap:13px;margin:18px 0}
.explore-card{min-height:142px;padding:17px;text-align:left;display:flex;flex-direction:column;justify-content:space-between;gap:16px;background:var(--surface);border:1px solid var(--line);border-radius:15px}
.explore-card:hover{border-color:var(--accent);background:var(--surface2)}
.explore-card .explore-icon{width:42px;height:42px;border-radius:13px;display:grid;place-items:center;background:var(--accent-soft);color:var(--accent);font-size:21px}
.explore-card strong{display:block;font-size:14px}.explore-card small{display:block;color:var(--muted);font-size:11px;margin-top:3px}
.discover-shelf{margin:24px 0}.discover-shelf-head{display:flex;align-items:center;justify-content:space-between;gap:12px;margin-bottom:12px}.discover-shelf-head .section-title{margin:0}.discover-play-all{flex:none;min-height:32px;padding:0 11px;border:1px solid var(--line);border-radius:18px;background:var(--surface2);color:var(--text);font-size:11px;font-weight:650}.discover-play-all:hover{border-color:var(--accent);color:var(--accent)}
.discover-shelf .media-grid{display:flex;gap:13px;overflow-x:auto;overscroll-behavior-inline:contain;scroll-snap-type:x mandatory;padding:2px 2px 12px;scrollbar-width:thin;scrollbar-color:var(--line) transparent}.discover-track-card{flex:0 0 clamp(158px,19vw,205px);overflow:hidden;scroll-snap-align:start;transition:transform .18s,border-color .18s}.discover-track-card:hover{transform:translateY(-2px);border-color:var(--accent)}.discover-track-art{width:100%;aspect-ratio:1/1;object-fit:cover;display:block;background:var(--surface2)}
.discover-artwork{position:relative;display:grid;place-items:center;aspect-ratio:1/1;overflow:hidden;background:radial-gradient(circle at 78% 18%,color-mix(in srgb,var(--accent) 34%,transparent),transparent 48%),linear-gradient(145deg,var(--surface2),var(--surface));isolation:isolate}
.discover-artwork:before{content:"";position:absolute;inset:0;background:linear-gradient(105deg,transparent 30%,color-mix(in srgb,var(--text) 7%,transparent) 48%,transparent 66%);transform:translateX(-100%);animation:artwork-shimmer 1.5s ease-in-out infinite;z-index:1;pointer-events:none}
.discover-artwork.is-loaded:before,.discover-artwork.is-fallback:before{display:none}
.discover-artwork-fallback{position:absolute;inset:0;display:grid;place-items:center;color:color-mix(in srgb,var(--accent) 78%,var(--text));font-size:clamp(30px,5vw,48px);font-weight:700;opacity:.85}
.discover-artwork .discover-track-art{position:absolute;inset:0;width:100%;height:100%;object-fit:cover;z-index:2}
.discover-artwork.is-loaded .discover-artwork-fallback{opacity:0}
@keyframes artwork-shimmer{to{transform:translateX(100%)}}
.discover-track-card .media-card-body{padding:11px}.discover-track-card .media-card-body strong{white-space:normal;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden;min-height:2.8em}
/* Discover and player refinement: stronger hierarchy, tactile surfaces, and responsive controls. */
.discover-shelf{padding:2px 0}
.discover-shelf-head{padding-inline:2px}
.discover-shelf-head .section-title{font-size:clamp(16px,2vw,19px);letter-spacing:-.25px}
.discover-shelf .media-grid{scroll-padding-inline:2px;scroll-behavior:smooth}.discover-shelf .media-grid:focus-visible{outline:2px solid var(--accent);outline-offset:3px;border-radius:12px}
.discover-track-card{background:var(--glass-surface);border-color:var(--glass-border);border-radius:15px;box-shadow:0 5px 18px #0002}
.discover-track-card .discover-artwork{border-bottom:1px solid var(--glass-border)}
.discover-artwork:after{content:"";position:absolute;inset:48% 0 0;background:linear-gradient(transparent,#0003);z-index:2;pointer-events:none;opacity:.55;transition:opacity 180ms var(--ease-standard)}
.discover-track-card:hover .discover-artwork:after{opacity:.9}
.discover-track-card .media-card-body{display:grid;gap:7px;padding:12px}
.discover-track-card .media-card-body small{min-height:1.4em;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.discover-track-card .media-card-body .btn{width:100%;min-height:36px}
.discover-track-card:focus-within{outline:2px solid var(--accent);outline-offset:3px}
#discoverSearchInput{min-width:min(100%,260px);flex:1;max-width:480px}
#discoverContent{min-width:0}
#discoverStatus{margin:8px 2px}
#discoverLoadMore{margin:10px 2px}
.media-card{transition:transform 180ms var(--ease-standard),border-color 180ms var(--ease-standard),box-shadow 180ms var(--ease-standard)}
.media-card:focus-within{border-color:var(--accent);box-shadow:var(--focus-ring)}
.player-dock{background:var(--glass-surface);border-color:var(--glass-border);border-radius:20px;box-shadow:var(--shadow-floating);backdrop-filter:blur(var(--glass-blur));-webkit-backdrop-filter:blur(var(--glass-blur))}
.player-main{border-radius:12px;min-height:46px}
.player-main:focus-visible{outline:2px solid var(--accent);outline-offset:4px}
.player-art{border-radius:11px;box-shadow:0 3px 12px #0004}
.player-controls .icon-btn{border-radius:50%;background:color-mix(in srgb,var(--surface2) 78%,transparent)}
.player-controls .icon-btn:hover{border-color:var(--accent);color:var(--accent)}
.player-progress{height:3px}
.now-playing-overlay{background:radial-gradient(ellipse at 50% 12%,color-mix(in srgb,var(--accent) 13%,transparent),transparent 48%),var(--bg)}
.now-playing-art{border:1px solid var(--glass-border);box-shadow:0 22px 70px #0009,0 0 0 8px color-mix(in srgb,var(--surface) 70%,transparent)}
.now-playing-controls .primary-play{box-shadow:0 8px 24px color-mix(in srgb,var(--accent) 28%,transparent);transition:transform 160ms var(--ease-standard),box-shadow 160ms var(--ease-standard)}
.now-playing-controls .primary-play:hover{transform:scale(1.045);box-shadow:0 12px 30px color-mix(in srgb,var(--accent) 36%,transparent)}
.player-queue .job-card{background:var(--glass-surface);border-color:var(--glass-border);transition:border-color 150ms var(--ease-standard),background 150ms var(--ease-standard)}
.player-queue .job-card.is-current{border-color:var(--accent);background:var(--accent-soft)}
.player-lyrics{padding:16px;border:1px solid var(--glass-border);border-radius:16px;background:var(--glass-surface)}
@media(max-width:600px){
 .discover-shelf-head{align-items:center}
 .discover-track-card{flex-basis:min(43vw,168px)}
 .discover-track-card .media-card-body{padding:10px}
 .discover-track-card .media-card-body .btn{min-height:40px}
 #discoverSearchInput{flex-basis:100%;max-width:none}
 .now-playing-art{width:min(76vw,320px);border-radius:18px}
 .now-playing-controls{gap:11px}
}
@media(prefers-reduced-motion:reduce){
 .discover-artwork:after,.media-card,.player-controls .icon-btn,.now-playing-controls .primary-play,.player-queue .job-card{transition:none}
 .now-playing-controls .primary-play:hover{transform:none}
}
@media(max-width:600px){.discover-shelf .media-grid{gap:10px}.discover-track-card{flex-basis:154px}}
.player-dock{position:fixed;z-index:45;left:250px;right:18px;bottom:14px;display:flex;align-items:center;gap:14px;padding:10px 13px;background:var(--surface);border:1px solid var(--line);border-radius:16px;box-shadow:0 12px 38px #0007;backdrop-filter:blur(18px)}
.player-dock[hidden]{display:none}.player-main{display:flex;align-items:center;gap:11px;min-width:0;flex:1;border:0;background:transparent;text-align:left;padding:0}
.player-art{width:46px;height:46px;flex:none;object-fit:cover;border-radius:9px;background:var(--surface2)}.player-info{min-width:0}.player-info strong{display:block;font-size:12px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}.player-info small{display:block;color:var(--muted);font-size:11px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.player-controls{display:flex;align-items:center;gap:7px}.player-controls .icon-btn{min-width:34px;width:34px;height:34px;padding:0}
.player-progress{position:absolute;left:0;right:0;bottom:0;height:3px;background:transparent;overflow:hidden;border-radius:0 0 16px 16px}.player-progress span{display:block;width:0;height:100%;background:var(--accent)}
#globalAudio{display:none}
.now-playing-overlay{position:fixed;z-index:75;inset:0;background:var(--bg);overflow:auto;padding:20px clamp(16px,4vw,52px) 42px}
.now-playing-overlay[hidden]{display:none}.now-playing-top{display:flex;align-items:center;justify-content:space-between;gap:12px;max-width:920px;margin:0 auto 22px}
.now-playing-main{max-width:620px;margin:0 auto;text-align:center}.now-playing-art{width:min(58vw,340px);aspect-ratio:1;object-fit:cover;border-radius:22px;background:var(--surface2);box-shadow:0 18px 50px #0007}
.now-playing-main h1{font-size:clamp(21px,4vw,30px);margin:22px 0 4px}.now-playing-main>p{color:var(--muted);margin:0 0 22px}
.now-playing-seek{width:100%;accent-color:var(--accent);margin:10px 0}.now-playing-times{display:flex;justify-content:space-between;color:var(--muted);font-size:11px}
.now-playing-controls{display:flex;align-items:center;justify-content:center;gap:16px;margin:18px 0}.now-playing-controls .icon-btn{width:46px;height:46px}.now-playing-controls .primary-play{width:58px;height:58px;border-radius:50%;background:var(--accent);color:#101114;border:0;font-size:20px}
.player-queue{max-width:620px;margin:28px auto 0}.player-queue .job-card{display:flex;align-items:center;justify-content:space-between;gap:12px}.player-queue button{border:0;background:transparent;text-align:left;min-width:0;flex:1}
.player-lyrics{max-width:620px;margin:24px auto 0;text-align:center;display:grid;gap:8px}
.player-lyrics[hidden]{display:none}.lyric-line{margin:0;color:var(--muted);font-size:15px;line-height:1.55;transition:color .18s,transform .18s}
.lyric-line.active{color:var(--text);font-weight:700;transform:scale(1.025)}

.video-player-body{padding:0!important;background:#000}.video-player-body video{display:block;width:100%;max-height:75vh;background:#000}
.video-player-head{display:flex;align-items:center;gap:10px}.video-player-head select{max-width:115px;min-height:34px;border:1px solid var(--line);background:var(--surface2);border-radius:8px;padding:0 8px}
.local-ai-messages{max-height:58vh;overflow:auto;padding:2px;display:grid;gap:10px}
.web-settings-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(240px,1fr));gap:14px;margin:18px 0}
.web-setting{padding:16px;display:grid;gap:10px}.web-setting label{font-weight:650}.web-setting small{color:var(--muted)}
.web-setting select,.web-setting input[type=range]{width:100%;min-height:38px;background:var(--bg);border:1px solid var(--line);border-radius:9px;padding:0 10px}
.web-setting input[type=checkbox]{width:18px;height:18px;accent-color:var(--accent)}
.web-setting .settings-select{min-height:40px;background:var(--bg);border:1px solid var(--line);border-radius:9px;padding:0 10px;color:var(--text)}

body.has-player .content{padding-bottom:125px}
@media(max-width:850px){.player-dock{left:12px;right:12px;bottom:12px}}
@media(max-width:600px){.player-dock{gap:8px;padding:8px 9px}.player-art{width:40px;height:40px}.player-controls{gap:3px}.player-controls .icon-btn{width:40px;min-width:40px;height:40px}.player-controls #playerOpenNow{display:none}.explore-grid{grid-template-columns:repeat(2,minmax(0,1fr));gap:9px}.explore-card{min-height:128px;padding:13px}.now-playing-overlay{padding:14px 14px 32px}.now-playing-art{width:min(72vw,320px)}}

/* PocketLink Web UI polish — shared motion, surfaces and responsive navigation. */
:root{--ease-standard:cubic-bezier(.2,.75,.25,1);--duration-fast:140ms;--duration-ui:220ms;--focus-ring:0 0 0 3px color-mix(in srgb,var(--accent) 28%,transparent)}
body{background:radial-gradient(ellipse at 78% -18%,color-mix(in srgb,var(--accent) 9%,transparent),transparent 42%),var(--bg)}
.sidebar{background:color-mix(in srgb,var(--surface) 94%,transparent);backdrop-filter:blur(20px)}
.nav-item{position:relative;min-height:42px;transition:background var(--duration-fast) var(--ease-standard),color var(--duration-fast) var(--ease-standard),transform var(--duration-fast) var(--ease-standard)}
.nav-item.active:before{content:"";position:absolute;left:0;top:9px;bottom:9px;width:3px;border-radius:0 4px 4px 0;background:var(--accent)}
.nav-item:hover{transform:translateX(2px)}
.topbar{position:sticky;top:0;z-index:30;background:color-mix(in srgb,var(--surface) 88%,transparent);backdrop-filter:blur(18px)}
.card,.explore-card,.metric-card,.host-panel{transition:border-color var(--duration-ui) var(--ease-standard),background var(--duration-ui) var(--ease-standard),box-shadow var(--duration-ui) var(--ease-standard),transform var(--duration-ui) var(--ease-standard)}
.metric-card{position:relative;overflow:hidden}
.metric-card:after{content:"";position:absolute;inset:auto -22px -34px auto;width:94px;height:94px;border-radius:50%;background:color-mix(in srgb,var(--accent) 8%,transparent);pointer-events:none}
.explore-card{position:relative;overflow:hidden;min-height:154px}
.explore-card:after{content:"";position:absolute;right:-32px;bottom:-42px;width:110px;height:110px;border-radius:50%;background:color-mix(in srgb,var(--accent) 7%,transparent);pointer-events:none;transition:transform var(--duration-ui) var(--ease-standard)}
.explore-card:hover{transform:translateY(-3px);box-shadow:0 12px 28px #0002}
.explore-card:hover:after{transform:scale(1.25)}
.btn,.icon-btn,.small-btn{transition:background var(--duration-fast) var(--ease-standard),border-color var(--duration-fast) var(--ease-standard),color var(--duration-fast) var(--ease-standard),transform var(--duration-fast) var(--ease-standard)}
.btn:active,.icon-btn:active,.small-btn:active{transform:scale(.97)}
button:focus-visible,input:focus-visible,select:focus-visible{outline:2px solid var(--accent);outline-offset:3px;box-shadow:var(--focus-ring)}
.view-enter:not([hidden]){animation:view-enter var(--duration-ui) var(--ease-standard) both}
.view-enter .dashboard-hero,.view-enter .dashboard-metrics>.metric-card,.view-enter .dashboard-layout>.card,.view-enter .explore-grid>.explore-card,.view-enter .media-grid>.media-card{animation:surface-enter 320ms var(--ease-standard) both}
.view-enter .dashboard-metrics>.metric-card:nth-child(2),.view-enter .dashboard-layout>.card:nth-child(2),.view-enter .explore-grid>.explore-card:nth-child(2),.view-enter .media-grid>.media-card:nth-child(2){animation-delay:35ms}
.view-enter .dashboard-metrics>.metric-card:nth-child(3),.view-enter .explore-grid>.explore-card:nth-child(3),.view-enter .media-grid>.media-card:nth-child(3){animation-delay:70ms}
.view-enter .dashboard-metrics>.metric-card:nth-child(4),.view-enter .explore-grid>.explore-card:nth-child(4),.view-enter .media-grid>.media-card:nth-child(4){animation-delay:105ms}
@keyframes view-enter{from{opacity:0;transform:translateY(7px)}to{opacity:1;transform:translateY(0)}}
@keyframes surface-enter{from{opacity:0;transform:translateY(9px)}to{opacity:1;transform:translateY(0)}}
.modal-backdrop.open .preview{animation:modal-enter 180ms var(--ease-standard) both}
@keyframes modal-enter{from{opacity:0;transform:translateY(8px) scale(.985)}to{opacity:1;transform:translateY(0) scale(1)}}
.now-playing-overlay:not([hidden]){animation:overlay-enter 240ms var(--ease-standard) both}
@keyframes overlay-enter{from{opacity:0}to{opacity:1}}
.player-dock:not([hidden]){animation:dock-enter 260ms var(--ease-standard) both}
@keyframes dock-enter{from{opacity:0;transform:translateY(12px)}to{opacity:1;transform:translateY(0)}}
.sidebar-scrim.open{animation:scrim-enter 180ms ease-out both}
@keyframes scrim-enter{from{opacity:0}to{opacity:1}}
.sidebar-scrim{display:none}
@media(max-width:850px){
 .sidebar{z-index:51;transition:transform var(--duration-ui) var(--ease-standard);box-shadow:0 18px 52px #0008}
 .sidebar-scrim.open{display:block;position:fixed;inset:0;z-index:50;background:#0008;backdrop-filter:blur(2px)}
 .sidebar.open{transform:translateX(0)}
 .nav-item{min-height:46px}
}
@media(max-width:600px){.explore-card{min-height:136px}.metric-card:after{width:72px;height:72px}}
@media(prefers-reduced-motion:reduce){
 *,*::before,*::after{scroll-behavior:auto!important;animation-duration:.01ms!important;animation-iteration-count:1!important;transition-duration:.01ms!important}
 .view-enter:not([hidden]),.view-enter .dashboard-hero,.view-enter .dashboard-metrics>.metric-card,.view-enter .dashboard-layout>.card,.view-enter .explore-grid>.explore-card,.view-enter .media-grid>.media-card,.modal-backdrop.open .preview,.now-playing-overlay:not([hidden]),.player-dock:not([hidden]),.sidebar-scrim.open{animation:none}
}

/* Phase 2 — media, documents and file browsing surfaces. */
.media-grid{gap:15px;align-items:stretch}
.media-card{display:flex;flex-direction:column;min-width:0;border-radius:14px;background:linear-gradient(155deg,var(--surface2),var(--surface));box-shadow:0 5px 18px #0000000a}
.media-thumb{aspect-ratio:1/1;background:var(--surface2)}
.media-card-body{display:flex;flex:1;flex-direction:column;gap:2px;padding:13px}
.media-card-body strong{font-size:13px;line-height:1.45}
.media-card-body small{line-height:1.45;min-height:1.45em}
.media-card .feature-toolbar{gap:6px;margin:10px 0 0}
.media-card .feature-toolbar .btn{min-height:36px;padding:7px 9px;flex:1}
.media-card:hover{border-color:color-mix(in srgb,var(--accent) 48%,var(--line));box-shadow:0 10px 26px #00000020}
.media-thumb.preview-full{aspect-ratio:auto;max-height:68vh;object-fit:contain;background:#08090c}
.document-results,.search-results{display:grid;gap:10px;margin-top:14px}
.document-results .job-card,.search-results .job-card{padding:15px 16px;border-radius:13px}
.document-results .job-head,.search-results .job-head{align-items:center}
.document-results .job-head strong,.search-results .job-head strong{font-size:13px;line-height:1.45}
.document-results .job-meta,.search-results .job-meta{overflow-wrap:anywhere;line-height:1.5}
.document-results .job-actions .btn,.search-results .job-actions .btn{min-height:38px}
.file-row{transition:background var(--duration-fast) var(--ease-standard),border-color var(--duration-fast) var(--ease-standard)}
.file-row:hover,.file-row:focus-within{background:color-mix(in srgb,var(--accent) 5%,var(--surface))}
.file-main[role=button]:focus-visible{outline:2px solid var(--accent);outline-offset:3px;border-radius:9px}
.file-icon{border:1px solid color-mix(in srgb,var(--line) 75%,transparent)}
.file-name strong{line-height:1.45}
.file-actions .small-btn{min-width:36px;min-height:36px}
.empty-inline{line-height:1.55}
@media(hover:hover){
 .media-card:hover{transform:translateY(-2px)}
 .file-row:hover .file-icon{border-color:color-mix(in srgb,var(--accent) 38%,var(--line))}
}
@media(max-width:600px){
 .media-grid{gap:10px}
 .media-card-body{padding:10px}
 .media-card .feature-toolbar{gap:5px}
 .media-card .feature-toolbar .btn{padding:7px 6px;font-size:11px}
 .document-results .job-card,.search-results .job-card{padding:13px}
 .file-row{min-height:64px}
 .file-actions .small-btn{min-width:38px;min-height:38px}
}
@media(prefers-reduced-motion:reduce){
 .media-card,.file-row{transition:none}
}

/* Phase 3 — persistent player and Now Playing interaction polish. */
.player-dock{transition:background var(--duration-ui) var(--ease-standard),border-color var(--duration-ui) var(--ease-standard),box-shadow var(--duration-ui) var(--ease-standard)}
.player-main{border-radius:11px;min-height:48px;transition:background var(--duration-fast) var(--ease-standard)}
.player-main:hover{background:color-mix(in srgb,var(--accent) 6%,transparent)}
.player-art,.now-playing-art{transition:opacity var(--duration-ui) var(--ease-standard),transform var(--duration-ui) var(--ease-standard),border-radius var(--duration-ui) var(--ease-standard)}
.now-playing-main{padding-bottom:4px}
.now-playing-art{width:min(58vw,360px);border:1px solid color-mix(in srgb,var(--line) 70%,transparent)}
.now-playing-controls .icon-btn,.now-playing-controls .primary-play{transition:transform var(--duration-fast) var(--ease-standard),background var(--duration-fast) var(--ease-standard),border-color var(--duration-fast) var(--ease-standard)}
.now-playing-controls .icon-btn:hover,.now-playing-controls .primary-play:hover{transform:translateY(-2px)}
.player-queue{display:grid;gap:9px}
.player-queue .job-card{padding:7px 10px;min-height:58px;transition:background var(--duration-fast) var(--ease-standard),border-color var(--duration-fast) var(--ease-standard)}
.player-queue .job-card.is-current{border-color:color-mix(in srgb,var(--accent) 62%,var(--line));background:color-mix(in srgb,var(--accent) 9%,var(--surface))}
.player-queue .queue-track-button{display:block;width:100%;min-height:42px;padding:8px 10px;border-radius:8px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;color:var(--text);font-size:13px}
.player-queue .queue-track-button:hover{background:color-mix(in srgb,var(--accent) 7%,transparent)}
.player-queue .queue-track-button:focus-visible{outline:2px solid var(--accent);outline-offset:1px}
#showQueue[aria-expanded="true"]{border-color:var(--accent);color:var(--accent)}
@media(hover:hover){.player-dock:hover{border-color:color-mix(in srgb,var(--accent) 35%,var(--line));box-shadow:0 15px 42px #0008}}
@media(max-width:600px){.player-queue{margin-top:20px}.player-queue .job-card{min-height:56px}.now-playing-controls{gap:12px}}
@media(prefers-reduced-motion:reduce){.player-dock,.player-main,.player-art,.now-playing-art,.now-playing-controls .icon-btn,.now-playing-controls .primary-play,.player-queue .job-card{transition:none}.now-playing-controls .icon-btn:hover,.now-playing-controls .primary-play:hover{transform:none}}


/* Phase 4 — responsive touch targets and layout resilience. */
.media-card .feature-toolbar .btn{min-height:40px}
.player-controls .icon-btn{width:40px;min-width:40px;height:40px}
.player-controls .icon-btn,.media-card .feature-toolbar .btn{touch-action:manipulation}
.file-actions .small-btn{min-width:40px;min-height:40px}
.now-playing-overlay{width:100%;max-width:100vw}
.now-playing-top,.now-playing-main,.player-queue{min-width:0}
.now-playing-main h1,.now-playing-main>p{overflow-wrap:anywhere}
@media(max-width:380px){.player-dock{gap:6px;padding:7px}.player-controls{gap:2px}.player-controls .icon-btn{width:38px;min-width:38px;height:38px}.player-info strong,.player-info small{max-width:100%;overflow:hidden;text-overflow:ellipsis}.now-playing-controls{gap:8px}}

/* PocketLink design system and navigation — shared glass surfaces, consistent tokens. */
.nav-section{display:grid;gap:7px}
.nav-group{gap:3px}
.nav-label{padding-top:3px}
.sidebar{overflow-y:auto;overscroll-behavior:contain;scrollbar-width:thin;scrollbar-color:var(--line) transparent;background:var(--glass-surface);border-color:var(--glass-border);box-shadow:inset -1px 0 0 color-mix(in srgb,var(--glass-border) 55%,transparent)}
.sidebar .brand{flex:none}
.sidebar .side-bottom{position:sticky;bottom:0;background:var(--glass-surface);backdrop-filter:blur(var(--glass-blur));padding-top:14px}
.topbar{background:var(--glass-surface);border-color:var(--glass-border);box-shadow:0 1px 0 color-mix(in srgb,var(--glass-border) 60%,transparent)}
.card,.explore-card,.metric-card,.host-panel{border-color:color-mix(in srgb,var(--line) 82%,transparent)}
.player-dock,.preview,.now-playing-overlay{backdrop-filter:blur(var(--glass-blur)) saturate(135%);border-color:var(--glass-border)}
.nav-item{border:1px solid transparent}
.nav-item:hover{border-color:color-mix(in srgb,var(--accent) 18%,transparent)}
.nav-item.active{border-color:color-mix(in srgb,var(--accent) 24%,transparent)}
body.navigation-open{overflow:hidden}
@media(max-width:850px){
 .sidebar{background:var(--glass-surface);backdrop-filter:blur(var(--glass-blur)) saturate(140%);box-shadow:var(--shadow-floating);padding-bottom:max(20px,env(safe-area-inset-bottom))}
 .sidebar .side-bottom{position:sticky}
}
@media(prefers-reduced-motion:reduce){.nav-item,.sidebar,.topbar{transition:none}}

</style>
</head>
<body>
<div id="loginView" class="login-wrap">
<section class="card login-card">
<div class="brand" style="padding:0 0 22px"><div class="logo">PL</div><div>PocketLink<small>Private storage, wherever you are</small></div></div>
<h1>Sign in to PocketLink</h1><p>Use your PocketLink server credentials to access your files.</p>
<form id="loginForm">
<label class="field" for="username">Username</label><input class="field-input" id="username" value="admin" autocomplete="username" required>
<label class="field" for="password">Password</label><div class="password-field"><input class="field-input" id="password" type="password" autocomplete="current-password" required><button class="password-toggle" id="togglePasswordVisibility" type="button" aria-label="Show password" aria-pressed="false"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M2 12s3.6-7 10-7 10 7 10 7-3.6 7-10 7S2 12 2 12Z"/><circle cx="12" cy="12" r="3"/></svg></button></div>
<button class="btn primary" id="loginButton" type="submit">Continue</button>
<div id="loginError" class="status error" role="alert"></div>
</form>
<div class="login-note">Your password is sent only to this PocketLink server over the current connection. Use Tailscale or HTTPS for remote access.</div>
<div class="legal-notice">PocketLink · Created by augztn (aka nightx24) · Copyright © 2026 Augztn. Licensed under <a href="https://www.gnu.org/licenses/gpl-3.0.txt" target="_blank" rel="noopener noreferrer">GNU GPL-3.0-only</a>. This program comes WITHOUT ANY WARRANTY, to the extent permitted by law.</div>
</section>
</div>
<div id="appView" class="shell" hidden>
<aside id="sidebar" class="sidebar" aria-label="PocketLink navigation">
<div class="brand"><div class="logo">PL</div><div>PocketLink<small>Personal file server</small></div></div>
<div class="nav-section"><div class="nav-label">Workspace</div><nav class="nav-group" aria-label="Workspace">
<button class="nav-item active" type="button" data-view="home"><span class="nav-icon">⌂</span>Overview</button>
<button class="nav-item" type="button" data-view="explore"><span class="nav-icon">✦</span>Explore</button>
</nav></div>
<div class="nav-section"><div class="nav-label">Libraries</div><nav class="nav-group" aria-label="Libraries">
<button class="nav-item" type="button" data-view="files"><span class="nav-icon">▦</span>Files</button>
<button class="nav-item" type="button" data-view="photos"><span class="nav-icon">▧</span>Photos</button>
<button class="nav-item" type="button" data-view="music"><span class="nav-icon">♫</span>Music</button>
<button class="nav-item" type="button" data-view="videos"><span class="nav-icon">▶</span>Videos</button>
<button class="nav-item" type="button" data-view="documents"><span class="nav-icon">▤</span>Documents</button>
</nav></div>
<div class="nav-section"><div class="nav-label">Tools</div><nav class="nav-group" aria-label="Tools">
<button class="nav-item" type="button" data-view="discover"><span class="nav-icon">✧</span>Discover</button>
<button class="nav-item" type="button" data-view="search"><span class="nav-icon">⌕</span>Search</button>
<button class="nav-item" type="button" data-view="ai"><span class="nav-icon">◇</span>Local AI</button>
<button class="nav-item" type="button" data-view="transfers"><span class="nav-icon">⇅</span>Transfers</button>
<button class="nav-item" type="button" data-view="downloads"><span class="nav-icon">↓</span>URL downloads</button>
<button class="nav-item" type="button" data-view="host"><span class="nav-icon">◉</span>Host status</button>
<button class="nav-item" type="button" data-view="remote"><span class="nav-icon">⌘</span>Remote management</button>
<button class="nav-item" type="button" data-view="settings"><span class="nav-icon">⚙</span>Web settings</button>
</nav></div>
<div class="side-bottom"><div><span class="dot" style="display:inline-block;margin-right:7px"></span><strong>Server connected</strong></div><div style="margin-top:5px">Authenticated browser session</div></div>
</aside>
<div id="sidebarScrim" class="sidebar-scrim" aria-hidden="true"></div>
<div class="main">
<header class="topbar">
<div class="top-left"><button class="icon-btn mobile-menu" id="menuButton" aria-label="Open navigation" aria-controls="sidebar" aria-expanded="false">☰</button><div class="top-title">File manager</div><div class="connection"><span class="dot"></span>Connected</div></div>
<div class="top-actions"><button class="icon-btn" id="themeButton" title="Toggle theme" aria-label="Toggle theme">◐</button><button class="btn quiet" id="logoutButton">Sign out</button></div>
</header>
<main class="content">
<div class="page-heading"><div><h1 id="pageHeadingTitle" tabindex="-1">Overview</h1><p id="pageHeadingSubtitle">A live view of your PocketLink host and storage.</p></div><button class="btn primary" id="uploadButton" hidden>＋ Upload files</button></div>
<section id="dynamicView" hidden aria-live="polite"></section>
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
<audio id="globalAudio" preload="none"></audio>
<div id="playerDock" class="player-dock" hidden>
  <button id="playerOpen" class="player-main" type="button" aria-label="Open Now Playing">
    <img id="playerArtwork" class="player-art" alt="" hidden>
    <span class="player-info"><strong id="playerTitle">Nothing playing</strong><small id="playerArtist">Choose music to start</small></span>
  </button>
  <div class="player-controls">
    <button id="playerPrev" class="icon-btn" type="button" aria-label="Previous track">◀</button>
    <button id="playerToggle" class="icon-btn" type="button" aria-label="Play">▶</button>
    <button id="playerNext" class="icon-btn" type="button" aria-label="Next track">▶|</button>
    <button id="playerOpenNow" class="icon-btn" type="button" aria-label="Now Playing">↗</button>
  </div>
  <div class="player-progress"><span id="playerProgressFill"></span></div>
</div>
<div id="nowPlayingOverlay" class="now-playing-overlay" role="dialog" aria-modal="true" aria-label="Now Playing" hidden>
  <div class="now-playing-top">
    <button id="closeNowPlaying" class="btn quiet" type="button">← Back</button>
    <strong>NOW PLAYING</strong>
    <button id="showQueue" class="btn quiet" type="button">Queue</button>
  </div>
  <section class="now-playing-main">
    <img id="nowPlayingArtwork" class="now-playing-art" alt="Album artwork" hidden>
    <h1 id="nowPlayingTitle">Nothing playing</h1>
    <p id="nowPlayingArtist">Choose a track from Music or Discover</p>
    <input id="nowPlayingSeek" class="now-playing-seek" type="range" min="0" max="1000" value="0" aria-label="Seek playback">
    <div class="now-playing-times"><span id="nowPlayingElapsed">0:00</span><span id="nowPlayingDuration">0:00</span></div>
    <div class="now-playing-controls">
      <button id="nowPlayingPrev" class="icon-btn" type="button" aria-label="Previous track">◀</button>
      <button id="nowPlayingToggle" class="primary-play" type="button" aria-label="Play">▶</button>
      <button id="nowPlayingNext" class="icon-btn" type="button" aria-label="Next track">▶|</button>
      <button id="discoverRadioButton" class="btn quiet" type="button" hidden>Radio</button>
    </div>
    <div id="nowPlayingStatus" class="status" role="status" aria-live="polite"></div>
    <button id="loadPlayerLyrics" class="btn quiet" type="button" hidden>Show lyrics</button>
    <section id="playerLyrics" class="player-lyrics" hidden></section>
  </section>
  <section id="playerQueueList" class="player-queue" hidden></section>
</div>
<div id="videoPlayerModal" class="modal-backdrop" role="dialog" aria-modal="true" aria-label="Video player">
  <div class="preview">
    <div class="preview-head">
      <strong id="videoPlayerTitle">Video</strong>
      <div class="video-player-head">
        <select id="videoSpeed" aria-label="Playback speed">
          <option value="0.5">0.5×</option><option value="0.75">0.75×</option><option value="1" selected>1×</option><option value="1.25">1.25×</option><option value="1.5">1.5×</option><option value="2">2×</option>
        </select>
        <button class="icon-btn" id="closeVideoPlayer" type="button" aria-label="Close video player">×</button>
      </div>
    </div>
    <div class="preview-body video-player-body"><video id="videoElement" controls playsinline preload="metadata"></video></div>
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
var playerAudio=$('globalAudio'),playerQueue=[],playerIndex=-1,playerTrack=null,playerResolveGeneration=0,localMusicQueue=[],discoverContinuation='',discoverFeedGeneration=0;var playerSeeking=false;
var localAiMessages=[],localAiModel='local',localAiAbort=null,localAiBusy=false;
function authHeaders(extra){var h=extra||{};if(credential)h.Authorization='Basic '+credential;return h}
function api(url,options){options=options||{};options.headers=authHeaders(options.headers||{});return fetch(url,options).then(function(r){if(r.status===401){credential=null;showLogin('Your session expired. Sign in again.');throw new Error('Unauthorized')}if(!r.ok)return r.json().catch(function(){return {detail:'Request failed'}}).then(function(x){throw new Error(x.detail||'Request failed')});return r})}
function q(value){return encodeURIComponent(value||'')}
function queryPath(path){return '?path='+q(path)}
function endpoint(base,path,volume){var params=[];if(volume&&volume!=='internal')params.push('volume='+q(volume));params.push('path='+q(path));return base+'?'+params.join('&')}
function activeVolume(){return volumes.find(function(v){return v.id===currentVolume})}
function showLogin(message){$('password').type='password';$('togglePasswordVisibility').setAttribute('aria-label','Show password');$('togglePasswordVisibility').setAttribute('aria-pressed','false');transferTasks.forEach(function(task){if(task.xhr)task.xhr.abort()});transferTasks=[];stopPlayer(true);closeVideoPlayer();closeNowPlaying();if(localAiAbort)localAiAbort.abort();localAiAbort=null;localAiBusy=false;localAiMessages=[];appView.hidden=true;loginView.style.display='grid';$('loginError').textContent=message||'';$('password').value='';if(downloadRefreshTimer){clearInterval(downloadRefreshTimer);downloadRefreshTimer=null}releaseMediaUrls()}
function showApp(){$('password').type='password';$('togglePasswordVisibility').setAttribute('aria-label','Show password');$('togglePasswordVisibility').setAttribute('aria-pressed','false');$('password').value='';loginView.style.display='none';appView.hidden=false;loadVolumes().then(loadFiles).catch(showError)}
function setStatus(message,type){$('status').textContent=message||'';$('status').className='status'+(type?' '+type:'')}
function showError(e){setStatus(e&&e.message?e.message:String(e),'error')}
function loadVolumes(){return api('/api/storage/volumes').then(function(r){return r.json()}).then(function(data){volumes=data.items||[];var select=$('storageSelect');select.textContent='';var internal=document.createElement('option');internal.value='internal';internal.textContent='Phone storage';select.appendChild(internal);volumes.forEach(function(v){var o=document.createElement('option');o.value=v.id;o.textContent=v.name+(v.available?'':' (unavailable)');o.disabled=!v.available;select.appendChild(o)});if(currentVolume!=='internal'&&!volumes.some(function(v){return v.id===currentVolume&&v.available}))currentVolume='internal';select.value=currentVolume;renderStorageMeta()})}
function renderStorageMeta(){var v=activeVolume(),writable=currentVolume==='internal'||!!(v&&v.available&&v.writable);$('uploadButton').disabled=!writable;$('fileInput').disabled=!writable;$('newFolderButton').disabled=!writable;if(currentVolume==='internal'){$('storageName').textContent='Phone storage';$('storageStatus').textContent='Internal shared storage';$('capacityFill').style.width='0';$('capacityText').textContent='';return}if(!v){$('storageName').textContent='Storage unavailable';$('storageStatus').textContent='Reconnect the drive or grant access';$('capacityFill').style.width='0';$('capacityText').textContent='';return}$('storageName').textContent=v.name;$('storageStatus').textContent=v.writable?'Available · Writable':v.available?'Available · Read only':'Unavailable';$('capacityFill').style.width=(v.usage_percent||0)+'%';$('capacityText').textContent=typeof v.available_bytes==='number'?formatSize(v.available_bytes)+' free':''}
function loadFiles(){setStatus('');$('fileList').innerHTML='<div class="empty"><strong>Loading files…</strong>Please wait</div>';renderBreadcrumbs();var url=currentVolume==='internal'?'/api/files/'+queryPath(currentPath):endpoint('/api/storage/list',currentPath,currentVolume);return api(url).then(function(r){return r.json()}).then(function(data){allItems=data.items||[];renderFiles();renderBreadcrumbs();renderStorageMeta();setStatus(allItems.length+' items','success');browserEvent('files_refreshed')})}
function renderBreadcrumbs(){var root=$('breadcrumbs');root.textContent='';var home=document.createElement('button');home.textContent=currentVolume==='internal'?'Phone storage':(activeVolume()?.name||'Storage');home.onclick=function(){currentPath='';loadFiles()};root.appendChild(home);var parts=currentPath?currentPath.split('/').filter(Boolean):[];var path='';parts.forEach(function(part,index){var sep=document.createElement('span');sep.textContent='›';root.appendChild(sep);path=path?path+'/'+part:part;var b=document.createElement('button');b.textContent=part;var target=path;b.onclick=function(){currentPath=target;loadFiles()};root.appendChild(b)})}
function renderFiles(){var root=$('fileList');root.textContent='';var search=$('searchInput').value.trim().toLowerCase();var items=allItems.filter(function(x){return !search||x.name.toLowerCase().includes(search)});if(!items.length){var empty=document.createElement('div');empty.className='empty';var strong=document.createElement('strong');strong.textContent=search?'No matching files':'This folder is empty';empty.appendChild(strong);empty.appendChild(document.createTextNode(search?'Try another search.':'Upload files or create a folder to get started.'));root.appendChild(empty);return}
items.forEach(function(item){var row=document.createElement('div');row.className='file-row';var main=document.createElement('div');main.className='file-main';var icon=document.createElement('div');icon.className='file-icon';icon.textContent=item.type==='directory'?'📁':fileIcon(item.name);var name=document.createElement('div');name.className='file-name';var title=document.createElement('strong');title.textContent=item.name;var meta=document.createElement('small');meta.textContent=item.type==='directory'?'Folder':formatSize(item.size);name.appendChild(title);name.appendChild(meta);main.appendChild(icon);main.appendChild(name);if(item.type==='directory'){main.style.cursor='pointer';main.setAttribute('role','button');main.tabIndex=0;main.onclick=function(){openFolder(item.name)};main.onkeydown=function(e){if(e.key==='Enter'||e.key===' '){e.preventDefault();openFolder(item.name)}}}row.appendChild(main);var size=document.createElement('div');size.className='file-size';size.textContent=item.type==='directory'?'—':formatSize(item.size);row.appendChild(size);var date=document.createElement('div');date.className='file-date';date.textContent=formatDate(item.modified);row.appendChild(date);var actions=document.createElement('div');actions.className='file-actions';if(item.type==='directory'){var open=makeButton('Open',function(){openFolder(item.name)});actions.appendChild(open)}else{var preview=makeButton('View',function(){previewFile(item.name)});actions.appendChild(preview);var dl=makeButton('↓',function(){downloadFile(item.name)});dl.title='Download';actions.appendChild(dl)}var more=makeButton('⋯',function(){manageItem(item)});more.title='More actions';actions.appendChild(more);row.appendChild(actions);root.appendChild(row)})}
function makeButton(label,fn){var b=document.createElement('button');b.className='small-btn';b.textContent=label;b.onclick=fn;return b}
function openFolder(name){currentPath=currentPath?currentPath+'/'+name:name;loadFiles()}
function filePath(name){return currentPath?currentPath+'/'+name:name}
function fileUrl(name,inline){var path=filePath(name);return currentVolume==='internal'?'/api/files/'+(inline?'stream':'download')+queryPath(path):endpoint('/api/storage/download',path,currentVolume)}
function downloadFile(name){var a=document.createElement('a');a.href=fileUrl(name,false);a.download=name;document.body.appendChild(a);a.click();a.remove()}
function previewFile(name){var ext=name.split('.').pop().toLowerCase();var mime=({'jpg':'image','jpeg':'image','png':'image','gif':'image','webp':'image','mp4':'video','webm':'video','mkv':'video','mov':'video','mp3':'audio','m4a':'audio','ogg':'audio','opus':'audio','wav':'audio','flac':'audio','pdf':'pdf','txt':'text','md':'text','csv':'text','log':'text'})[ext];if(!mime){setStatus('Preview is not supported by this browser for this file type. Use Download instead.');return}showStreamPreview(name,fileUrl(name,true),mime)}
function showStreamPreview(name,url,mime){$('previewTitle').textContent=name;var body=$('previewBody');body.textContent='';var el;if(mime==='image'){el=document.createElement('img');el.alt=name;el.src=url}else if(mime==='video'||mime==='audio'){el=document.createElement(mime);el.controls=true;el.preload='metadata';el.src=url}else{el=document.createElement('iframe');el.title=name;el.loading='lazy';el.src=url}body.appendChild(el);$('previewModal').classList.add('open')}
function closePreview(){$('previewModal').classList.remove('open');$('previewBody').querySelectorAll('audio,video,iframe,img').forEach(function(el){if(el.tagName==='AUDIO'||el.tagName==='VIDEO'){el.pause();el.removeAttribute('src');el.load()}else el.removeAttribute('src')});$('previewBody').textContent=''}
function manageItem(item){var action=prompt('Enter R to rename or D to delete "'+item.name+'".');if(!action)return;if(action.toLowerCase()==='r'){var newName=prompt('New name',item.name);if(!newName||newName===item.name)return;var body={path:filePath(item.name),new_name:newName};var url;if(currentVolume==='internal')url='/api/files/rename';else{url='/api/storage/rename';body.volume=currentVolume}api(url,{method:currentVolume==='internal'?'PATCH':'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)}).then(function(){browserEvent('file_mutation_completed');loadFiles()}).catch(function(e){browserEvent('file_mutation_failed');showError(e)})}else if(action.toLowerCase()==='d'){if(!confirm('Delete '+item.name+'?'))return;var url=currentVolume==='internal'?'/api/files/item'+queryPath(filePath(item.name)):endpoint('/api/storage/item',filePath(item.name),currentVolume);api(url,{method:'DELETE'}).then(function(){browserEvent('file_mutation_completed');loadFiles()}).catch(function(e){browserEvent('file_mutation_failed');showError(e)})}}
function createFolder(){var name=prompt('New folder name');if(!name)return;var body={path:currentPath,name:name},url='/api/files/mkdir';if(currentVolume!=='internal'){body.volume=currentVolume;url='/api/storage/mkdir'}api(url,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)}).then(function(){browserEvent('folder_created');loadFiles()}).catch(showError)}
function updateTransferTaskUi(task){
  var status=$('transfer-status-'+task.id),meta=$('transfer-meta-'+task.id),fill=$('transfer-progress-'+task.id);
  if(status)status.textContent=task.status;
  if(meta)meta.textContent=(task.total?formatSize(task.loaded)+' / '+formatSize(task.total):formatSize(task.loaded))+(task.error?' · '+task.error:'');
  if(fill)fill.style.width=(task.total?Math.min(100,task.loaded*100/task.total):(task.status==='completed'?100:0))+'%';
  var cancel=$('transfer-cancel-'+task.id);
  if(cancel&&['completed','failed','cancelled'].includes(task.status))cancel.remove();
}
function renderBrowserTransferList(){
  var root=$('browserTransferList');if(!root)return;
  root.textContent='';
  if(!transferTasks.length){root.appendChild(emptyBox('No browser uploads in this session yet. Upload files from Files to see live progress here.'));return}
  transferTasks.forEach(function(task){
    var row=node('article','card job-card'),head=node('div','job-head');
    head.appendChild(node('strong','',task.name));
    head.appendChild(node('span','pill',task.status));
    head.lastChild.id='transfer-status-'+task.id;
    row.appendChild(head);
    var meta=node('div','job-meta',task.total?formatSize(task.loaded)+' / '+formatSize(task.total):formatSize(task.loaded));
    meta.id='transfer-meta-'+task.id;row.appendChild(meta);
    var progress=node('div','progress-track'),fill=node('span');
    fill.id='transfer-progress-'+task.id;
    fill.style.width=(task.total?Math.min(100,task.loaded*100/task.total):(task.status==='completed'?100:0))+'%';
    progress.appendChild(fill);row.appendChild(progress);
    if(task.status==='queued'||task.status==='uploading'){
      var actions=node('div','job-actions'),cancel=node('button','btn quiet','Cancel');
      cancel.type='button';cancel.id='transfer-cancel-'+task.id;cancel.onclick=function(){cancelTransferTask(task.id)};
      actions.appendChild(cancel);row.appendChild(actions);
    }
    root.appendChild(row);
  });
}
function cancelTransferTask(id){
  var task=transferTasks.find(function(value){return value.id===id});
  if(!task||task.status==='completed'||task.status==='failed'||task.status==='cancelled')return;
  task.cancelled=true;
  if(task.xhr){task.xhr.abort();return}
  task.file=null;
  task.status='cancelled';
  updateTransferTaskUi(task);
}
function uploadOne(file,task){
  return new Promise(function(resolve,reject){
    if(task.cancelled){task.status='cancelled';task.file=null;updateTransferTaskUi(task);resolve();return}
    task.status='uploading';
    task.total=file.size||0;
    updateTransferTaskUi(task);
    var form=new FormData();form.append('file',file,file.name);
    var url=currentVolume==='internal'?'/api/files/upload'+queryPath(currentPath):endpoint('/api/storage/upload',currentPath,currentVolume);
    var xhr=new XMLHttpRequest();task.xhr=xhr;
    xhr.open('POST',url,true);
    if(credential)xhr.setRequestHeader('Authorization','Basic '+credential);
    xhr.upload.onprogress=function(event){
      if(event.lengthComputable){task.loaded=event.loaded;task.total=event.total}
      updateTransferTaskUi(task);
      if(currentView==='transfers'&&!$('transfer-status-'+task.id))renderBrowserTransferList();
    };
    xhr.onload=function(){
      task.xhr=null;
      if(xhr.status>=200&&xhr.status<300){
        task.status='completed';task.loaded=task.total||file.size||0;task.error=null;task.file=null;
        updateTransferTaskUi(task);resolve();return;
      }
      if(xhr.status===401){credential=null;showLogin('Your session expired. Sign in again.')}
      var detail='Upload failed';
      try{detail=JSON.parse(xhr.responseText).detail||detail}catch(error){}
      task.status='failed';task.error=detail;task.file=null;updateTransferTaskUi(task);
      reject(new Error(detail));
    };
    xhr.onerror=function(){task.xhr=null;task.status='failed';task.error='Upload connection failed';task.file=null;updateTransferTaskUi(task);reject(new Error(task.error))};
    xhr.onabort=function(){task.xhr=null;task.status='cancelled';task.error=null;task.file=null;updateTransferTaskUi(task);reject(new Error('Upload was cancelled'))};
    xhr.send(form);
  });
}
function uploadFiles(files){
  var selected=Array.from(files||[]);if(!selected.length)return;
  browserEvent('file_upload_started');
  var tasks=selected.map(function(file){
    var task={id:'upload-'+(++transferTaskSequence),name:file.name,file:file,status:'queued',loaded:0,total:file.size||0,xhr:null,cancelled:false,error:null};
    transferTasks.unshift(task);return task;
  });
  while(transferTasks.length>80){
    var oldestFinished=-1;
    for(var i=transferTasks.length-1;i>=0;i--){
      if(['completed','failed','cancelled'].includes(transferTasks[i].status)){oldestFinished=i;break}
    }
    if(oldestFinished<0)break;
    transferTasks.splice(oldestFinished,1);
  }
  renderBrowserTransferList();
  var queue=Promise.resolve();
  tasks.forEach(function(task){queue=queue.then(function(){return uploadOne(task.file,task)})});
  function finishQueue(error){
    tasks.filter(function(task){return task.status==='queued'}).forEach(function(task){
      task.status='cancelled';task.file=null;task.error='Not started after an earlier upload stopped';updateTransferTaskUi(task);
    });
    var completed=tasks.filter(function(task){return task.status==='completed'}).length;
    var cancelled=tasks.filter(function(task){return task.status==='cancelled'}).length;
    var failed=tasks.filter(function(task){return task.status==='failed'}).length;
    if(failed){browserEvent('file_upload_failed');showError(error||new Error('One or more uploads failed'))}
    else browserEvent('file_upload_completed');
    var summary=completed+' uploaded'+(cancelled?' · '+cancelled+' cancelled':'')+(failed?' · '+failed+' failed':'');
    setStatus(summary,failed?'error':'success');
    if(completed)loadFiles();
    if(currentView==='transfers')renderBrowserTransferList();
  }
  queue.then(function(){finishQueue(null)}).catch(finishQueue);
}
function formatSize(n){if(!n)return '0 B';var units=['B','KB','MB','GB','TB'],i=0;while(n>=1024&&i<units.length-1){n/=1024;i++}return n.toFixed(i?1:0)+' '+units[i]}
function formatDate(value){if(!value)return '—';var d=new Date(value);return isNaN(d.getTime())?'—':d.toLocaleDateString()}
function fileIcon(name){var ext=name.split('.').pop().toLowerCase();if(['jpg','jpeg','png','gif','webp'].includes(ext))return '▧';if(['mp3','m4a','ogg','wav','flac'].includes(ext))return '♫';if(['mp4','mkv','webm','mov'].includes(ext))return '▶';if(ext==='pdf')return 'PDF';return '▤'}
function refresh(){loadVolumes().then(loadFiles).catch(showError)}

var currentView='home',pageRequest=0,downloadRefreshTimer=null,mediaObjectUrls=[];var transferTasks=[],transferTaskSequence=0;
var webPreferences={discoverRegion:'IN',playerVolume:1,autoplayNext:true,videoSpeed:1};
function browserEvent(name){api('/api/diagnostics/browser',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({event:name})}).catch(function(){});}
function node(tag,cls,text){var el=document.createElement(tag);if(cls)el.className=cls;if(text!==undefined)el.textContent=text;return el}
function metric(label,value,note){var card=node('div','card metric-card');card.appendChild(node('small','',label));card.appendChild(node('strong','',value));card.appendChild(node('span','',note||''));return card}
function emptyBox(message){return node('div','empty-inline',message)}
function photoPreviewFallback(name){var fallback=node('div','media-thumb media-thumb-fallback','▧');fallback.setAttribute('role','img');fallback.setAttribute('aria-label','Preview unavailable for '+(name||'photo'));return fallback}
function sectionTitle(text){return node('h2','section-title',text)}
function setPageHeading(title,subtitle,upload){$('pageHeadingTitle').textContent=title;$('pageHeadingSubtitle').textContent=subtitle;$('uploadButton').hidden=!upload}
function formatPlayerTime(seconds){
  if(!Number.isFinite(seconds)||seconds<0)return '0:00';
  var value=Math.floor(seconds),minutes=Math.floor(value/60),remaining=value%60;
  return minutes+':'+String(remaining).padStart(2,'0');
}
function updatePlayerUi(){
  var hasTrack=!!playerTrack;
  $('playerDock').hidden=!hasTrack;
  document.body.classList.toggle('has-player',hasTrack);
  if(!hasTrack)return;
  $('playerTitle').textContent=playerTrack.title||playerTrack.name||'Unknown track';
  $('playerArtist').textContent=playerTrack.artist||'PocketLink';
  $('nowPlayingTitle').textContent=playerTrack.title||playerTrack.name||'Unknown track';
  $('nowPlayingArtist').textContent=playerTrack.artist||'PocketLink';
  $('discoverRadioButton').hidden=playerTrack.kind!=='discover';
  $('loadPlayerLyrics').hidden=playerTrack.kind!=='discover';
  updateActivePlayerLyric();
  var artwork=playerTrack.thumbnailUrl||'';
  ['playerArtwork','nowPlayingArtwork'].forEach(function(id){
    var img=$(id);
    if(artwork){img.hidden=false;if(img.src!==artwork)img.src=artwork;img.onerror=function(){img.hidden=true}}
    else{img.hidden=true;img.removeAttribute('src')}
  });
  var duration=Number.isFinite(playerAudio.duration)?playerAudio.duration:0;
  var current=Number.isFinite(playerAudio.currentTime)?playerAudio.currentTime:0;
  var progress=duration>0?Math.max(0,Math.min(100,current/duration*100)):0;
  $('playerProgressFill').style.width=progress+'%';
  if(!playerSeeking)$('nowPlayingSeek').value=String(Math.round(progress*10));
  $('nowPlayingElapsed').textContent=formatPlayerTime(current);
  $('nowPlayingDuration').textContent=formatPlayerTime(duration);
  var playing=!playerAudio.paused&&!playerAudio.ended;
  $('playerToggle').textContent=playing?'Ⅱ':'▶';
  $('playerToggle').setAttribute('aria-label',playing?'Pause':'Play');
  $('nowPlayingToggle').textContent=playing?'Ⅱ':'▶';
  $('nowPlayingToggle').setAttribute('aria-label',playing?'Pause':'Play');
}
function renderPlayerQueue(){
  var root=$('playerQueueList');
  root.textContent='';
  if(!playerQueue.length){root.hidden=true;return}
  root.hidden=false;
  root.appendChild(sectionTitle('Up next'));
  playerQueue.forEach(function(track,index){
    var row=node('article','card job-card'+(index===playerIndex?' is-current':'')),button=node('button','queue-track-button',(track.title||track.name||'Unknown track')+' · '+(track.artist||'PocketLink'));
    button.type='button';
    if(index===playerIndex){button.setAttribute('aria-current','true');button.setAttribute('aria-label','Currently playing: '+(track.title||track.name||'Unknown track'))}
    button.onclick=function(){playerIndex=index;playCurrentPlayerTrack()};
    row.appendChild(button);
    root.appendChild(row);
  });
}
function startPlayerQueue(queue,index){
  if(!queue||!queue.length)return;
  playerQueue=queue.slice();
  playerIndex=Math.max(0,Math.min(index||0,playerQueue.length-1));
  playCurrentPlayerTrack();
  renderPlayerQueue();
}
function playCurrentPlayerTrack(){
  if(playerIndex<0||playerIndex>=playerQueue.length)return;
  var generation=++playerResolveGeneration;
  playerTrack=playerQueue[playerIndex];
  playerLyricLines=[];
  playerLyricsSynced=false;
  $('playerLyrics').textContent='';
  $('playerLyrics').hidden=true;
  $('nowPlayingStatus').textContent=playerTrack.kind==='discover'?'Resolving audio stream…':'';
  playerAudio.pause();
  playerAudio.removeAttribute('src');
  playerAudio.load();
  updatePlayerUi();
  renderPlayerQueue();
  function startSource(url){
    if(generation!==playerResolveGeneration)return;
    if(!url)throw new Error('No playable media URL was returned.');
    playerAudio.src=url;
    playerAudio.load();
    playerAudio.play().then(function(){
      $('nowPlayingStatus').textContent='';
      updatePlayerUi();
    }).catch(function(){
      $('nowPlayingStatus').textContent='Press Play to start playback in this browser.';
      updatePlayerUi();
    });
  }
  if(playerTrack.kind==='discover'){
    var url='/api/discover/stream?video_id='+q(playerTrack.videoId)+'&quality=best_available&resolver_profile=automatic&region='+q(webPreferences.discoverRegion);
    startSource(url);
  }else{
    try{startSource(indexedUrl(playerTrack))}catch(error){$('nowPlayingStatus').textContent=error.message||'Could not open this audio file.'}
  }
}
var playerLyricLines=[],playerLyricsSynced=false;
function updateActivePlayerLyric(){
  if(!playerLyricsSynced||!playerLyricLines.length)return;
  var current=Number.isFinite(playerAudio.currentTime)?playerAudio.currentTime*1000:0,active=-1;
  for(var i=0;i<playerLyricLines.length;i++){
    if(playerLyricLines[i].timeMs<=current)active=i;
    else break;
  }
  var root=$('playerLyrics');
  Array.from(root.children).forEach(function(line,index){line.classList.toggle('active',index===active)});
}
function loadPlayerLyrics(){
  if(!playerTrack||playerTrack.kind!=='discover')return;
  var generation=playerResolveGeneration,root=$('playerLyrics');
  root.hidden=false;root.textContent='Loading lyrics…';
  api('/api/discover/lyrics?video_id='+q(playerTrack.videoId)+'&region='+q(webPreferences.discoverRegion)).then(function(r){return r.json()}).then(function(data){
    if(generation!==playerResolveGeneration||!playerTrack||playerTrack.kind!=='discover')return;
    var payload=data.data||data,lines=payload.lines||[];
    root.textContent='';
    playerLyricLines=lines.map(function(line){return {timeMs:Number(line.timeMs)||0,text:String(line.text||'')}}).filter(function(line){return !!line.text});
    playerLyricsSynced=payload.synced===true;
    if(!playerLyricLines.length){root.appendChild(node('p','muted-copy','Lyrics are not available for this track.'));return}
    playerLyricLines.forEach(function(line){
      var row=node('p','lyric-line',line.text);
      root.appendChild(row);
    });
    updateActivePlayerLyric();
  }).catch(function(error){
    if(generation===playerResolveGeneration){root.textContent='';root.appendChild(node('p','muted-copy',error.message||'Could not load lyrics.'))}
  });
}
function togglePlayerPlayback(){
  if(!playerTrack)return;
  if(playerAudio.paused){playerAudio.play().catch(function(){$('nowPlayingStatus').textContent='Playback could not start. Check browser media permissions.'})}
  else playerAudio.pause();
  updatePlayerUi();
}
function nextPlayerTrack(){
  if(playerIndex+1<playerQueue.length){playerIndex++;playCurrentPlayerTrack()}
  else{playerAudio.pause();playerAudio.currentTime=0;updatePlayerUi()}
}
function previousPlayerTrack(){
  if(playerAudio.currentTime>3){playerAudio.currentTime=0;updatePlayerUi();return}
  if(playerIndex>0){playerIndex--;playCurrentPlayerTrack()}
}
function stopPlayer(clearQueue){
  playerResolveGeneration++;
  playerAudio.pause();
  playerAudio.removeAttribute('src');
  playerAudio.load();
  if(clearQueue){playerQueue=[];playerIndex=-1;playerTrack=null;localMusicQueue=[]}
  updatePlayerUi();
  renderPlayerQueue();
}
function openNowPlaying(){
  if(!playerTrack)return;
  $('nowPlayingOverlay').hidden=false;
  $('playerQueueList').hidden=true;
  $('showQueue').setAttribute('aria-expanded','false');
  updatePlayerUi();
}
function closeNowPlaying(){$('nowPlayingOverlay').hidden=true}
function openVideoPlayer(item){
  var video=$('videoElement');
  $('videoPlayerTitle').textContent=item.title||item.name||'Video';
  $('videoSpeed').value=String(webPreferences.videoSpeed);
  video.playbackRate=webPreferences.videoSpeed;
  video.pause();
  video.src=indexedUrl(item);
  video.load();
  $('videoPlayerModal').classList.add('open');
  video.play().catch(function(){});
}
function closeVideoPlayer(){
  var modal=$('videoPlayerModal');
  if(!modal)return;
  modal.classList.remove('open');
  var video=$('videoElement');
  if(video){video.pause();video.removeAttribute('src');video.load()}
}
playerAudio.addEventListener('timeupdate',updatePlayerUi);
playerAudio.addEventListener('loadedmetadata',updatePlayerUi);
playerAudio.addEventListener('play',updatePlayerUi);
playerAudio.addEventListener('pause',updatePlayerUi);
playerAudio.addEventListener('ended',function(){
  if(webPreferences.autoplayNext)nextPlayerTrack();
  else{playerAudio.pause();playerAudio.currentTime=0;updatePlayerUi()}
});
playerAudio.addEventListener('error',function(){
  if(playerTrack)$('nowPlayingStatus').textContent='This browser could not play the selected stream or file.';
  updatePlayerUi();
});
function switchView(view){
  var viewRoot=$('dynamicView');
  viewRoot.classList.remove('view-enter');
  releaseMediaUrls();
  currentView=view;
  pageRequest++;
  if(downloadRefreshTimer){clearInterval(downloadRefreshTimer);downloadRefreshTimer=null}
  document.querySelectorAll('[data-view]').forEach(function(button){
    button.classList.toggle('active',button.dataset.view===view);
    if(button.dataset.view===view)button.setAttribute('aria-current','page');
    else button.removeAttribute('aria-current');
  });
  var files=view==='files';
  $('storageSelect').closest('.storage-row').style.display=files?'grid':'none';
  document.querySelector('.content > .card').style.display=files?'block':'none';
  $('dynamicView').hidden=files;
  $('dynamicView').textContent='';
  if(view==='home'){
    setPageHeading('Overview','A live view of your PocketLink host and storage.',false);
    renderOverview();
  }else if(view==='explore'){
    setPageHeading('Explore','Browse every available PocketLink library and tool.',false);
    renderExplore();
  }else if(view==='discover'){
    setPageHeading('Discover','Explore music, moods and recommendations.',false);
    renderDiscover();
  }else if(view.indexOf('hosting-')===0){
    setPageHeading('Hosting','Hosting capability details and platform availability.',false);
    renderHostingFeature(view.slice('hosting-'.length));
  }else if(view==='ai'){
    setPageHeading('Local AI','Chat with a model running on your PocketLink Host.',false);
    renderLocalAi();
  }else if(files){
    setPageHeading('Files','Browse and manage files on your PocketLink host.',true);
    loadVolumes().then(loadFiles).catch(showError);
  }else if(view==='photos'||view==='music'||view==='videos'){
    setPageHeading(view==='photos'?'Photos':view==='music'?'Music':'Videos','Browse indexed media stored on this host.',false);
    renderMediaLibrary(view);
  }else if(view==='documents'){
    setPageHeading('Documents','Find documents across indexed storage.',false);
    renderDocuments();
  }else if(view==='search'){
    setPageHeading('Search','Search indexed files and folders across available storage.',false);
    renderSearch();
  }else if(view==='downloads'){
    setPageHeading('URL downloads','Manage files fetched directly by your PocketLink host.',false);
    renderDownloads();
    downloadRefreshTimer=setInterval(function(){if(currentView==='downloads')renderDownloads(true)},5000);
  }else if(view==='transfers'){
    setPageHeading('Transfers','Track browser uploads and host-side URL download jobs.',false);
    renderTransfers();
    downloadRefreshTimer=setInterval(function(){if(currentView==='transfers')renderHostTransferJobs()},5000);
  }else if(view==='settings'){
    setPageHeading('Web settings','Configure preferences for this browser session.',false);
    renderWebSettings();
  }else if(view==='host'){
    setPageHeading('Host status','Read-only device, storage and index information.',false);
    renderHostStatus();
  }else if(view==='remote'){
    setPageHeading('Remote management','Configure Host network sharing, Cloudflare, MCP and diagnostics.',false);
    renderRemoteManagement();
  }
  void viewRoot.offsetWidth;
  viewRoot.classList.add('view-enter');
  browserEvent('view_'+view);
  var navigationWasOpen=$('sidebar').classList.contains('open')&&isMobileNavigation();
  closeSidebar(false);
  if(navigationWasOpen)$('pageHeadingTitle').focus({preventScroll:true});
}
function renderOverview(){
 var root=$('dynamicView'),hero=node('section','dashboard-hero'),eyebrow=node('div','dashboard-eyebrow','PocketLink host'),heading=node('h2','', 'Your storage and services, at a glance'),intro=node('p','','Live information reported by this host. Values that the device cannot provide are shown as unavailable.'),actions=node('div','dashboard-hero-actions'),refresh=node('button','btn','↻ Refresh overview'),hostStatus=node('span','dashboard-state','Session active');
 hero.appendChild(eyebrow);hero.appendChild(heading);hero.appendChild(intro);refresh.type='button';refresh.onclick=function(){switchView('home')};actions.appendChild(refresh);actions.appendChild(hostStatus);hero.appendChild(actions);root.appendChild(hero);
 var metrics=node('div','dashboard-metrics');root.appendChild(metrics);
 [['Host','Loading…','Device details'],['Internal storage','Loading…','Available capacity'],['Battery','Loading…','Power status'],['Indexed files','Loading…','Search index']].forEach(function(x){metrics.appendChild(metric(x[0],x[1],x[2]))});
 var layout=node('div','dashboard-layout'),storagePanel=node('section','card dashboard-panel'),storageHead=node('div','dashboard-panel-head'),storageTitle=node('h2','','Storage locations'),storageHint=node('small','','Reported by Android');storageHead.appendChild(storageTitle);storageHead.appendChild(storageHint);storagePanel.appendChild(storageHead);
 var storageList=node('div','dashboard-storage-list'),storageLoading=node('p','muted-copy','Loading storage volumes…');storageList.appendChild(storageLoading);storagePanel.appendChild(storageList);
 var side=node('div',''),quickPanel=node('section','card dashboard-panel'),quickHead=node('div','dashboard-panel-head');quickHead.appendChild(node('h2','','Quick access'));quickHead.appendChild(node('small','','Open a workspace'));quickPanel.appendChild(quickHead);
 var quick=node('div','dashboard-quick-grid');[['Explore','explore'],['Files','files'],['Photos','photos'],['Music','music'],['Discover','discover'],['Videos','videos'],['Search','search'],['Transfers','transfers']].forEach(function(x){var button=node('button','dashboard-quick',x[0]);button.type='button';button.onclick=function(){switchView(x[1])};quick.appendChild(button)});quickPanel.appendChild(quick);side.appendChild(quickPanel);
 var statusPanel=node('section','card dashboard-panel'),statusHead=node('div','dashboard-panel-head');statusHead.appendChild(node('h2','','Host status'));statusHead.appendChild(node('small','','Live snapshot'));statusPanel.appendChild(statusHead);var statusList=node('div','dashboard-status-list');statusPanel.appendChild(statusList);var hostLink=node('button','btn quiet','View full host diagnostics');hostLink.type='button';hostLink.onclick=function(){switchView('host')};statusPanel.appendChild(hostLink);side.appendChild(statusPanel);
 layout.appendChild(storagePanel);layout.appendChild(side);root.appendChild(layout);
 Promise.all([api('/api/system/telemetry').then(function(r){return r.json()}),api('/api/storage/volumes').then(function(r){return r.json()}),api('/api/index/status').then(function(r){return r.json()})]).then(function(values){
  var telemetry=values[0]||{},volumesData=values[1].items||[],index=values[2]||{},device=telemetry.device||{},storage=telemetry.storage||{},battery=telemetry.battery||{},memory=telemetry.memory||{};
  metrics.textContent='';
  metrics.appendChild(metric('Host',device.model||device.manufacturer||'Android host',device.android_version?'Android '+device.android_version:'Device details unavailable'));
  metrics.appendChild(metric('Internal storage',storage.usage_percent==null?'Unavailable':Math.round(storage.usage_percent)+'% used',typeof storage.available_bytes==='number'?formatSize(storage.available_bytes)+' free':'Capacity unavailable'));
  metrics.appendChild(metric('Battery',battery.percent==null?'Unavailable':battery.percent+'%',battery.status||'Power status unavailable'));
  metrics.appendChild(metric('Indexed files',String(index.file_count||index.files_count||0),index.state||'Index status unavailable'));
  storageList.textContent='';
  var internal=node('div','dashboard-storage-item'),internalTop=node('div','dashboard-storage-top'),internalName=node('strong','','Phone storage'),internalValue=node('span','',storage.usage_percent==null?'Usage unavailable':Math.round(storage.usage_percent)+'% used');internalTop.appendChild(internalName);internalTop.appendChild(internalValue);internal.appendChild(internalTop);
  var internalBar=node('div','dashboard-bar'+(storage.usage_percent==null?' unknown':'')),internalFill=node('span');internalFill.style.width=storage.usage_percent==null?'0':Math.max(0,Math.min(100,Number(storage.usage_percent)))+'%';internalBar.appendChild(internalFill);internal.appendChild(internalBar);
  var internalMeta=node('div','dashboard-storage-meta');internalMeta.appendChild(node('span','','Internal shared storage'));internalMeta.appendChild(node('span','',typeof storage.available_bytes==='number'?formatSize(storage.available_bytes)+' free':''));internal.appendChild(internalMeta);storageList.appendChild(internal);
  volumesData.forEach(function(volume){var item=node('div','dashboard-storage-item'),top=node('div','dashboard-storage-top');top.appendChild(node('strong','',volume.name||'Removable storage'));top.appendChild(node('span','',!volume.available?'Unavailable':volume.usage_percent==null?(volume.writable?'Writable':'Read only'):Math.round(volume.usage_percent)+'% used'));item.appendChild(top);var bar=node('div','dashboard-bar'+(volume.usage_percent==null?' unknown':'')),fill=node('span');fill.style.width=volume.usage_percent==null?'0':Math.max(0,Math.min(100,Number(volume.usage_percent)))+'%';bar.appendChild(fill);item.appendChild(bar);var meta=node('div','dashboard-storage-meta');meta.appendChild(node('span','',volume.available?(volume.writable?'Available · Writable':'Available · Read only'):'Not currently available'));meta.appendChild(node('span','',typeof volume.available_bytes==='number'?formatSize(volume.available_bytes)+' free':''));item.appendChild(meta);storageList.appendChild(item)});
  if(!volumesData.length)storageList.appendChild(node('p','dashboard-note','No removable storage volumes are currently reported.'));
  statusList.textContent='';
  [['Host','Available'],['Android',device.android_version||'Unavailable'],['Memory',memory.usage_percent==null?'Unavailable':Math.round(memory.usage_percent)+'% used'],['Media index',index.state||'Unknown'],['Last successful scan',index.last_successful_at?new Date(index.last_successful_at).toLocaleString():'Not reported']].forEach(function(entry){var row=node('div','dashboard-status-row');row.appendChild(node('span','',entry[0]));row.appendChild(node('strong','',entry[1]));statusList.appendChild(row)});
  intro.textContent=(device.manufacturer&&device.model?device.manufacturer+' '+device.model:device.model||'Your Android host')+' · Current host telemetry and storage index.';
 }).catch(function(error){storageList.textContent='';storageList.appendChild(node('p','status error',error.message||'Could not load host overview.'));statusList.textContent='';statusList.appendChild(node('p','status error','Some host status data is unavailable.'));showError(error)});
}
function mediaEndpoint(category,offset){return '/api/index/media?category='+q(category)+'&limit=40&offset='+(offset||0)}
function mediaFavoriteStoreKey(category){return 'pocketlink.web.favorites.'+location.host+'.'+category}
var mediaFavoriteMemory={};
function mediaFavoriteId(item){return (item.volume||'internal')+':'+item.path}
function mediaFavoriteSet(category){var key=mediaFavoriteStoreKey(category);if(mediaFavoriteMemory[key])return new Set(mediaFavoriteMemory[key]);try{var stored=JSON.parse(localStorage.getItem(key)||'[]');mediaFavoriteMemory[key]=Array.isArray(stored)?stored:[]}catch(e){mediaFavoriteMemory[key]=[]}return new Set(mediaFavoriteMemory[key])}
function updateMediaFavorite(category,item){var key=mediaFavoriteStoreKey(category),id=mediaFavoriteId(item),items=mediaFavoriteSet(category);if(items.has(id))items.delete(id);else items.add(id);mediaFavoriteMemory[key]=Array.from(items);try{localStorage.setItem(key,JSON.stringify(mediaFavoriteMemory[key]))}catch(e){}browserEvent('media_favorite_toggled');return items.has(id)}
function indexedUrl(item){var volume=item.volume&&item.volume!=='internal'?item.volume:null;return volume?'/api/storage/download?volume='+q(volume)+'&path='+q(item.path):'/api/files/stream?path='+q(item.path)}
function releaseMediaUrls(){mediaObjectUrls.forEach(function(u){URL.revokeObjectURL(u)});mediaObjectUrls=[]}
function downloadUrl(url,name){var a=node('a');a.href=url;a.download=name;a.rel='noopener';document.body.appendChild(a);a.click();a.remove()}
function renderMediaLibrary(view){
var root=$('dynamicView'),category=view==='photos'?'photo':view==='music'?'music':'video',request=++pageRequest,offset=0,pageSize=40,loading=false,grid=node('div','media-grid'),status=emptyBox('Loading indexed media…'),more=node('button','btn','Load more'),favoriteSet=mediaFavoriteSet(category),favoritesOnly=false,toolbar=node('div','feature-toolbar'),filterButton=node('button','btn','Show favourites'),filterEmpty=emptyBox('No saved favourites in the loaded results. Load more to check additional items.'),playAllButton=null;
status.setAttribute('role','status');
status.setAttribute('aria-live','polite');
status.setAttribute('aria-atomic','true');
if(view==='music')localMusicQueue=[];
function currentMusicQueue(){
  var queue=localMusicQueue.slice();
  return favoritesOnly?queue.filter(function(track){return favoriteSet.has(mediaFavoriteId(track))}):queue;
}
function refreshFavoriteFilter(){
  var visible=0;
  Array.from(grid.querySelectorAll('.media-card')).forEach(function(card){
    var saved=favoriteSet.has(card.dataset.favoriteId);
    card.hidden=favoritesOnly&&!saved;
    if(!card.hidden)visible++;
  });
  filterEmpty.hidden=!favoritesOnly||visible>0;
  filterButton.textContent=favoritesOnly?'Showing favourites':'Show favourites';
  filterButton.setAttribute('aria-pressed',favoritesOnly?'true':'false');
  if(playAllButton)playAllButton.disabled=currentMusicQueue().length===0;
}
filterButton.type='button';
filterButton.onclick=function(){favoritesOnly=!favoritesOnly;browserEvent('favorites_filter_toggled');refreshFavoriteFilter()};
toolbar.appendChild(filterButton);
if(view==='music'){
  playAllButton=node('button','btn primary','Play all');
  playAllButton.type='button';
  playAllButton.disabled=true;
  playAllButton.onclick=function(){var queue=currentMusicQueue();if(queue.length)startPlayerQueue(queue,0)};
  toolbar.appendChild(playAllButton);
}
filterEmpty.hidden=true;
root.textContent='';
root.appendChild(sectionTitle(view==='photos'?'Photos':view==='music'?'Music':'Videos'));
root.appendChild(toolbar);
root.appendChild(node('p','muted-copy',view==='music'?'Choose a track to start the persistent player. Your queue stays available while you browse other sections.':view==='videos'?'Open a video in the dedicated browser player with seeking and playback-speed controls.':'Original photos stream directly from the host without full-file Blob buffering.'));
root.appendChild(grid);
root.appendChild(filterEmpty);
root.appendChild(status);
more.hidden=true;
root.appendChild(more);
function loadNext(){
  if(loading||request!==pageRequest)return;
  if(offset>0)browserEvent('index_page_requested');
  loading=true;
  more.disabled=true;
  more.textContent='Loading…';
  api(mediaEndpoint(category,offset)).then(function(r){return r.json()}).then(function(data){
    if(request!==pageRequest)return;
    var items=data.items||[];
    if(view==='music'){
      items.forEach(function(item){
        localMusicQueue.push({kind:'local',title:item.title||item.name,artist:item.artist||'Unknown artist',name:item.name,path:item.path,volume:item.volume,thumbnailUrl:item.thumbnailUrl||''});
      });
      playAllButton.disabled=currentMusicQueue().length===0;
    }
    items.forEach(function(item){
      var card=node('article','card media-card'),body=node('div','media-card-body'),name=node('strong','',item.title||item.name),meta=node('small','',(item.artist?item.artist+' · ':'')+formatSize(item.size)+(item.volume&&item.volume!=='internal'?' · USB/SSD':'')),favoriteId=mediaFavoriteId(item);
      card.dataset.favoriteId=favoriteId;
      card.hidden=favoritesOnly&&!favoriteSet.has(favoriteId);
      if(view==='music')card.appendChild(createDiscoverArtwork({title:item.title||item.name,thumbnailUrl:item.thumbnailUrl||''}));
      body.appendChild(name);
      body.appendChild(meta);
      var actions=node('div','feature-toolbar'),open=node('button','btn primary',view==='photos'?'Preview':'Play');
      open.type='button';
      open.onclick=function(){playIndexedMedia(item,view,card,view==='music'?currentMusicQueue():null)};
      actions.appendChild(open);
      var dl=node('button','btn','Download');
      dl.type='button';
      dl.onclick=function(){downloadUrl(indexedUrl(item),item.name)};
      actions.appendChild(dl);
      var favorite=node('button','btn',favoriteSet.has(favoriteId)?'♥ Saved':'♡ Favorite');
      favorite.type='button';
      favorite.setAttribute('aria-pressed',favoriteSet.has(favoriteId)?'true':'false');
      favorite.onclick=function(){
        var saved=updateMediaFavorite(category,item);
        if(saved)favoriteSet.add(favoriteId);else favoriteSet.delete(favoriteId);
        favorite.textContent=saved?'♥ Saved':'♡ Favorite';
        favorite.setAttribute('aria-pressed',saved?'true':'false');
        refreshFavoriteFilter();
      };
      actions.appendChild(favorite);
      body.appendChild(actions);
      card.appendChild(body);
      grid.appendChild(card);
      if(view==='photos'&&grid.children.length<=12){
        var img=node('img','media-thumb');
        img.loading='lazy';
        img.alt=item.name;
        img.src=indexedUrl(item);
        img.onerror=function(){img.replaceWith(photoPreviewFallback(item.name))};
        card.insertBefore(img,body);
      }
    });
    offset+=items.length;
    if(!offset)status.textContent='No indexed media found. Run a media scan from Host status, then refresh.';
    else status.textContent=offset+' items loaded';
    refreshFavoriteFilter();
    loading=false;
    if(items.length===pageSize){more.hidden=false;more.disabled=false;more.textContent='Load more'}
    else more.remove();
  }).catch(function(e){
    if(request!==pageRequest)return;
    browserEvent('index_page_failed');
    loading=false;
    status.textContent=e.message||'Could not load media index.';
    more.hidden=false;
    more.disabled=false;
    more.textContent=offset?'Retry loading more':'Retry';
  });
}
more.onclick=loadNext;
loadNext();
}
function playIndexedMedia(item,view,card,queueOverride){
  browserEvent('media_play_requested');
  if(view==='music'){
    var queue=(queueOverride||localMusicQueue).slice();
    var index=queue.findIndex(function(track){return track.path===item.path&&(track.volume||'internal')===(item.volume||'internal')});
    if(index<0){queue=[{kind:'local',title:item.title||item.name,artist:item.artist||'Unknown artist',name:item.name,path:item.path,volume:item.volume}] ;index=0}
    startPlayerQueue(queue,index);
    return;
  }
  if(view==='videos'){openVideoPlayer(item);return}
  var old=card.querySelector('img.preview-full');
  if(old){old.remove();return}
  var image=node('img','media-thumb preview-full');
  image.alt=item.name;
  image.onerror=function(){image.replaceWith(photoPreviewFallback(item.name))};
  image.src=indexedUrl(item);
  card.insertBefore(image,card.firstChild);
}
function renderExplore(){
  var root=$('dynamicView'),toolbar=node('div','feature-toolbar'),download=node('button','btn','Download manager'),transfers=node('button','btn','Transfers'),drives=node('button','btn','Drives & storage'),settings=node('button','btn','Settings'),scan=node('button','btn primary','Scan all libraries'),status=node('span','status');
  download.type='button';transfers.type='button';drives.type='button';settings.type='button';scan.type='button';
  download.onclick=function(){switchView('downloads')};
  transfers.onclick=function(){switchView('transfers')};
  drives.onclick=function(){switchView('files')};
  settings.onclick=function(){switchView('settings')};
  scan.onclick=function(){
    scan.disabled=true;scan.textContent='Starting scan…';
    api('/api/index/scan',{method:'POST'}).then(function(r){return r.json()}).then(function(){
      status.textContent='Library scan started.';
      if(currentView==='explore')scan.textContent='Scan all libraries';
    }).catch(function(error){status.textContent=error.message||'Could not start the library scan.'})
      .finally(function(){scan.disabled=false});
  };
  toolbar.appendChild(download);toolbar.appendChild(transfers);toolbar.appendChild(drives);toolbar.appendChild(scan);toolbar.appendChild(settings);
  root.textContent='';
  root.appendChild(node('p','muted-copy','Choose a PocketLink library or tool. These destinations use the same Host APIs as the Flutter app where browser support is available.'));
  root.appendChild(toolbar);root.appendChild(status);
  var grid=node('div','explore-grid');
  var cards=[
    ['▧','Photos','Browse indexed pictures','photos'],
    ['♫','Music','Play your local music library','music'],
    ['✦','Discover','YouTube Music, moods and recommendations','discover'],
    ['▶','Videos','Watch indexed videos','videos'],
    ['▤','Documents','Find and preview documents','documents'],
    ['▦','Files','Browse and manage server folders','files'],
    ['⌕','Search','Search across indexed storage','search'],
    ['✧','Local AI','Chat with a model on this Host','ai'],
    ['↓','Downloads','Manage host-side URL downloads','downloads'],
    ['▣','WebDAV Hosting','Shared folders and access permissions','hosting-webdav'],
    ['↗','Application Deployment','Publish websites and applications','hosting-deployment'],
    ['⌘','Runtime Manager','Node.js, Python, Go, PHP, Bun and Deno','hosting-runtimes'],
    ['⚙','Build Pipelines','Builds, dependencies, logs and history','hosting-builds'],
    ['◎','Domain & HTTPS','Custom domains and TLS certificates','hosting-domains'],
    ['›_','SSH / SFTP','Isolated access and file transfers','hosting-ssh'],
    ['▤','Database Manager','SQLite and application data','hosting-database'],
    ['◷','Automation Manager','Scheduled jobs, webhooks and workers','hosting-automation'],
    ['⌁','Monitoring & Recovery','Health, limits, metrics and alerts','hosting-monitoring'],
    ['↻','Backup & Restore','Backups and deployment recovery','hosting-backups']
  ];
  cards.forEach(function(entry){
    var card=node('button','explore-card'),icon=node('span','explore-icon',entry[0]),body=node('span','');
    card.type='button';
    body.appendChild(node('strong','',entry[1]));
    body.appendChild(node('small','',entry[2]));
    card.appendChild(icon);card.appendChild(body);
    card.onclick=function(){switchView(entry[3])};
    grid.appendChild(card);
  });
  root.appendChild(grid);
}
function renderHostingFeature(featureId){
  var root=$('dynamicView');
  if(featureId==='webdav'){renderWebDavManagement(root);return}
  if(featureId==='deployment'){renderApplicationDeployment(root);return}
  if(featureId==='database'){renderLinuxDatabaseManagement(root);return}
  if(['runtimes','builds','domains','ssh','automation','monitoring','backups'].includes(featureId)){renderLinuxAgentManagement(root,featureId);return}
  var catalog={
    webdav:{title:'WebDAV Hosting',description:'Expose PocketLink storage through WebDAV. Android Host supports read access and optional write access for internal shared storage. Multiple independently permissioned shares are not currently available.',availability:'Android Host · current WebDAV controls are in Host Modules'},
    deployment:{title:'Application Deployment',description:'Android Host supports static website deployment from ZIP and public Git sources. The Linux Hosting Agent additionally supports dynamic application workloads and Git-based deployments.',availability:'Android: static sites · Linux: dynamic apps'},
    runtimes:{title:'Runtime Manager',description:'Manage supported runtime versions and application lifecycle for Node.js, Python, Go, PHP, Bun and Deno workloads.',availability:'Linux Hosting Agent required'},
    builds:{title:'Build Pipelines',description:'Run deployment builds, install dependencies, inspect build logs and review deployment history.',availability:'Linux Hosting Agent required'},
    domains:{title:'Domain & HTTPS Manager',description:'Configure custom domains, reverse proxy routing and TLS certificate lifecycle for hosted applications.',availability:'Linux Hosting Agent required'},
    ssh:{title:'SSH / SFTP Hosting',description:'Manage isolated application access, SSH keys and SFTP transfers. This is not unrestricted host shell access.',availability:'Linux Hosting Agent required'},
    database:{title:'Database Manager',description:'SQLite is available for local application data. Managed PostgreSQL and MySQL hosting are not currently provided.',availability:'SQLite available · PostgreSQL/MySQL not yet available'},
    automation:{title:'Automation Manager',description:'Manage scheduled jobs, deployment webhooks and background automation for hosted applications.',availability:'Linux Hosting Agent required'},
    monitoring:{title:'Monitoring & Recovery',description:'Inspect workload health, resource limits, metrics and alerts, and recover failed application workloads.',availability:'Linux Hosting Agent required'},
    backups:{title:'Backup & Restore',description:'Android Host supports backup and restore for deployed static sites. The Linux Hosting Agent provides application backup and restoration workflows.',availability:'Android: static-site backups · Linux: application backups'}
  };
  var item=catalog[featureId];
  if(!item){showError(new Error('This hosting feature is not available.'));return}
  root.textContent='';
  var back=node('button','btn quiet','← Back to Explore');
  back.type='button';back.onclick=function(){switchView('explore')};
  root.appendChild(back);
  var panel=node('section','card host-panel');
  panel.style.marginTop='14px';
  panel.appendChild(node('h2','',item.title));
  panel.appendChild(node('p','muted-copy',item.description));
  var availability=node('div','pill',item.availability);
  availability.style.marginTop='10px';
  panel.appendChild(availability);
  root.appendChild(panel);
}
function renderLinuxSftpManagement(root){
  root.textContent='';
  var panel=node('section','card host-panel'),head=node('div','ai-manager-head');
  head.appendChild(node('h2','','Linux SFTP hosting'));
  var refresh=node('button','btn quiet','Refresh');refresh.type='button';head.appendChild(refresh);panel.appendChild(head);
  var status=node('p','muted-copy','Loading SFTP service…'),connection=node('div','pill','Checking service');
  panel.appendChild(status);panel.appendChild(connection);
  var serviceAction=node('button','btn primary','Enable SFTP');serviceAction.type='button';serviceAction.disabled=true;
  panel.appendChild(serviceAction);
  panel.appendChild(node('p','muted-copy','SFTP accounts use isolated home directories. Read-only access is the default; writable access is granted per account. Passwords are shown only at creation and are not retrievable later.'));
  panel.appendChild(sectionTitle('Create SFTP account'));
  var form=node('form','web-settings-grid'),username=node('input'),password=node('input'),writableLabel=node('label','web-setting'),writable=node('input'),create=node('button','btn primary','Create account');
  username.required=true;username.minLength=3;username.maxLength=32;username.pattern='[a-z][a-z0-9_-]{2,31}';username.placeholder='Username';username.setAttribute('aria-label','SFTP username');
  password.type='password';password.required=true;password.minLength=16;password.maxLength=128;password.autocomplete='new-password';password.placeholder='Password (16–128 characters)';password.setAttribute('aria-label','SFTP password');
  writable.type='checkbox';writableLabel.appendChild(writable);writableLabel.appendChild(document.createTextNode(' Allow uploads and writes'));
  create.type='submit';form.appendChild(username);form.appendChild(password);form.appendChild(writableLabel);form.appendChild(create);panel.appendChild(form);
  panel.appendChild(sectionTitle('SFTP accounts'));
  var usersRoot=node('div','ai-model-list');panel.appendChild(usersRoot);root.appendChild(panel);
  var keyPanel=node('section','card host-panel');
  keyPanel.style.marginTop='14px';
  keyPanel.appendChild(sectionTitle('Application SSH terminal keys'));
  keyPanel.appendChild(node('p','muted-copy','Register public keys for isolated SSH terminal access to dynamic Linux-hosted applications. Private keys stay on your device. Static websites do not support SSH terminals.'));
  var keyStatus=node('p','muted-copy','Loading Linux applications…'),keyApps=node('div','ai-model-list');
  keyPanel.appendChild(keyStatus);keyPanel.appendChild(keyApps);root.appendChild(keyPanel);
  function loadApplicationKeys(){
    keyStatus.textContent='Loading Linux applications…';
    return api('/api/hosting-agent/proxy/apps').then(function(r){return r.json()}).then(function(data){
      var apps=data.items||[];keyApps.textContent='';
      var eligible=apps.filter(function(app){return app.runtime!=='static'&&/^[a-f0-9]{32}$/.test(String(app.id||''))});
      if(!eligible.length)keyApps.appendChild(node('p','muted-copy','No dynamic Linux applications are available for SSH terminal access.'));
      eligible.forEach(function(app){
        var appId=String(app.id),card=node('article','card host-panel');
        card.appendChild(node('strong','',app.name||app.slug||appId));
        var connection=node('p','muted-copy','Loading SSH connection details…');
        card.appendChild(connection);
        var list=node('div','ai-model-list');card.appendChild(list);
        var form=node('form','web-settings-grid'),publicKey=node('textarea'),add=node('button','btn primary','Add public key');
        publicKey.required=true;publicKey.maxLength=16384;publicKey.rows=3;
        publicKey.placeholder='ssh-ed25519 AAAA… comment';publicKey.setAttribute('aria-label','SSH public key');
        add.type='submit';form.appendChild(publicKey);form.appendChild(add);card.appendChild(form);
        function loadKeys(){
          return api('/api/hosting-agent/proxy/apps/'+appId+'/terminal/ssh-keys').then(function(r){return r.json()}).then(function(result){
            connection.textContent='SSH user: '+String(result.username||app.slug||'')+' · Port: '+String(result.port||8023);
            list.textContent='';var items=result.items||[];
            if(!items.length)list.appendChild(node('p','muted-copy','No SSH public keys registered.'));
            items.forEach(function(item){
              var row=node('div','card host-panel'),fingerprint=String(item.fingerprint||'');
              row.appendChild(node('strong','',String(item.key_type||'SSH key')));
              row.appendChild(node('p','muted-copy',fingerprint+' · Added '+String(item.created||'unknown')));
              var remove=node('button','btn quiet','Remove key');remove.type='button';
              remove.onclick=function(){
                if(!confirm('Remove this SSH public key from '+(app.name||app.slug)+'?'))return;
                remove.disabled=true;
                api('/api/hosting-agent/proxy/apps/'+appId+'/terminal/ssh-keys/'+String(item.id||''),{method:'DELETE'})
                  .then(loadKeys).catch(function(e){keyStatus.textContent=e.message||'Could not remove SSH key'}).finally(function(){remove.disabled=false});
              };
              row.appendChild(remove);list.appendChild(row);
            });
          });
        }
        form.onsubmit=function(event){
          event.preventDefault();if(!publicKey.value.trim())return;add.disabled=true;
          api('/api/hosting-agent/proxy/apps/'+appId+'/terminal/ssh-keys',{method:'POST',
            headers:{'Content-Type':'application/json'},body:JSON.stringify({public_key:publicKey.value.trim()})})
            .then(function(){publicKey.value='';keyStatus.textContent='SSH public key registered.';return loadKeys()})
            .catch(function(e){keyStatus.textContent=e.message||'Could not register SSH public key'})
            .finally(function(){add.disabled=false});
        };
        keyApps.appendChild(card);
        loadKeys().catch(function(e){connection.textContent=e.message||'SSH key management unavailable'});
      });
      keyStatus.textContent='SSH key management loaded.';
    }).catch(function(e){keyStatus.textContent=e.message||'Could not load Linux applications'});
  }
  var busy=false,currentEnabled=false;
  function load(){
    refresh.disabled=true;status.textContent='Loading SFTP service and accounts…';
    return Promise.all([
      api('/api/hosting-agent/proxy/sftp/status').then(function(r){return r.json()}),
      api('/api/hosting-agent/proxy/sftp/users').then(function(r){return r.json()})
    ]).then(function(values){
      var service=values[0]||{},users=values[1]&&values[1].items||[];
      currentEnabled=service.enabled===true||Number(service.enabled)===1;
      var listening=service.listening===true||Number(service.listening)===1;
      connection.textContent=(currentEnabled?'Enabled':'Disabled')+' · '+(listening?'Listening':'Not listening')+' · '+String(service.host||'Agent host')+':'+String(service.port||8022);
      serviceAction.textContent=currentEnabled?'Disable SFTP':'Enable SFTP';serviceAction.disabled=false;
      status.textContent='SFTP service status refreshed.';
      usersRoot.textContent='';
      if(!users.length)usersRoot.appendChild(node('p','muted-copy','No SFTP accounts have been created.'));
      users.forEach(function(user){
        var name=String(user.username||'');
        if(!/^[a-z][a-z0-9_-]{2,31}$/.test(name))return;
        var card=node('article','card host-panel');
        card.appendChild(node('strong','',name));
        card.appendChild(node('p','muted-copy',
          (user.enabled?'Enabled':'Disabled')+' · '+(user.writable?'Writable':'Read-only')+
          (user.key_auth_required?' · SSH key required':' · Password authentication')));
        var keyArea=node('div','ai-model-list'),keyTitle=node('strong','','SSH public keys');
        keyArea.appendChild(keyTitle);
        var keyList=node('div','ai-model-list'),keyMessage=node('p','muted-copy','Loading account keys…');
        keyArea.appendChild(keyMessage);keyArea.appendChild(keyList);
        var keyForm=node('form','web-settings-grid'),keyInput=node('textarea'),keyAdd=node('button','btn quiet','Add SSH key');
        keyInput.required=true;keyInput.maxLength=16384;keyInput.rows=2;
        keyInput.placeholder='ssh-ed25519 AAAA… comment';keyInput.setAttribute('aria-label','SFTP account SSH public key');
        keyAdd.type='submit';keyForm.appendChild(keyInput);keyForm.appendChild(keyAdd);keyArea.appendChild(keyForm);
        function loadUserKeys(){
          keyMessage.textContent='Loading account keys…';
          return api('/api/hosting-agent/proxy/sftp/users/'+encodeURIComponent(name)+'/keys')
            .then(function(r){return r.json()}).then(function(result){
              keyList.textContent='';var keys=result.items||[];
              if(!keys.length)keyList.appendChild(node('p','muted-copy',user.key_auth_required?'No SSH keys remain. Password authentication is still disabled; add a new key before disconnecting this account.':'No SSH keys registered. Password authentication is available.'));
              keys.forEach(function(key){
                var keyId=String(key.id||'');
                if(!/^[a-f0-9]{32}$/.test(keyId))return;
                var keyRow=node('div','card host-panel');
                keyRow.appendChild(node('strong','',String(key.key_type||'SSH key')));
                keyRow.appendChild(node('p','muted-copy',String(key.fingerprint||'')+' · Added '+String(key.created||'unknown')));
                var keyRemove=node('button','btn quiet','Remove key');keyRemove.type='button';
                keyRemove.onclick=function(){
                  if(!confirm(keys.length===1&&user.key_auth_required?'This is the last SSH key. Removing it leaves password authentication disabled and the account unable to authenticate until a new key is added. Continue?':'Remove this public key from SFTP account '+name+'?'))return;
                  keyRemove.disabled=true;
                  api('/api/hosting-agent/proxy/sftp/users/'+encodeURIComponent(name)+'/keys/'+keyId,{method:'DELETE'})
                    .then(loadUserKeys).catch(function(e){keyMessage.textContent=e.message||'Could not remove SSH key'})
                    .finally(function(){keyRemove.disabled=false});
                };
                keyRow.appendChild(keyRemove);keyList.appendChild(keyRow);
              });
              keyMessage.textContent=keys.length+' SSH key(s) registered.';
            }).catch(function(e){keyMessage.textContent=e.message||'Could not load account SSH keys'});
        }
        keyForm.onsubmit=function(event){
          event.preventDefault();var publicKey=keyInput.value.trim();if(!publicKey)return;
          keyAdd.disabled=true;
          api('/api/hosting-agent/proxy/sftp/users/'+encodeURIComponent(name)+'/keys',{method:'POST',
            headers:{'Content-Type':'application/json'},body:JSON.stringify({public_key:publicKey})})
            .then(function(){keyInput.value='';keyMessage.textContent='SSH public key added. Password authentication is disabled for this account.';return loadUserKeys()})
            .catch(function(e){keyMessage.textContent=e.message||'Could not add SSH public key'})
            .finally(function(){keyAdd.disabled=false});
        };
        card.appendChild(keyArea);loadUserKeys();
        var actions=node('div','ai-manager-actions');
        var access=node('button','btn quiet',user.enabled?'Disable account':'Enable account');access.type='button';
        access.onclick=function(){access.disabled=true;api('/api/hosting-agent/proxy/sftp/users/'+encodeURIComponent(name),{
          method:'PATCH',headers:{'Content-Type':'application/json'},body:JSON.stringify({enabled:!user.enabled})
        }).then(function(){return load()}).catch(function(e){status.textContent=e.message||'Could not update account'}).finally(function(){access.disabled=false})};
        var write=node('button','btn quiet',user.writable?'Make read-only':'Allow writes');write.type='button';
        write.onclick=function(){write.disabled=true;api('/api/hosting-agent/proxy/sftp/users/'+encodeURIComponent(name),{
          method:'PATCH',headers:{'Content-Type':'application/json'},body:JSON.stringify({writable:!user.writable})
        }).then(function(){return load()}).catch(function(e){status.textContent=e.message||'Could not update write access'}).finally(function(){write.disabled=false})};
        var remove=node('button','btn quiet','Delete');remove.type='button';
        remove.onclick=function(){if(!confirm('Delete SFTP account '+name+' and permanently remove its home directory and files?'))return;
          remove.disabled=true;api('/api/hosting-agent/proxy/sftp/users/'+encodeURIComponent(name),{method:'DELETE'})
            .then(function(){return load()}).catch(function(e){status.textContent=e.message||'Could not delete account'}).finally(function(){remove.disabled=false})};
        actions.appendChild(access);actions.appendChild(write);actions.appendChild(remove);card.appendChild(actions);usersRoot.appendChild(card);
      });
      loadApplicationKeys();
    }).catch(function(e){status.textContent=e.message||'Could not load SFTP service';connection.textContent='Agent unavailable'})
      .finally(function(){refresh.disabled=false});
  }
  refresh.onclick=load;
  serviceAction.onclick=function(){
    serviceAction.disabled=true;
    api('/api/hosting-agent/proxy/sftp/'+(currentEnabled?'disable':'enable'),{method:'POST'})
      .then(function(){return load()}).catch(function(e){status.textContent=e.message||'Could not change SFTP service state'}).finally(function(){serviceAction.disabled=false});
  };
  form.onsubmit=function(event){
    event.preventDefault();if(busy)return;busy=true;create.disabled=true;
    api('/api/hosting-agent/proxy/sftp/users',{method:'POST',headers:{'Content-Type':'application/json'},
      body:JSON.stringify({username:username.value.trim(),password:password.value,writable:writable.checked})})
      .then(function(){username.value='';password.value='';writable.checked=false;status.textContent='SFTP account created.';return load()})
      .catch(function(e){status.textContent=e.message||'Could not create SFTP account'})
      .finally(function(){busy=false;create.disabled=false});
  };
  load();
}
function renderLinuxBackupManagement(root){
  root.textContent='';
  var panel=node('section','card host-panel'),head=node('div','ai-manager-head');
  head.appendChild(node('h2','','Application backup and restore'));
  var refresh=node('button','btn quiet','Refresh');refresh.type='button';head.appendChild(refresh);panel.appendChild(head);
  var status=node('p','muted-copy','Checking Linux Hosting Agent connection…');
  panel.appendChild(status);
  panel.appendChild(node('p','muted-copy','Backups include application metadata, deployment history, workload data and encrypted application secrets. Stop dynamic workloads before creating a backup. Restores never overwrite an existing app; restored dynamic workloads remain stopped and scheduled jobs are disabled.'));
  panel.appendChild(sectionTitle('Restore a PocketLink backup'));
  var restoreForm=node('form','web-settings-grid'),fileInput=node('input'),restoreButton=node('button','btn primary','Restore backup');
  fileInput.type='file';fileInput.accept='.zip,application/zip';fileInput.required=true;fileInput.setAttribute('aria-label','PocketLink application backup ZIP');
  restoreButton.type='submit';restoreForm.appendChild(fileInput);restoreForm.appendChild(restoreButton);panel.appendChild(restoreForm);
  panel.appendChild(sectionTitle('Linux-hosted applications'));
  var appsRoot=node('div','ai-model-list');panel.appendChild(appsRoot);root.appendChild(panel);
  var busy=false;
  function load(){
    refresh.disabled=true;status.textContent='Loading Agent connection…';appsRoot.textContent='';
    return api('/api/hosting-agent/connection').then(function(r){return r.json()}).then(function(connection){
      if(!connection.connected){
        status.textContent='Connect a Linux Hosting Agent before creating or restoring application backups.';
        var connect=node('button','btn primary','Open Runtime Manager to connect');connect.type='button';
        connect.onclick=function(){switchView('runtimes')};appsRoot.appendChild(connect);return;
      }
      status.textContent='Loading applications…';
      return api('/api/hosting-agent/proxy/apps').then(function(r){return r.json()}).then(function(data){
        var items=data.items||[];
        if(!items.length)appsRoot.appendChild(node('p','muted-copy','No Linux-hosted applications are registered yet.'));
        items.forEach(function(app){
          var appId=String(app.id||'');
          if(!/^[a-f0-9]{32}$/.test(appId))return;
          var card=node('article','card host-panel');
          card.appendChild(node('strong','',app.name||app.slug||'Unnamed application'));
          card.appendChild(node('p','muted-copy',String(app.runtime||'unknown')+' · '+String(app.state||'unknown')));
          var download=node('button','btn quiet','Download backup');download.type='button';
          download.onclick=function(){
            download.disabled=true;status.textContent='Preparing backup…';
            api('/api/hosting-agent/proxy/apps/'+appId+'/backup').then(function(r){return r.blob()}).then(function(blob){
              var url=URL.createObjectURL(blob),link=document.createElement('a');
              link.href=url;link.download='pocketlink-'+appId+'-backup.zip';document.body.appendChild(link);link.click();link.remove();
              setTimeout(function(){URL.revokeObjectURL(url)},60000);status.textContent='Backup download started.';
            }).catch(function(e){status.textContent=e.message||'Could not download application backup'})
              .finally(function(){download.disabled=false});
          };
          card.appendChild(download);appsRoot.appendChild(card);
        });
        status.textContent='Backup manager ready · '+items.length+' application(s).';
      });
    }).catch(function(e){status.textContent=e.message||'Could not load backup manager'});
  }
  refresh.onclick=load;
  restoreForm.onsubmit=function(event){
    event.preventDefault();if(busy)return;
    var file=fileInput.files&&fileInput.files[0];if(!file)return;
    if(file.size<=0||file.size>1024*1024*1024){status.textContent='Choose a non-empty ZIP backup no larger than 1 GiB.';return}
    if(!/\.zip$/i.test(file.name)){status.textContent='Choose a PocketLink .zip backup.';return}
    if(!confirm('Restore this backup as a new application? Existing applications and files will not be overwritten. Dynamic workloads remain stopped after restore.'))return;
    busy=true;restoreButton.disabled=true;status.textContent='Uploading and validating backup…';
    var data=new FormData();data.append('file',file,file.name);
    api('/api/hosting-agent/proxy/apps/restore',{method:'POST',body:data})
      .then(function(r){return r.json()})
      .then(function(result){fileInput.value='';var app=result.application||{};status.textContent='Restored '+(app.name||app.slug||'application')+'.';return load()})
      .catch(function(e){status.textContent=e.message||'Could not restore application backup'})
      .finally(function(){busy=false;restoreButton.disabled=false});
  };
  load();
}
function renderLinuxAutomationManagement(root){
  root.textContent='';
  var panel=node('section','card host-panel');
  panel.appendChild(node('h2','','GitHub deployment webhooks'));
  panel.appendChild(node('p','muted-copy','Configure a GitHub push webhook for a Linux-hosted application. The signing secret is shown only once after configuration. Copy it into the GitHub repository webhook settings and select the push event.'));
  var status=node('p','muted-copy','Loading Linux applications…'),appSelect=node('select','field-input');
  appSelect.setAttribute('aria-label','Linux-hosted application');
  var repo=node('input','field-input'),branch=node('input','field-input'),save=node('button','btn primary','Configure webhook');
  repo.type='url';repo.required=true;repo.placeholder='https://github.com/owner/repository';repo.maxLength=300;
  branch.required=true;branch.value='main';branch.placeholder='Branch (main)';branch.maxLength=128;
  save.type='button';
  var form=node('div','web-settings-grid');form.appendChild(appSelect);form.appendChild(repo);form.appendChild(branch);form.appendChild(save);
  var details=node('div','ai-model-list'),webhookUrl=node('input','field-input'),copyUrl=node('button','btn quiet','Copy webhook URL');
  webhookUrl.readOnly=true;webhookUrl.hidden=true;copyUrl.type='button';copyUrl.hidden=true;
  var secretBox=node('textarea','field-input'),secretLabel=node('label','','Webhook signing secret — copy now');
  secretBox.readOnly=true;secretBox.rows=2;secretBox.hidden=true;secretLabel.hidden=true;
  var copy=node('button','btn quiet','Copy secret');copy.type='button';copy.hidden=true;
  var remove=node('button','btn quiet','Remove webhook');remove.type='button';remove.hidden=true;
  panel.appendChild(status);panel.appendChild(form);panel.appendChild(webhookUrl);panel.appendChild(copyUrl);panel.appendChild(secretLabel);panel.appendChild(secretBox);panel.appendChild(copy);panel.appendChild(remove);
  panel.appendChild(node('h3','','Recent deliveries'));
  var deliveries=node('div','ai-model-list');panel.appendChild(deliveries);root.appendChild(panel);
  var schedulesPanel=node('section','card host-panel');
  schedulesPanel.appendChild(node('h2','','Scheduled application actions'));
  schedulesPanel.appendChild(node('p','muted-copy','Create recurring start, stop or restart actions for dynamic Linux workloads. Intervals must be between 5 minutes and 30 days. Static websites do not support process schedules.'));
  var scheduleAction=node('select','field-input'),scheduleInterval=node('input','field-input'),scheduleCreate=node('button','btn primary','Add schedule'),scheduleStatus=node('p','muted-copy','Select an application to manage its schedules.'),scheduleList=node('div','ai-model-list');
  [['restart','Restart'],['start','Start'],['stop','Stop']].forEach(function(item){var option=document.createElement('option');option.value=item[0];option.textContent=item[1];scheduleAction.appendChild(option)});
  scheduleInterval.type='number';scheduleInterval.min='5';scheduleInterval.max='43200';scheduleInterval.step='1';scheduleInterval.value='60';scheduleInterval.setAttribute('aria-label','Interval in minutes');
  scheduleCreate.type='button';
  var scheduleForm=node('div','web-settings-grid');scheduleForm.appendChild(scheduleAction);scheduleForm.appendChild(scheduleInterval);scheduleForm.appendChild(scheduleCreate);
  schedulesPanel.appendChild(scheduleForm);schedulesPanel.appendChild(scheduleStatus);schedulesPanel.appendChild(scheduleList);root.appendChild(schedulesPanel);
  var secretsPanel=node('section','card host-panel');
  secretsPanel.appendChild(node('h2','','Application environment secrets'));
  secretsPanel.appendChild(node('p','muted-copy','Store encrypted environment values for Linux workloads. Secret values are write-only: existing values cannot be viewed or retrieved. Updating a name replaces its value.'));
  var secretName=node('input','field-input'),secretValue=node('input','field-input'),secretSave=node('button','btn primary','Save secret'),secretStatus=node('p','muted-copy','Select an application to manage its secrets.'),secretList=node('div','ai-model-list');
  secretName.placeholder='ENVIRONMENT_VARIABLE';secretName.maxLength=128;secretName.autocomplete='off';secretName.setAttribute('aria-label','Environment variable name');
  secretValue.type='password';secretValue.placeholder='Secret value';secretValue.maxLength=16384;secretValue.autocomplete='new-password';secretValue.setAttribute('aria-label','Secret value');
  secretSave.type='button';
  var secretForm=node('div','web-settings-grid');secretForm.appendChild(secretName);secretForm.appendChild(secretValue);secretForm.appendChild(secretSave);
  secretsPanel.appendChild(secretForm);secretsPanel.appendChild(secretStatus);secretsPanel.appendChild(secretList);root.appendChild(secretsPanel);
  function loadSecrets(){
    if(!selected)return;
    secretStatus.textContent='Loading secret names…';secretList.textContent='';
    api('/api/hosting-agent/proxy/apps/'+selected+'/secrets').then(function(r){return r.json()}).then(function(data){
      var items=data.items||[];
      items.forEach(function(item){
        var row=node('div','kv'),name=node('strong','',String(item.name||'')),removeSecret=node('button','btn danger','Delete');
        removeSecret.type='button';row.appendChild(name);row.appendChild(removeSecret);secretList.appendChild(row);
        removeSecret.onclick=function(){if(!confirm('Delete environment secret '+item.name+'? The running workload may need a restart to apply the change.'))return;removeSecret.disabled=true;api('/api/hosting-agent/proxy/apps/'+selected+'/secrets/'+encodeURIComponent(item.name),{method:'DELETE'}).then(function(){loadSecrets()}).catch(function(e){secretStatus.textContent=e.message||'Could not delete secret'}).finally(function(){removeSecret.disabled=false})};
      });
      if(!items.length)secretList.appendChild(node('p','muted-copy','No environment secrets stored.'));
      secretStatus.textContent=items.length+' secret name(s) stored. Values are never returned by the Agent.';
    }).catch(function(e){secretStatus.textContent=e.message||'Could not load environment secrets'});
  }
  secretSave.onclick=function(){
    var name=secretName.value.trim(),value=secretValue.value;
    if(!selected){secretStatus.textContent='Select an application first.';return}
    if(!/^[A-Z_][A-Z0-9_]{0,127}$/.test(name)){secretStatus.textContent='Use an uppercase environment name: A–Z, 0–9 and underscore; it must start with a letter or underscore.';return}
    if(!value||value.length>16384||/[\r\n\0]/.test(value)){secretStatus.textContent='Enter a secret of at most 16 KiB without newline or NUL characters.';return}
    secretSave.disabled=true;secretStatus.textContent='Encrypting and storing secret…';
    api('/api/hosting-agent/proxy/apps/'+selected+'/secrets',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({name:name,value:value})})
      .then(function(){secretValue.value='';secretName.value='';secretStatus.textContent='Secret stored. Its value will not be shown again.';loadSecrets()})
      .catch(function(e){secretStatus.textContent=e.message||'Could not store secret'})
      .finally(function(){secretSave.disabled=false});
  };
  function loadSchedules(){
    if(!selected)return;
    scheduleStatus.textContent='Loading scheduled actions…';scheduleList.textContent='';
    api('/api/hosting-agent/proxy/apps/'+selected+'/schedules').then(function(r){return r.json()}).then(function(data){
      var items=data.items||[];
      items.forEach(function(item){
        var row=node('article','card host-panel'),heading=node('strong','',String(item.action||'').toUpperCase()+' · every '+Math.round(Number(item.interval_seconds||0)/60)+' min');
        row.appendChild(heading);
        row.appendChild(node('p','muted-copy','Status: '+String(item.last_status||'pending')+' · Next run: '+(item.next_run?new Date(Number(item.next_run)*1000).toLocaleString():'Not scheduled')));
        if(item.last_run)row.appendChild(node('p','muted-copy','Last run: '+new Date(Number(item.last_run)*1000).toLocaleString()));
        if(item.last_error)row.appendChild(node('p','status error',String(item.last_error)));
        var toggle=node('button','btn quiet',item.enabled?'Disable':'Enable'),removeSchedule=node('button','btn danger','Delete');
        toggle.type='button';removeSchedule.type='button';
        toggle.onclick=function(){toggle.disabled=true;api('/api/hosting-agent/proxy/apps/'+selected+'/schedules/'+item.id,{method:'PATCH',headers:{'Content-Type':'application/json'},body:JSON.stringify({enabled:!item.enabled})}).then(function(){loadSchedules()}).catch(function(e){scheduleStatus.textContent=e.message||'Could not update schedule'}).finally(function(){toggle.disabled=false})};
        removeSchedule.onclick=function(){if(!confirm('Delete this recurring application action?'))return;removeSchedule.disabled=true;api('/api/hosting-agent/proxy/apps/'+selected+'/schedules/'+item.id,{method:'DELETE'}).then(function(){loadSchedules()}).catch(function(e){scheduleStatus.textContent=e.message||'Could not delete schedule'}).finally(function(){removeSchedule.disabled=false})};
        row.appendChild(toggle);row.appendChild(removeSchedule);scheduleList.appendChild(row);
      });
      if(!items.length)scheduleList.appendChild(node('p','muted-copy','No scheduled actions for this application.'));
      scheduleStatus.textContent=items.length+' scheduled action(s).';
    }).catch(function(e){scheduleStatus.textContent=e.message||'Could not load scheduled actions'});
  }
  scheduleCreate.onclick=function(){
    var minutes=Number(scheduleInterval.value);
    if(!selected){scheduleStatus.textContent='Select an application first.';return}
    if(!Number.isInteger(minutes)||minutes<5||minutes>43200){scheduleStatus.textContent='Choose an interval from 5 to 43200 minutes.';return}
    scheduleCreate.disabled=true;scheduleStatus.textContent='Creating scheduled action…';
    api('/api/hosting-agent/proxy/apps/'+selected+'/schedules',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({action:scheduleAction.value,interval_seconds:minutes*60})})
      .then(function(){scheduleStatus.textContent='Scheduled action created.';loadSchedules()})
      .catch(function(e){scheduleStatus.textContent=e.message||'Could not create schedule'})
      .finally(function(){scheduleCreate.disabled=false});
  };
  var selected=null,apps=[],selectedRuntime='';
  function updateScheduleAvailability(){var isStatic=selectedRuntime==='static';scheduleCreate.disabled=isStatic;scheduleStatus.textContent=isStatic?'Scheduled process actions are unavailable for static websites.':'Create recurring start, stop or restart actions for this workload.'}
  function updateSecretAvailability(){var isStatic=selectedRuntime==='static';secretSave.disabled=isStatic;secretStatus.textContent=isStatic?'Static websites do not receive process environment variables.':'Environment secrets are encrypted and write-only.'}
  function apiUrl(suffix){return '/api/hosting-agent/proxy/apps/'+selected+'/webhook'+(suffix||'')}
  function loadWebhook(){
    if(!selected)return;
    status.textContent='Loading webhook configuration…';details.textContent='';
    api(apiUrl()).then(function(r){return r.json()}).then(function(data){
      repo.value=data.repository?'https://github.com/'+data.repository:'';branch.value=data.branch||'main';
      webhookUrl.value=data.webhook_url||'';webhookUrl.hidden=!data.configured;copyUrl.hidden=!data.configured;
      remove.hidden=!data.configured;
      deliveries.textContent='';
      (data.deliveries||[]).forEach(function(item){
        var row=node('article','card host-panel');
        row.appendChild(node('strong','',String(item.status||'unknown').toUpperCase()));
        row.appendChild(node('p','muted-copy',String(item.repository||'')+' · '+String(item.branch||'')+' · '+String(item.error||'')));
        deliveries.appendChild(row);
      });
      if(!(data.deliveries||[]).length)deliveries.appendChild(node('p','muted-copy','No webhook deliveries recorded.'));
      status.textContent=data.configured?'Webhook configured for '+data.repository+' ('+data.branch+').':'No webhook configured for this application.';
    }).catch(function(e){status.textContent=e.message||'Could not load webhook configuration'});
  }
  appSelect.onchange=function(){selected=appSelect.value;var app=apps.find(function(item){return String(item.id||'')===selected});selectedRuntime=app?String(app.runtime||''):'';secretBox.hidden=true;secretLabel.hidden=true;copy.hidden=true;updateScheduleAvailability();updateSecretAvailability();loadWebhook();loadSchedules();loadSecrets()};
  save.onclick=function(){
    if(!selected){status.textContent='Select an application first.';return}
    save.disabled=true;status.textContent='Configuring GitHub webhook…';
    api(apiUrl()).then(function(){return api(apiUrl(),{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({repository_url:repo.value.trim(),branch:branch.value.trim()})})})
      .then(function(r){return r.json()}).then(function(data){
        secretBox.value=data.secret||'';secretBox.hidden=false;secretLabel.hidden=false;copy.hidden=false;
        status.textContent='Webhook configured. Copy the secret now; it cannot be retrieved again.';
        return loadWebhook();
      }).catch(function(e){status.textContent=e.message||'Could not configure webhook'})
      .finally(function(){save.disabled=false});
  };
  copy.onclick=function(){secretBox.focus();secretBox.select();try{document.execCommand('copy');status.textContent='Webhook secret copied.'}catch(e){status.textContent='Select and copy the secret manually.'}};
  copyUrl.onclick=function(){webhookUrl.focus();webhookUrl.select();try{document.execCommand('copy');status.textContent='Webhook URL copied.'}catch(e){status.textContent='Select and copy the webhook URL manually.'}};
  remove.onclick=function(){
    if(!selected||!confirm('Remove the GitHub webhook and its delivery history for this application?'))return;
    remove.disabled=true;
    api(apiUrl(),{method:'DELETE'}).then(function(){status.textContent='Webhook removed.';secretBox.value='';secretBox.hidden=true;secretLabel.hidden=true;copy.hidden=true;return loadWebhook()})
      .catch(function(e){status.textContent=e.message||'Could not remove webhook'}).finally(function(){remove.disabled=false});
  };
  api('/api/hosting-agent/proxy/apps').then(function(r){return r.json()}).then(function(data){
    apps=data.items||[];appSelect.textContent='';
    apps.forEach(function(app){var o=document.createElement('option');o.value=String(app.id||'');o.textContent=app.name||app.slug||app.id;appSelect.appendChild(o)});
    selected=appSelect.value;
    if(!selected){status.textContent='No Linux-hosted applications are available.';scheduleCreate.disabled=true;return}
    var app=apps.find(function(item){return String(item.id||'')===selected});selectedRuntime=app?String(app.runtime||''):'';updateScheduleAvailability();updateSecretAvailability();
    loadWebhook();loadSchedules();loadSecrets();
  }).catch(function(e){status.textContent=e.message||'Could not load Linux applications'});
}
function renderLinuxDatabaseManagement(root){
  root.textContent='';
  var panel=node('section','card host-panel'),head=node('div','ai-manager-head');
  head.appendChild(node('h2','','Application SQLite databases'));
  var refresh=node('button','btn quiet','Refresh');refresh.type='button';head.appendChild(refresh);panel.appendChild(head);
  panel.appendChild(node('p','muted-copy','Each dynamic Linux-hosted application has an isolated persistent database directory. Create or remove SQLite files here; connect to them from the application using its persistent data directory. Stop the application before deleting a database.'));
  var appSelect=node('select'),status=node('p','muted-copy','Loading Linux applications…'),form=node('form','web-settings-grid'),name=node('input'),create=node('button','btn primary','Create SQLite database'),list=node('div','ai-model-list');
  appSelect.setAttribute('aria-label','Application');
  name.placeholder='Database name (for example appdata)';name.required=true;name.maxLength=48;name.pattern='[a-z][a-z0-9_-]{0,47}';name.setAttribute('aria-label','Database name');
  create.type='submit';form.appendChild(name);form.appendChild(create);
  panel.appendChild(appSelect);panel.appendChild(form);panel.appendChild(status);panel.appendChild(list);root.appendChild(panel);
  var apps=[];
  function selected(){return apps.find(function(item){return String(item.id||'')===appSelect.value})}
  function loadDatabases(){
    var app=selected();list.textContent='';if(!app){status.textContent='No dynamic Linux-hosted applications are available.';form.hidden=true;return}
    form.hidden=false;status.textContent='Loading databases…';
    api('/api/hosting-agent/proxy/apps/'+encodeURIComponent(app.id)+'/databases').then(function(r){return r.json()}).then(function(data){
      status.textContent=(data.items||[]).length+' SQLite database(s).';
      (data.items||[]).forEach(function(db){
        var row=node('div','ai-model-row'),meta=node('div','ai-model-meta'),title=node('strong','',db.name+'.sqlite3'),detail=node('small','muted-copy',String(db.size_bytes||0)+' bytes · updated '+new Date((db.updated_at||0)*1000).toLocaleString()),remove=node('button','btn quiet','Delete');
        meta.appendChild(title);meta.appendChild(detail);row.appendChild(meta);remove.type='button';remove.onclick=function(){
          if(!confirm('Delete '+db.name+'.sqlite3? Stop the application first. This permanently removes the database file.'))return;
          remove.disabled=true;api('/api/hosting-agent/proxy/apps/'+encodeURIComponent(app.id)+'/databases/'+encodeURIComponent(db.name),{method:'DELETE'}).then(function(){status.textContent='Database deleted.';loadDatabases()}).catch(function(e){status.textContent=e.message||'Could not delete database'}).finally(function(){remove.disabled=false});
        };
        row.appendChild(remove);
        var queryButton=node('button','btn quiet','Query');queryButton.type='button';
        var queryPanel=node('div','web-settings-grid');queryPanel.style.display='none';
        var sql=node('textarea'),runQuery=node('button','btn primary','Run read-only query'),queryResult=node('div','ai-model-list');
        sql.rows=4;sql.maxLength=4096;sql.value='SELECT name FROM sqlite_master WHERE type = \'table\' ORDER BY name';sql.setAttribute('aria-label','Read-only SQL query');
        runQuery.type='button';queryPanel.appendChild(sql);queryPanel.appendChild(runQuery);queryPanel.appendChild(queryResult);
        queryButton.onclick=function(){queryPanel.style.display=queryPanel.style.display==='none'?'grid':'none'};
        runQuery.onclick=function(){
          if(!sql.value.trim())return;
          runQuery.disabled=true;queryResult.textContent='Running read-only query…';
          api('/api/hosting-agent/proxy/apps/'+encodeURIComponent(app.id)+'/databases/'+encodeURIComponent(db.name)+'/query',{
            method:'POST',headers:{'Content-Type':'application/json'},
            body:JSON.stringify({query:sql.value,max_rows:100})
          }).then(function(r){return r.json()}).then(function(result){
            queryResult.textContent='';
            var table=document.createElement('table');table.className='data-table';
            var header=document.createElement('tr');
            (result.columns||[]).forEach(function(column){var cell=document.createElement('th');cell.textContent=String(column);header.appendChild(cell)});
            table.appendChild(header);
            (result.rows||[]).forEach(function(values){
              var tr=document.createElement('tr');
              values.forEach(function(value){var td=document.createElement('td');td.textContent=value===null?'NULL':typeof value==='object'?JSON.stringify(value):String(value);tr.appendChild(td)});
              table.appendChild(tr);
            });
            queryResult.appendChild(table);
            queryResult.appendChild(node('small','muted-copy',String(result.row_count||0)+' row(s)'+(result.truncated?' · showing first 100':'')+'.'));
          }).catch(function(e){queryResult.textContent=e.message||'Read-only query failed'}).finally(function(){runQuery.disabled=false});
        };
        var schemaButton=node('button','btn quiet','Schema');schemaButton.type='button';
        var schemaPanel=node('div','ai-model-list');schemaPanel.style.display='none';
        schemaButton.onclick=function(){
          if(schemaPanel.style.display!=='none'){schemaPanel.style.display='none';return}
          schemaPanel.style.display='grid';schemaPanel.textContent='Loading table schema…';
          api('/api/hosting-agent/proxy/apps/'+encodeURIComponent(app.id)+'/databases/'+encodeURIComponent(db.name)+'/schema')
            .then(function(r){return r.json()}).then(function(result){
              schemaPanel.textContent='';
              (result.tables||[]).forEach(function(tableInfo){
                var section=document.createElement('details');section.className='ai-model-row';
                var summary=document.createElement('summary');summary.textContent=tableInfo.name+' · '+(tableInfo.columns||[]).length+' column(s)';
                section.appendChild(summary);
                var table=document.createElement('table');table.className='data-table';
                var header=document.createElement('tr');
                ['Column','Type','Constraints','Default'].forEach(function(label){var th=document.createElement('th');th.textContent=label;header.appendChild(th)});
                table.appendChild(header);
                (tableInfo.columns||[]).forEach(function(column){
                  var tr=document.createElement('tr');
                  var nameCell=document.createElement('td');nameCell.textContent=String(column.name||'');tr.appendChild(nameCell);
                  var typeCell=document.createElement('td');typeCell.textContent=String(column.type||'');tr.appendChild(typeCell);
                  var constraints=[];if(column.primary_key)constraints.push('Primary key');if(column.not_null)constraints.push('Not null');
                  var constraintsCell=document.createElement('td');constraintsCell.textContent=constraints.join(', ')||'—';tr.appendChild(constraintsCell);
                  var defaultCell=document.createElement('td');defaultCell.textContent=column.default===null?'—':String(column.default);tr.appendChild(defaultCell);
                  table.appendChild(tr);
                });
                section.appendChild(table);
                if(tableInfo.columns_truncated)section.appendChild(node('small','muted-copy','Column list capped at 200.'));
                schemaPanel.appendChild(section);
              });
              if(!(result.tables||[]).length)schemaPanel.appendChild(node('p','muted-copy','No user tables found.'));
              if(result.truncated)schemaPanel.appendChild(node('small','muted-copy','Table list capped at 100.'));
            }).catch(function(e){schemaPanel.textContent=e.message||'Could not inspect database schema'});
        };
        row.appendChild(queryButton);row.appendChild(queryPanel);row.appendChild(schemaButton);row.appendChild(schemaPanel);list.appendChild(row);
      });
      if(!(data.items||[]).length)list.appendChild(node('p','muted-copy','No databases created yet.'));
    }).catch(function(e){status.textContent=e.message||'Could not load application databases'});
  }
  function loadApps(){
    api('/api/hosting-agent/proxy/apps').then(function(r){return r.json()}).then(function(data){
      apps=(data.items||[]).filter(function(app){return app.runtime&&app.runtime!=='static'});appSelect.textContent='';
      apps.forEach(function(app){var option=document.createElement('option');option.value=String(app.id);option.textContent=app.name||app.slug||app.id;appSelect.appendChild(option)});
      loadDatabases();
    }).catch(function(e){status.textContent=e.message||'Could not load Linux applications'});
  }
  appSelect.onchange=loadDatabases;refresh.onclick=loadApps;
  form.onsubmit=function(event){
    event.preventDefault();var app=selected();if(!app||!name.reportValidity())return;
    create.disabled=true;api('/api/hosting-agent/proxy/apps/'+encodeURIComponent(app.id)+'/databases',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({name:name.value.trim()})})
      .then(function(){name.value='';status.textContent='SQLite database created.';loadDatabases()})
      .catch(function(e){status.textContent=e.message||'Could not create database'}).finally(function(){create.disabled=false});
  };
  loadApps();
}
function renderLinuxAgentManagement(root,featureId){
  if(featureId==='ssh'){renderLinuxSftpManagement(root);return}
  if(featureId==='backups'){renderLinuxBackupManagement(root);return}
  if(featureId==='automation'){renderLinuxAutomationManagement(root);return}
  root.textContent='';
  var panel=node('section','card host-panel'),head=node('div','ai-manager-head');
  head.appendChild(node('h2','','Linux Hosting Agent connection'));
  var refresh=node('button','btn quiet','Refresh');refresh.type='button';head.appendChild(refresh);panel.appendChild(head);
  var status=node('p','muted-copy','Checking Agent connection…');
  var endpointLabel=node('div','pill','Not connected');
  panel.appendChild(status);panel.appendChild(endpointLabel);
  var form=node('form','web-settings-grid'),endpoint=node('input'),token=node('input'),connect=node('button','btn primary','Connect Agent');
  endpoint.type='url';endpoint.required=true;endpoint.placeholder='https://your-agent.example.ts.net';endpoint.setAttribute('aria-label','Linux Hosting Agent HTTPS endpoint');
  token.type='password';token.required=true;token.autocomplete='new-password';token.placeholder='Agent bearer token';token.setAttribute('aria-label','Linux Hosting Agent bearer token');
  connect.type='submit';form.appendChild(endpoint);form.appendChild(token);form.appendChild(connect);
  panel.appendChild(form);
  var actions=node('div','ai-manager-actions'),disconnect=node('button','btn quiet','Disconnect Agent');
  disconnect.type='button';disconnect.disabled=true;actions.appendChild(disconnect);panel.appendChild(actions);
  panel.appendChild(node('p','muted-copy','The bearer token is sent once to this authenticated Host and encrypted with Android Keystore. It is never stored in browser storage or returned by the Host API. The browser interface supports application creation, GitHub deployments, workload lifecycle actions, logs, and selected hosting operations through an authenticated, allowlisted Host proxy.'));
  var capabilities=node('div','ai-runtime-grid'),apps=node('div','ai-model-list');
  var createTitle=sectionTitle('Create a Linux-hosted application');
  var createForm=node('form','web-settings-grid');
  var appName=node('input'),appSlug=node('input'),runtime=node('select'),createButton=node('button','btn primary','Create application');
  appName.placeholder='Application name';appName.required=true;appName.maxLength=100;appName.setAttribute('aria-label','Application name');
  appSlug.placeholder='URL slug';appSlug.required=true;appSlug.maxLength=63;appSlug.pattern='[a-z0-9]+(-[a-z0-9]+)*';appSlug.setAttribute('aria-label','Application URL slug');
  [['static','Static website'],['node','Node.js'],['python','Python'],['go','Go'],['php','PHP'],['bun','Bun'],['deno','Deno']].forEach(function(option){
    var item=document.createElement('option');item.value=option[0];item.textContent=option[1];runtime.appendChild(item);
  });
  runtime.setAttribute('aria-label','Application runtime');createButton.type='submit';
  createForm.appendChild(appName);createForm.appendChild(appSlug);createForm.appendChild(runtime);createForm.appendChild(createButton);
  panel.appendChild(createTitle);panel.appendChild(createForm);
  panel.appendChild(sectionTitle('Agent capabilities'));panel.appendChild(capabilities);
  panel.appendChild(sectionTitle('Linux-hosted applications'));panel.appendChild(apps);
  root.appendChild(panel);
  var busy=false;
  createForm.onsubmit=function(event){
    event.preventDefault();if(busy)return;busy=true;createButton.disabled=true;status.textContent='Creating application…';
    api('/api/hosting-agent/proxy/apps',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({name:appName.value.trim(),slug:appSlug.value.trim(),runtime:runtime.value,kind:'website'})})
      .then(function(r){return r.json()}).then(function(data){appName.value='';appSlug.value='';status.textContent='Application created: '+((data.app&&data.app.name)||'new application');return load()})
      .catch(function(error){status.textContent=error.message||'Could not create application'})
      .finally(function(){busy=false;createButton.disabled=false});
  };
  function stat(label,value){var item=node('div','ai-runtime-stat');item.appendChild(node('small','',label));item.appendChild(node('strong','',value==null||value===''?'Unavailable':String(value)));capabilities.appendChild(item)}
  function load(){
    refresh.disabled=true;status.textContent='Checking Agent connection…';
    return api('/api/hosting-agent/connection').then(function(r){return r.json()}).then(function(connection){
      endpointLabel.textContent=connection.connected?'Connected · '+connection.endpoint:'Not connected';
      disconnect.disabled=!connection.connected;
      if(!connection.connected){status.textContent='Connect a Linux Hosting Agent to view its capabilities and applications.';capabilities.textContent='';apps.textContent='';return}
      status.textContent='Loading Agent inventory…';
      return Promise.all([
        api('/api/hosting-agent/proxy/capabilities').then(function(r){return r.json()}),
        api('/api/hosting-agent/proxy/apps').then(function(r){return r.json()})
      ]).then(function(values){
        var manifest=values[0]||{},inventory=values[1]||{},items=inventory.items||[];
        capabilities.textContent='';
        stat('Agent','Online');stat('Schema',manifest.schema_version||'Available');
        stat('Capabilities',Array.isArray(manifest.capabilities)?manifest.capabilities.length:'Reported');
        stat('Applications',items.length);
        apps.textContent='';
        if(!items.length)apps.appendChild(node('p','muted-copy','No Linux-hosted applications are registered.'));
        items.forEach(function(app){
          var card=node('article','card host-panel');
          var appId=String(app.id||'');
          card.appendChild(node('strong','',app.name||app.slug||'Unnamed application'));
          var state=node('p','muted-copy',(app.slug||'')+' · '+String(app.runtime||'unknown')+' · '+String(app.state||'unknown').toUpperCase());
          card.appendChild(state);
          if(/^[a-f0-9]{32}$/.test(appId)){
            var controls=node('div','ai-manager-actions');
            ['start','stop','restart'].forEach(function(action){
              var control=node('button','btn quiet',action.charAt(0).toUpperCase()+action.slice(1));
              control.type='button';
              control.onclick=function(){
                control.disabled=true;
                api('/api/hosting-agent/proxy/apps/'+appId+'/'+action,{method:'POST'})
                  .then(function(r){return r.json()})
                  .then(function(){status.textContent='Application '+action+' request accepted: '+(app.name||app.slug);return load()})
                  .catch(function(error){status.textContent=error.message||('Could not '+action+' application')})
                  .finally(function(){control.disabled=false});
              };
              controls.appendChild(control);
            });
            var logsButton=node('button','btn quiet','View logs');
            logsButton.type='button';
            logsButton.onclick=function(){
              logsButton.disabled=true;
              api('/api/hosting-agent/proxy/apps/'+appId+'/logs').then(function(r){return r.json()})
                .then(function(data){
                  var output=node('pre','code-block',String(data.logs||'No logs returned.'));
                  card.appendChild(output);
                })
                .catch(function(error){status.textContent=error.message||'Could not load application logs'})
                .finally(function(){logsButton.disabled=false});
            };
            controls.appendChild(logsButton);
            var secretsDetails=node('details','card host-panel'),secretsSummary=node('summary','','Environment secrets');
            secretsDetails.appendChild(secretsSummary);
            var secretStatus=node('p','muted-copy','Secrets are encrypted by the Linux Hosting Agent. Values are never returned after storage.');
            var secretList=node('div','ai-model-list'),secretForm=node('form','web-settings-grid');
            var secretName=node('input'),secretValue=node('input'),saveSecret=node('button','btn quiet','Save secret');
            secretName.required=true;secretName.maxLength=128;secretName.pattern='[A-Z_][A-Z0-9_]{0,127}';secretName.placeholder='SECRET_NAME';secretName.setAttribute('aria-label','Environment secret name');
            secretValue.type='password';secretValue.required=true;secretValue.maxLength=16384;secretValue.autocomplete='new-password';secretValue.placeholder='Secret value';secretValue.setAttribute('aria-label','Environment secret value');
            saveSecret.type='submit';secretForm.appendChild(secretName);secretForm.appendChild(secretValue);secretForm.appendChild(saveSecret);
            secretsDetails.appendChild(secretStatus);secretsDetails.appendChild(secretForm);secretsDetails.appendChild(secretList);
            var secretsLoaded=false;
            function loadSecrets(){
              secretStatus.textContent='Loading secret names…';
              return api('/api/hosting-agent/proxy/apps/'+appId+'/secrets').then(function(r){return r.json()}).then(function(data){
                secretList.textContent='';var items=data.items||[];
                if(!items.length)secretList.appendChild(node('p','muted-copy','No environment secrets stored.'));
                items.forEach(function(item){
                  var name=String(item.name||'');
                  if(!/^[A-Z_][A-Z0-9_]{0,127}$/.test(name))return;
                  var row=node('div','card host-panel'),remove=node('button','btn quiet','Remove');
                  row.appendChild(node('strong','',name));remove.type='button';
                  remove.onclick=function(){
                    if(!confirm('Remove environment secret '+name+'?'))return;
                    remove.disabled=true;
                    api('/api/hosting-agent/proxy/apps/'+appId+'/secrets/'+encodeURIComponent(name),{method:'DELETE'})
                      .then(loadSecrets).catch(function(e){secretStatus.textContent=e.message||'Could not remove secret'}).finally(function(){remove.disabled=false});
                  };
                  row.appendChild(remove);secretList.appendChild(row);
                });
                secretsLoaded=true;secretStatus.textContent='Secret names loaded. Stored values are never displayed.';
              }).catch(function(e){secretStatus.textContent=e.message||'Could not load environment secrets'});
            }
            secretsDetails.addEventListener('toggle',function(){if(secretsDetails.open&&!secretsLoaded)loadSecrets()});
            secretForm.onsubmit=function(event){
              event.preventDefault();var name=secretName.value.trim(),value=secretValue.value;
              if(!/^[A-Z_][A-Z0-9_]{0,127}$/.test(name)||!value||value.length>16384||/[\r\n\0]/.test(value)){
                secretStatus.textContent='Use an uppercase environment name and a non-empty value without newlines or NUL characters.';return;
              }
              saveSecret.disabled=true;
              api('/api/hosting-agent/proxy/apps/'+appId+'/secrets',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({name:name,value:value})})
                .then(function(){secretName.value='';secretValue.value='';secretStatus.textContent='Secret stored securely.';secretsLoaded=false;return loadSecrets()})
                .catch(function(e){secretStatus.textContent=e.message||'Could not store secret'})
                .finally(function(){saveSecret.disabled=false});
            };
            card.appendChild(secretsDetails);
            if(app.runtime!=='static'){
              var schedulesDetails=node('details','card host-panel'),schedulesSummary=node('summary','','Scheduled workload actions');
              schedulesDetails.appendChild(schedulesSummary);
              var scheduleStatus=node('p','muted-copy','Schedules run at the configured interval. Minimum interval: 5 minutes.');
              var scheduleList=node('div','ai-model-list'),scheduleForm=node('form','web-settings-grid');
              var scheduleAction=node('select'),scheduleInterval=node('input'),createSchedule=node('button','btn quiet','Add schedule');
              [['start','Start'],['stop','Stop'],['restart','Restart']].forEach(function(option){
                var entry=document.createElement('option');entry.value=option[0];entry.textContent=option[1];scheduleAction.appendChild(entry);
              });
              scheduleAction.setAttribute('aria-label','Scheduled workload action');
              scheduleInterval.type='number';scheduleInterval.min=300;scheduleInterval.max=2592000;scheduleInterval.step=60;scheduleInterval.value=3600;scheduleInterval.setAttribute('aria-label','Schedule interval in seconds');
              createSchedule.type='submit';scheduleForm.appendChild(scheduleAction);scheduleForm.appendChild(scheduleInterval);scheduleForm.appendChild(createSchedule);
              schedulesDetails.appendChild(scheduleStatus);schedulesDetails.appendChild(scheduleForm);schedulesDetails.appendChild(scheduleList);
              var schedulesLoaded=false;
              function loadSchedules(){
                scheduleStatus.textContent='Loading schedules…';
                return api('/api/hosting-agent/proxy/apps/'+appId+'/schedules').then(function(r){return r.json()}).then(function(data){
                  scheduleList.textContent='';var items=data.items||[];
                  if(!items.length)scheduleList.appendChild(node('p','muted-copy','No scheduled actions configured.'));
                  items.forEach(function(item){
                    var id=String(item.id||'');
                    if(!/^[a-f0-9]{32}$/.test(id))return;
                    var row=node('div','card host-panel'),enabled=item.enabled===true;
                    row.appendChild(node('strong','',String(item.action||'action').toUpperCase()+' · every '+String(item.interval_seconds||'—')+' seconds'));
                    row.appendChild(node('p','muted-copy',(enabled?'Enabled':'Disabled')+' · Next run: '+String(item.next_run||'not scheduled')+' · Last result: '+String(item.last_status||'—')));
                    var toggle=node('button','btn quiet',enabled?'Disable':'Enable'),remove=node('button','btn quiet','Delete');
                    toggle.type='button';remove.type='button';
                    toggle.onclick=function(){
                      toggle.disabled=true;
                      api('/api/hosting-agent/proxy/apps/'+appId+'/schedules/'+id,{method:'PATCH',headers:{'Content-Type':'application/json'},body:JSON.stringify({enabled:!enabled})})
                        .then(loadSchedules).catch(function(e){scheduleStatus.textContent=e.message||'Could not update schedule'}).finally(function(){toggle.disabled=false});
                    };
                    remove.onclick=function(){
                      if(!confirm('Delete this scheduled '+String(item.action||'')+' action?'))return;
                      remove.disabled=true;
                      api('/api/hosting-agent/proxy/apps/'+appId+'/schedules/'+id,{method:'DELETE'})
                        .then(loadSchedules).catch(function(e){scheduleStatus.textContent=e.message||'Could not delete schedule'}).finally(function(){remove.disabled=false});
                    };
                    row.appendChild(toggle);row.appendChild(remove);scheduleList.appendChild(row);
                  });
                  schedulesLoaded=true;scheduleStatus.textContent='Scheduled actions loaded.';
                }).catch(function(e){scheduleStatus.textContent=e.message||'Could not load schedules'});
              }
              schedulesDetails.addEventListener('toggle',function(){if(schedulesDetails.open&&!schedulesLoaded)loadSchedules()});
              scheduleForm.onsubmit=function(event){
                event.preventDefault();var interval=Number(scheduleInterval.value);
                if(!Number.isInteger(interval)||interval<300||interval>2592000){scheduleStatus.textContent='Choose an interval from 300 to 2,592,000 seconds.';return}
                createSchedule.disabled=true;
                api('/api/hosting-agent/proxy/apps/'+appId+'/schedules',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({action:scheduleAction.value,interval_seconds:interval})})
                  .then(function(){schedulesLoaded=false;return loadSchedules()})
                  .catch(function(e){scheduleStatus.textContent=e.message||'Could not create schedule'})
                  .finally(function(){createSchedule.disabled=false});
              };
              card.appendChild(schedulesDetails);
              var monitoringDetails=node('details','card host-panel'),monitoringSummary=node('summary','','Monitoring, health checks & resource limits');
              monitoringDetails.appendChild(monitoringSummary);
              var monitoringStatus=node('p','muted-copy','Configure process health checks and resource ceilings. Changes apply on the next start or restart.');
               monitoringDetails.appendChild(node('p','muted-copy','Recovery: Podman restarts an exited workload automatically unless it was manually stopped. HTTP probes validate startup readiness; continuous health-based restarts are not currently provided.'));
              var healthForm=node('form','web-settings-grid'),healthPath=node('input'),healthExpected=node('input'),healthRequestTimeout=node('input'),healthStartupTimeout=node('input'),saveHealth=node('button','btn quiet','Save health check'),resetHealth=node('button','btn quiet','Reset health check');
              healthPath.placeholder='/health';healthPath.maxLength=256;healthPath.required=true;healthPath.setAttribute('aria-label','Health check HTTP path');
              healthExpected.type='number';healthExpected.min=200;healthExpected.max=499;healthExpected.placeholder='Expected HTTP status (optional)';healthExpected.setAttribute('aria-label','Expected HTTP status');
              healthRequestTimeout.type='number';healthRequestTimeout.min=0.2;healthRequestTimeout.max=5;healthRequestTimeout.step=0.1;healthRequestTimeout.setAttribute('aria-label','Health check request timeout in seconds');
              healthStartupTimeout.type='number';healthStartupTimeout.min=1;healthStartupTimeout.max=120;healthStartupTimeout.step=1;healthStartupTimeout.setAttribute('aria-label','Health check startup timeout in seconds');
              saveHealth.type='submit';resetHealth.type='button';
              healthForm.appendChild(healthPath);healthForm.appendChild(healthExpected);healthForm.appendChild(healthRequestTimeout);healthForm.appendChild(healthStartupTimeout);healthForm.appendChild(saveHealth);healthForm.appendChild(resetHealth);
              monitoringDetails.appendChild(node('h4','','HTTP health check'));monitoringDetails.appendChild(healthForm);
              var resourceForm=node('form','web-settings-grid'),memoryLimit=node('input'),cpuLimit=node('input'),pidsLimit=node('input'),saveLimits=node('button','btn quiet','Save resource limits'),resetLimits=node('button','btn quiet','Use host defaults');
              memoryLimit.type='number';memoryLimit.min=64;memoryLimit.max=8192;memoryLimit.step=1;memoryLimit.setAttribute('aria-label','Memory limit in MiB');
              cpuLimit.type='number';cpuLimit.min=0.1;cpuLimit.max=8;cpuLimit.step=0.1;cpuLimit.setAttribute('aria-label','CPU limit in cores');
              pidsLimit.type='number';pidsLimit.min=16;pidsLimit.max=1024;pidsLimit.step=1;pidsLimit.setAttribute('aria-label','Process limit');
              saveLimits.type='submit';resetLimits.type='button';
              resourceForm.appendChild(memoryLimit);resourceForm.appendChild(cpuLimit);resourceForm.appendChild(pidsLimit);resourceForm.appendChild(saveLimits);resourceForm.appendChild(resetLimits);
              monitoringDetails.appendChild(node('h4','','Resource ceilings'));monitoringDetails.appendChild(resourceForm);
              var monitoringOutput=node('pre','code-block','Open this section to load metrics and alerts.');monitoringDetails.appendChild(node('h4','','Recent metrics & alerts'));monitoringDetails.appendChild(monitoringOutput);
              
               var recoveryDetails=node('details','card host-panel'),recoverySummary=node('summary','','Automatic health recovery (opt-in)');
               recoveryDetails.appendChild(recoverySummary);
               recoveryDetails.appendChild(node('p','muted-copy','Continuously probes running websites and restarts only after repeated failures. Manually stopped workloads are never started. Recovery is limited to three attempts per hour.'));
               var recoveryStatus=node('p','muted-copy','Open this section to load recovery settings.');
               var recoveryEnabled=node('input'),recoveryThreshold=node('input'),recoveryInterval=node('input'),recoveryCooldown=node('input'),saveRecovery=node('button','btn quiet','Save recovery settings');
               recoveryEnabled.type='checkbox';recoveryEnabled.setAttribute('aria-label','Enable automatic health recovery');
               recoveryThreshold.type='number';recoveryThreshold.min=2;recoveryThreshold.max=10;recoveryThreshold.value='3';recoveryThreshold.setAttribute('aria-label','Consecutive failed health checks');
               recoveryInterval.type='number';recoveryInterval.min=15;recoveryInterval.max=300;recoveryInterval.value='30';recoveryInterval.setAttribute('aria-label','Health check interval in seconds');
               recoveryCooldown.type='number';recoveryCooldown.min=60;recoveryCooldown.max=3600;recoveryCooldown.value='300';recoveryCooldown.setAttribute('aria-label','Recovery cooldown in seconds');
               var recoveryForm=node('form','web-settings-grid');
               recoveryForm.appendChild(node('label','field-label','Enable automatic health recovery'));recoveryForm.appendChild(recoveryEnabled);
               recoveryForm.appendChild(node('label','field-label','Consecutive failures (2–10)'));recoveryForm.appendChild(recoveryThreshold);
               recoveryForm.appendChild(node('label','field-label','Check interval in seconds (15–300)'));recoveryForm.appendChild(recoveryInterval);
               recoveryForm.appendChild(node('label','field-label','Recovery cooldown in seconds (60–3600)'));recoveryForm.appendChild(recoveryCooldown);
               recoveryForm.appendChild(saveRecovery);
               recoveryDetails.appendChild(recoveryForm);recoveryDetails.appendChild(recoveryStatus);
               var recoveryLoaded=false;
               function loadRecovery(){
                 recoveryStatus.textContent='Loading recovery settings…';
                 return api('/api/hosting-agent/proxy/apps/'+appId+'/health-recovery').then(function(r){return r.json()}).then(function(payload){
                   var recovery=payload.recovery||{};
                   recoveryEnabled.checked=recovery.enabled===true;
                   recoveryThreshold.value=String(recovery.failure_threshold||3);
                   recoveryInterval.value=String(recovery.check_interval_seconds||30);
                   recoveryCooldown.value=String(recovery.cooldown_seconds||300);
                   recoveryStatus.textContent='Status: '+(recovery.last_status||'disabled')+' · Consecutive failures: '+(recovery.consecutive_failures||0)+(recovery.last_error?' · '+recovery.last_error:'');
                   recoveryLoaded=true;
                 }).catch(function(e){recoveryStatus.textContent=e.message||'Could not load recovery settings'});
               }
               recoveryDetails.addEventListener('toggle',function(){if(recoveryDetails.open&&!recoveryLoaded)loadRecovery()});
               recoveryForm.addEventListener('submit',function(event){
                 event.preventDefault();
                 var failures=Number(recoveryThreshold.value),seconds=Number(recoveryInterval.value),cooldown=Number(recoveryCooldown.value);
                 if(!Number.isInteger(failures)||failures<2||failures>10||!Number.isInteger(seconds)||seconds<15||seconds>300||!Number.isInteger(cooldown)||cooldown<60||cooldown>3600){
                   recoveryStatus.textContent='Use 2–10 failures, 15–300 second checks and a 60–3600 second cooldown.';return;
                 }
                 saveRecovery.disabled=true;recoveryStatus.textContent='Saving recovery settings…';
                 api('/api/hosting-agent/proxy/apps/'+appId+'/health-recovery',{method:'PUT',headers:{'Content-Type':'application/json'},body:JSON.stringify({enabled:recoveryEnabled.checked,failure_threshold:failures,check_interval_seconds:seconds,cooldown_seconds:cooldown})})
                   .then(function(r){if(!r.ok)throw new Error('Could not save recovery settings');return r.json()})
                   .then(function(payload){var recovery=payload.recovery||{};recoveryStatus.textContent='Saved · '+(recovery.enabled?'automatic recovery enabled':'automatic recovery disabled');recoveryLoaded=false;})
                   .catch(function(e){recoveryStatus.textContent=e.message||'Could not save recovery settings'})
                   .finally(function(){saveRecovery.disabled=false});
               });
               if(app.kind!=='telegram_bot')monitoringDetails.appendChild(recoveryDetails);

monitoringDetails.appendChild(monitoringStatus);var monitoringLoaded=false;
              function loadMonitoring(){
                monitoringStatus.textContent='Loading health checks, limits, metrics and alerts…';
                return Promise.all([
                  api('/api/hosting-agent/proxy/apps/'+appId+'/health-check').then(function(r){return r.json()}),
                  api('/api/hosting-agent/proxy/apps/'+appId+'/resource-limits').then(function(r){return r.json()}),
                  api('/api/hosting-agent/proxy/apps/'+appId+'/metrics').then(function(r){return r.json()}),
                  api('/api/hosting-agent/proxy/apps/'+appId+'/alerts').then(function(r){return r.json()})
                ]).then(function(values){
                  var health=values[0]||{},check=health.health_check||{},limits=values[1]||{},limit=limits.limits||{};
                  healthPath.value=check.path||'/';healthExpected.value=check.expected_status==null?'':String(check.expected_status);
                  healthRequestTimeout.value=check.request_timeout_seconds==null?'1':String(check.request_timeout_seconds);
                  healthStartupTimeout.value=check.startup_timeout_seconds==null?'20':String(check.startup_timeout_seconds);
                  memoryLimit.value=limit.memory_mib==null?'':String(limit.memory_mib);cpuLimit.value=limit.cpu_cores==null?'':String(limit.cpu_cores);pidsLimit.value=limit.pids==null?'':String(limit.pids);
                  var alerts=values[3]||{};
                  monitoringOutput.textContent=JSON.stringify({metrics:values[2]||{},alerts:alerts.items||alerts},null,2);
                  monitoringLoaded=true;
                  var ceilings=limits.host_ceilings||{};monitoringStatus.textContent='Health check '+(health.configured?'customized':'using defaults')+' · Resource limits '+(limits.configured?'customized':'using host defaults')+'. Host ceilings: '+JSON.stringify(ceilings)+'. Changes apply on the next start or restart.';
                }).catch(function(e){monitoringStatus.textContent=e.message||'Could not load monitoring configuration'});
              }
              monitoringDetails.addEventListener('toggle',function(){if(monitoringDetails.open&&!monitoringLoaded)loadMonitoring()});
              healthForm.onsubmit=function(event){
                event.preventDefault();var expected=healthExpected.value.trim();
                var requestTimeout=Number(healthRequestTimeout.value),startupTimeout=Number(healthStartupTimeout.value);
                if(!healthPath.value.startsWith('/')||healthPath.value.startsWith('//')||!Number.isFinite(requestTimeout)||requestTimeout<0.2||requestTimeout>5||!Number.isFinite(startupTimeout)||startupTimeout<1||startupTimeout>120||(expected&&(!Number.isInteger(Number(expected))||Number(expected)<200||Number(expected)>499))){
                  monitoringStatus.textContent='Check the health path, optional HTTP status (200–499), request timeout (0.2–5 s) and startup timeout (1–120 s).';return;
                }
                saveHealth.disabled=true;
                api('/api/hosting-agent/proxy/apps/'+appId+'/health-check',{method:'PUT',headers:{'Content-Type':'application/json'},body:JSON.stringify({path:healthPath.value.trim(),expected_status:expected?Number(expected):null,request_timeout_seconds:requestTimeout,startup_timeout_seconds:startupTimeout})})
                  .then(function(){monitoringLoaded=false;return loadMonitoring()})
                  .catch(function(e){monitoringStatus.textContent=e.message||'Could not save health check'})
                  .finally(function(){saveHealth.disabled=false});
              };
              resetHealth.onclick=function(){
                if(!confirm('Reset this application health check to Agent defaults?'))return;
                resetHealth.disabled=true;
                api('/api/hosting-agent/proxy/apps/'+appId+'/health-check',{method:'DELETE'})
                  .then(function(){monitoringLoaded=false;return loadMonitoring()})
                  .catch(function(e){monitoringStatus.textContent=e.message||'Could not reset health check'})
                  .finally(function(){resetHealth.disabled=false});
              };
              resourceForm.onsubmit=function(event){
                event.preventDefault();var memory=Number(memoryLimit.value),cpu=Number(cpuLimit.value),pids=Number(pidsLimit.value);
                if(!Number.isInteger(memory)||memory<64||memory>8192||!Number.isFinite(cpu)||cpu<0.1||cpu>8||!Number.isInteger(pids)||pids<16||pids>1024){
                  monitoringStatus.textContent='Memory must be 64–8192 MiB, CPU 0.1–8 cores and process count 16–1024. Host ceilings may be lower.';return;
                }
                saveLimits.disabled=true;
                api('/api/hosting-agent/proxy/apps/'+appId+'/resource-limits',{method:'PUT',headers:{'Content-Type':'application/json'},body:JSON.stringify({memory_mib:memory,cpu_cores:cpu,pids:pids})})
                  .then(function(){monitoringLoaded=false;return loadMonitoring()})
                  .catch(function(e){monitoringStatus.textContent=e.message||'Could not save resource limits'})
                  .finally(function(){saveLimits.disabled=false});
              };
              resetLimits.onclick=function(){
                if(!confirm('Remove custom resource limits and use host defaults?'))return;
                resetLimits.disabled=true;
                api('/api/hosting-agent/proxy/apps/'+appId+'/resource-limits',{method:'DELETE'})
                  .then(function(){monitoringLoaded=false;return loadMonitoring()})
                  .catch(function(e){monitoringStatus.textContent=e.message||'Could not reset resource limits'})
                  .finally(function(){resetLimits.disabled=false});
              };
              card.appendChild(monitoringDetails);
            }
            [['deployments','Deployment history'],['builds','Build history'],['metrics','Metrics']].forEach(function(item){
              var inspect=node('button','btn quiet',item[1]);inspect.type='button';
              inspect.onclick=function(){
                inspect.disabled=true;
                api('/api/hosting-agent/proxy/apps/'+appId+'/'+item[0]).then(function(r){return r.json()})
                  .then(function(data){
                    if(item[0]!=='deployments'){
                      var output=node('pre','code-block',JSON.stringify(data,null,2));
                      card.appendChild(output);
                      return;
                    }
                    var releases=Array.isArray(data.items)?data.items:[];
                    var history=node('div','ai-manager-actions');
                    if(!releases.length)history.appendChild(node('p','muted-copy','No deployments are available to restore.'));
                    releases.forEach(function(release){
                      var releaseId=String(release.id||'');
                      var row=node('div','card host-panel');
                      row.appendChild(node('strong','',releaseId||'Unknown release'));
                      var isActive=release.active===true||Number(release.active)===1;
                      row.appendChild(node('p','muted-copy',
                        'Created: '+String(release.created||'unknown')+' · '+String(release.runtime||app.runtime||'unknown')+
                        (isActive?' · ACTIVE':' · inactive')));
                      if(/^[a-f0-9]{32}$/.test(releaseId)&&!isActive){
                        var restore=node('button','btn quiet','Restore this deployment');
                        restore.type='button';
                        restore.onclick=function(){
                          if(!confirm('Restore deployment '+releaseId+' for '+(app.name||app.slug)+'?'))return;
                          restore.disabled=true;status.textContent='Restoring selected deployment…';
                          api('/api/hosting-agent/proxy/apps/'+appId+'/rollback',{
                            method:'POST',headers:{'Content-Type':'application/json'},
                            body:JSON.stringify({release_id:releaseId})
                          }).then(function(r){return r.json()})
                            .then(function(){status.textContent='Deployment restored.';return load()})
                            .catch(function(error){status.textContent=error.message||'Could not restore deployment'})
                            .finally(function(){restore.disabled=false});
                        };
                        row.appendChild(restore);
                      }
                      history.appendChild(row);
                    });
                    card.appendChild(history);
                  })
                  .catch(function(error){status.textContent=error.message||('Could not load '+item[1].toLowerCase())})
                  .finally(function(){inspect.disabled=false});
              };
              controls.appendChild(inspect);
            });
            var deleteApp=node('button','btn quiet','Delete application');deleteApp.type='button';
            deleteApp.onclick=function(){
              if(!confirm('Permanently delete '+(app.name||app.slug)+' and its hosted workloads and deployment data?'))return;
              deleteApp.disabled=true;status.textContent='Deleting application…';
              api('/api/hosting-agent/proxy/apps/'+appId,{method:'DELETE'})
                .then(function(r){return r.json()}).then(function(){status.textContent='Application deleted.';return load()})
                .catch(function(error){status.textContent=error.message||'Could not delete application'})
                .finally(function(){deleteApp.disabled=false});
            };
            controls.appendChild(deleteApp);
            card.appendChild(controls);
            if(app.kind==='website'){
              var domainForm=node('form','web-settings-grid');
              var domainInput=node('input'),domainSave=node('button','btn quiet','Add domain'),domainRemove=node('button','btn quiet','Remove domain');
              domainInput.type='text';domainInput.placeholder='app.example.com';domainInput.required=true;domainInput.maxLength=253;domainInput.setAttribute('aria-label','Custom domain name');
              domainSave.type='submit';domainRemove.type='button';
              domainForm.appendChild(domainInput);domainForm.appendChild(domainSave);domainForm.appendChild(domainRemove);
              domainForm.onsubmit=function(event){
                event.preventDefault();domainSave.disabled=true;status.textContent='Configuring domain and HTTPS…';
                api('/api/hosting-agent/proxy/apps/'+appId+'/domain',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({domain:domainInput.value.trim()})})
                  .then(function(r){return r.json()}).then(function(data){status.textContent='Domain configured: '+(data.https_url||domainInput.value.trim())+' · TLS '+(data.tls||'status reported by Agent')})
                  .catch(function(error){status.textContent=error.message||'Could not configure custom domain'})
                  .finally(function(){domainSave.disabled=false});
              };
              domainRemove.onclick=function(){
                if(!confirm('Remove the custom domain from '+(app.name||app.slug)+'?'))return;
                domainRemove.disabled=true;status.textContent='Removing custom domain…';
                api('/api/hosting-agent/proxy/apps/'+appId+'/domain',{method:'DELETE'})
                  .then(function(r){return r.json()}).then(function(){status.textContent='Custom domain removed.'})
                  .catch(function(error){status.textContent=error.message||'Could not remove custom domain'})
                  .finally(function(){domainRemove.disabled=false});
              };
              card.appendChild(domainForm);
              var deployForm=node('form','web-settings-grid');
              var repository=node('input'),branch=node('input'),deploy=node('button','btn quiet','Deploy GitHub');
              repository.type='url';repository.placeholder='https://github.com/owner/repository';repository.required=true;repository.setAttribute('aria-label','GitHub repository URL');
              branch.value='main';branch.placeholder='Branch';branch.required=true;branch.setAttribute('aria-label','GitHub branch');
              deploy.type='submit';deployForm.appendChild(repository);deployForm.appendChild(branch);deployForm.appendChild(deploy);
              deployForm.onsubmit=function(event){
                event.preventDefault();deploy.disabled=true;status.textContent='Starting GitHub deployment…';
                var route=app.runtime==='static'?'deploy/github':'deploy/source/github';
                api('/api/hosting-agent/proxy/apps/'+appId+'/'+route,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({repository_url:repository.value.trim(),branch:branch.value.trim()})})
                  .then(function(r){return r.json()}).then(function(){status.textContent='GitHub deployment accepted for '+(app.name||app.slug);return load()})
                  .catch(function(error){status.textContent=error.message||'GitHub deployment failed'})
                  .finally(function(){deploy.disabled=false});
              };
              card.appendChild(deployForm);
            }
          } else {
            card.appendChild(node('p','muted-copy','Lifecycle controls unavailable: Agent returned no valid application identifier.'));
          }
          apps.appendChild(card);
        });
        status.textContent='Agent connected. Linux workload controls are available in Web UI Explore.';
      });
    }).catch(function(error){status.textContent=error.message||'Could not load Agent connection.'})
      .finally(function(){refresh.disabled=false});
  }
  form.onsubmit=function(event){
    event.preventDefault();if(busy)return;
    busy=true;connect.disabled=true;status.textContent='Verifying Agent credentials…';
    api('/api/hosting-agent/connection',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({endpoint:endpoint.value.trim(),token:token.value})})
      .then(function(r){return r.json()}).then(function(){
        token.value='';status.textContent='Agent verified and securely paired.';return load();
      }).catch(function(error){status.textContent=error.message||'Agent pairing failed.'})
      .finally(function(){busy=false;connect.disabled=false});
  };
  disconnect.onclick=function(){
    if(!confirm('Disconnect this Linux Hosting Agent from the PocketLink Host?'))return;
    disconnect.disabled=true;
    api('/api/hosting-agent/connection',{method:'DELETE'}).then(function(){endpoint.value='';token.value='';return load()})
      .catch(function(error){status.textContent=error.message||'Could not disconnect Agent.';disconnect.disabled=false});
  };
  refresh.onclick=load;load();
}
function renderApplicationDeployment(root){
  root.textContent='';
  var panel=node('section','card host-panel'),head=node('div','ai-manager-head');
  head.appendChild(node('h2','','Static application deployments'));
  var refresh=node('button','btn quiet','Refresh');refresh.type='button';head.appendChild(refresh);panel.appendChild(head);
  var status=node('p','muted-copy','Loading hosted applications…');panel.appendChild(status);
  var form=node('form','web-settings-grid'),name=node('input'),slug=node('input'),source=node('select'),label=node('input'),create=node('button','btn primary','Create application');
  name.placeholder='Application name';name.required=true;name.maxLength=64;name.setAttribute('aria-label','Application name');
  slug.placeholder='application-slug';slug.required=true;slug.maxLength=48;slug.pattern='[a-z0-9]+(?:-[a-z0-9]+)*';slug.setAttribute('aria-label','Application slug');
  source.setAttribute('aria-label','Deployment source');
  [['zip','ZIP upload'],['git','Public GitHub repository']].forEach(function(entry){var option=node('option','',entry[1]);option.value=entry[0];source.appendChild(option)});
  label.placeholder='Optional source label';label.setAttribute('aria-label','Optional source label');
  create.type='submit';form.appendChild(name);form.appendChild(slug);form.appendChild(source);form.appendChild(label);form.appendChild(create);panel.appendChild(form);
  var list=node('div','');panel.appendChild(list);root.appendChild(panel);
  name.oninput=function(){if(!slug.dataset.edited)slug.value=name.value.toLowerCase().trim().replace(/[^a-z0-9]+/g,'-').replace(/^-+|-+$/g,'').slice(0,48)};
  slug.oninput=function(){slug.dataset.edited='1'};
  function actionButton(text,handler){var button=node('button','small-btn',text);button.type='button';button.onclick=handler;return button}
  function load(){
    refresh.disabled=true;status.textContent='Loading hosted applications…';
    api('/api/hosting/apps?limit=50').then(function(r){return r.json()}).then(function(data){
      list.textContent='';var apps=data.items||[];
      status.textContent=apps.length+' application(s) · Android Host supports static sites only.';
      if(!apps.length){list.appendChild(node('p','muted-copy','No hosted applications yet. Create a static site above.'))}
      apps.forEach(function(app){
        var card=node('article','card host-panel'),title=node('h3','',app.name||app.slug),meta=node('p','muted-copy',(app.slug||'')+' · '+String(app.state||'unknown').toUpperCase()+' · '+String(app.source_type||'').toUpperCase());
        card.appendChild(title);card.appendChild(meta);
        var actions=node('div','ai-manager-actions');
        if(app.source_type==='git'){
          actions.appendChild(actionButton('Deploy GitHub',function(){
            var repository=prompt('Public GitHub repository URL');if(!repository)return;
            var branch=prompt('Branch or tag','main');if(!branch)return;
            status.textContent='Deploying '+app.name+'…';
            api('/api/hosting/apps/'+encodeURIComponent(app.id)+'/deployments/github',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({repository_url:repository.trim(),branch:branch.trim()})})
              .then(function(r){return r.json()}).then(function(){status.textContent='GitHub deployment activated.';load()}).catch(function(error){status.textContent=error.message||'GitHub deployment failed.'});
          }));
        }else if(app.source_type==='zip'){
          var file=node('input','');file.type='file';file.accept='.zip,application/zip';file.setAttribute('aria-label','Choose ZIP deployment archive');actions.appendChild(file);
          actions.appendChild(actionButton('Upload ZIP',function(){
            if(!file.files||!file.files[0]){status.textContent='Choose a ZIP archive first.';return}
            var data=new FormData();data.append('file',file.files[0],file.files[0].name);
            status.textContent='Uploading and deploying '+app.name+'…';
            api('/api/hosting/apps/'+encodeURIComponent(app.id)+'/deployments',{method:'POST',body:data})
              .then(function(r){return r.json()}).then(function(){status.textContent='Static site deployed and activated.';load()}).catch(function(error){status.textContent=error.message||'ZIP deployment failed.'});
          }));
        }
        actions.appendChild(actionButton('History',function(){
          api('/api/hosting/apps/'+encodeURIComponent(app.id)+'/deployments').then(function(r){return r.json()}).then(function(data){
            var releases=data.items||[];
            status.textContent=releases.length?releases.map(function(item){return (item.active?'ACTIVE · ':'')+item.id+' · '+item.file_count+' files'}).join(' | '):'No deployments recorded.';
          }).catch(function(error){status.textContent=error.message||'Could not load deployment history.'});
        }));
        actions.appendChild(actionButton('Delete',function(){
          if(!confirm('Delete application '+app.name+' and its deployment data?'))return;
          api('/api/hosting/apps/'+encodeURIComponent(app.id),{method:'DELETE'}).then(function(){status.textContent='Application deleted.';load()}).catch(function(error){status.textContent=error.message||'Delete failed.'});
        }));
        card.appendChild(actions);list.appendChild(card);
      });
    }).catch(function(error){status.textContent=error.message||'Could not load hosted applications.'}).finally(function(){refresh.disabled=false});
  }
  form.onsubmit=function(event){
    event.preventDefault();var appName=name.value.trim(),appSlug=slug.value.trim().toLowerCase();
    if(!appName||!appSlug)return;
    create.disabled=true;status.textContent='Creating application…';
    api('/api/hosting/apps',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({name:appName,slug:appSlug,runtime:'static',source_type:source.value,source_label:label.value.trim(),workload_type:'web'})})
      .then(function(){name.value='';slug.value='';label.value='';delete slug.dataset.edited;status.textContent='Application created.';load()})
      .catch(function(error){status.textContent=error.message||'Could not create application.'})
      .finally(function(){create.disabled=false});
  };
  refresh.onclick=load;load();
}
function renderWebDavManagement(root){
  root.textContent='';
  var panel=node('section','card host-panel'),head=node('div','ai-manager-head');
  var title=node('h2','','WebDAV service controls'),refresh=node('button','btn quiet','Refresh');
  refresh.type='button';head.appendChild(title);head.appendChild(refresh);panel.appendChild(head);
  var status=node('p','muted-copy','Loading WebDAV status…');
  var endpoint=node('div','pill','Endpoint unavailable');
  var enabled=node('input'),read=node('input'),write=node('input');
  enabled.type='checkbox';read.type='checkbox';write.type='checkbox';
  enabled.setAttribute('aria-label','Enable WebDAV server');
  read.setAttribute('aria-label','Allow WebDAV read access');
  write.setAttribute('aria-label','Allow WebDAV write access');
  function setting(label,control,detail){
    var row=node('label','web-setting'),copy=node('span','');
    copy.appendChild(node('strong','',label));copy.appendChild(node('small','muted-copy',detail));
    row.appendChild(copy);row.appendChild(control);return row;
  }
  panel.appendChild(setting('WebDAV server',enabled,'Start or stop the Host WebDAV listener.'));
  panel.appendChild(setting('Read access',read,'Allow compatible clients to list and download files.'));
  panel.appendChild(setting('Write access',write,'Allow uploads and supported mutations in internal shared storage.'));
  panel.appendChild(endpoint);panel.appendChild(status);
  panel.appendChild(node('p','muted-copy','Host credentials and the private-network peer policy protect this endpoint. Removable SAF volumes remain read-only. Multiple independently permissioned shares are not supported.'));
  root.appendChild(panel);
  var busy=false;
  function apply(data){
    enabled.checked=data.enabled===true;read.checked=data.read_enabled!==false;write.checked=data.write_enabled===true;
    read.disabled=!enabled.checked;write.disabled=!enabled.checked;
    endpoint.textContent='Port '+(data.port||8081)+' · '+(data.path||'/dav/')+' · '+(data.running?'Running':'Stopped');
    status.textContent=data.running?'WebDAV is running.':'WebDAV is stopped.';
  }
  function load(){
    refresh.disabled=true;
    api('/api/network-sharing/webdav').then(apply).catch(function(error){status.textContent=error.message||'Could not load WebDAV settings.'}).finally(function(){refresh.disabled=false});
  }
  function save(){
    if(busy)return;
    busy=true;[enabled,read,write,refresh].forEach(function(control){control.disabled=true});
    status.textContent='Saving WebDAV settings…';
    api('/api/network-sharing/webdav',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({enabled:enabled.checked,read_enabled:read.checked,write_enabled:write.checked})})
      .then(apply).catch(function(error){status.textContent=error.message||'Could not update WebDAV settings.';load()})
      .finally(function(){busy=false;refresh.disabled=false;read.disabled=!enabled.checked;write.disabled=!enabled.checked;enabled.disabled=false});
  }
  enabled.onchange=save;read.onchange=save;write.onchange=save;refresh.onclick=load;
  load();
}
function renderAiModelManager(root){
  var panel=node('section','card ai-manager'),head=node('div','ai-manager-head'),title=node('h2','','Host model management'),actions=node('div','ai-manager-actions'),refresh=node('button','btn quiet','Refresh');
  refresh.type='button';refresh.onclick=load;
  head.appendChild(title);actions.appendChild(refresh);head.appendChild(actions);panel.appendChild(head);
  var status=node('div','ai-manager-status','Loading Host runtime…'),stats=node('div','ai-runtime-grid'),settings=node('div','ai-manager-form'),context=node('select'),threads=node('select'),save=node('button','btn quiet','Save runtime settings');
  status.id='aiManagerStatus';stats.id='aiRuntimeStats';
  [512,1024,2048,4096].forEach(function(value){var option=node('option','',String(value));option.value=String(value);context.appendChild(option)});
  context.setAttribute('aria-label','Context size');
  threads.setAttribute('aria-label','CPU threads');
  save.type='button';save.onclick=function(){
    api('/api/ai/runtime/settings',{method:'PUT',headers:{'Content-Type':'application/json'},body:JSON.stringify({context_size:Number(context.value),threads:Number(threads.value)})})
      .then(function(){status.textContent='Runtime settings saved. They apply the next time a model is loaded.';status.className='ai-manager-status'})
      .catch(fail);
  };
  settings.appendChild(context);settings.appendChild(threads);settings.appendChild(save);panel.appendChild(settings);
  var downloadForm=node('form','ai-manager-form'),url=node('input'),filename=node('input'),download=node('button','btn primary','Download to Host');
  url.type='url';url.placeholder='https://…/model.gguf';url.required=true;url.setAttribute('aria-label','HTTPS GGUF download URL');
  filename.type='text';filename.placeholder='model.gguf';filename.required=true;filename.setAttribute('aria-label','Model filename');
  download.type='submit';downloadForm.appendChild(url);downloadForm.appendChild(filename);downloadForm.appendChild(download);
  downloadForm.onsubmit=function(event){event.preventDefault();download.disabled=true;api('/api/ai/models/download',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({url:url.value.trim(),filename:filename.value.trim()})}).then(function(){url.value='';status.textContent='Host download queued.';return load()}).catch(fail).finally(function(){download.disabled=false})};
  panel.appendChild(node('p','muted-copy','Downloads are performed by the Host and saved in PocketLink/AI Models. Only HTTPS GGUF URLs are accepted.'));
  panel.appendChild(downloadForm);
  var importForm=node('div','ai-manager-form'),fileInput=node('input'),importButton=node('button','btn quiet','Import GGUF to Host');
  fileInput.type='file';fileInput.accept='.gguf,application/octet-stream';fileInput.setAttribute('aria-label','Choose a GGUF model file');
  importButton.type='button';importButton.onclick=function(){
    if(!fileInput.files||!fileInput.files[0]){status.textContent='Choose a GGUF file first.';return}
    var data=new FormData();data.append('file',fileInput.files[0],fileInput.files[0].name);importButton.disabled=true;
    api('/api/ai/models/import',{method:'POST',body:data}).then(function(){fileInput.value='';status.textContent='GGUF imported to Host.';return load()}).catch(fail).finally(function(){importButton.disabled=false});
  };
  importForm.appendChild(fileInput);importForm.appendChild(importButton);panel.appendChild(importForm);
  var models=node('div','ai-model-list'),catalog=node('div','ai-model-list'),jobs=node('div','ai-model-list');
  panel.appendChild(sectionTitle('Models stored on Host'));models.id='aiHostModels';panel.appendChild(models);
  panel.appendChild(sectionTitle('Available models'));panel.appendChild(node('p','muted-copy','Curated GGUF models. Downloads run on the Host and are stored in PocketLink/AI Models.'));
  catalog.id='aiHostModelCatalog';panel.appendChild(catalog);
  panel.appendChild(sectionTitle('Host model downloads'));jobs.id='aiHostModelJobs';panel.appendChild(jobs);root.appendChild(panel);
  var curatedModels=[
    {name:'SmolLM2 360M Instruct',filename:'SmolLM2-360M-Instruct-Q4_K_M.gguf',url:'https://huggingface.co/bartowski/SmolLM2-360M-Instruct-GGUF/resolve/ddde4293f6050e8b81cca2ea2438c2fe444a0d5b/SmolLM2-360M-Instruct-Q4_K_M.gguf',size:'271 MB',category:'STANDARD',ram:'2 GB+ device RAM · runtime check required',description:'Compact standard instruction model for basic offline tasks.'},
    {name:'Qwen2.5 0.5B Instruct',filename:'Qwen2.5-0.5B-Instruct-Q4_K_M.gguf',url:'https://huggingface.co/bartowski/Qwen2.5-0.5B-Instruct-GGUF/resolve/main/Qwen2.5-0.5B-Instruct-Q4_K_M.gguf',size:'398 MB',category:'STANDARD',ram:'2 GB+ device RAM · runtime check required',description:'Small general-purpose model with multilingual support.'},
    {name:'SmolLM2 1.7B Uncensored',filename:'SmolLM2-1.7B-Instruct-Uncensored.Q4_K_M.gguf',url:'https://huggingface.co/mradermacher/SmolLM2-1.7B-Instruct-Uncensored-GGUF/resolve/main/SmolLM2-1.7B-Instruct-Uncensored.Q4_K_M.gguf',size:'1.11 GB',category:'UNCENSORED',ram:'4 GB+ recommended · runtime check required',description:'Compact uncensored fine-tune for general offline chat.'},
    {name:'Qwen2.5 1.5B Instruct',filename:'Qwen2.5-1.5B-Instruct-Q4_K_M.gguf',url:'https://huggingface.co/bartowski/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/Qwen2.5-1.5B-Instruct-Q4_K_M.gguf',size:'986 MB',category:'STANDARD',ram:'4 GB+ recommended · runtime check required',description:'Balanced standard model with stronger multilingual chat.'},
    {name:'Gemma 2 2B Abliterated',filename:'gemma-2-2b-it-abliterated-Q4_K_M.gguf',url:'https://huggingface.co/bartowski/gemma-2-2b-it-abliterated-GGUF/resolve/main/gemma-2-2b-it-abliterated-Q4_K_M.gguf',size:'1.71 GB',category:'UNCENSORED',ram:'4 GB+ recommended · runtime check required',description:'Abliterated 2B model from the Uncensored AI Android list.'},
    {name:'Phi-3.5 Mini 3.8B',filename:'Phi-3.5-mini-instruct-Q4_K_M.gguf',url:'https://huggingface.co/bartowski/Phi-3.5-mini-instruct-GGUF/resolve/main/Phi-3.5-mini-instruct-Q4_K_M.gguf',size:'2.2 GB',category:'STANDARD',ram:'Minimum 4 GB device RAM · runtime check required',description:'Standard model focused on reasoning, analysis and coding.'}
  ];
  function fail(error){status.textContent=error.message||'Host model operation failed.';status.className='ai-manager-status error'}
  function stat(label,value){var item=node('div','ai-runtime-stat');item.appendChild(node('small','',label));item.appendChild(node('strong','',value==null||value===''?'Unavailable':String(value)));stats.appendChild(item)}
  function load(){
    status.textContent='Refreshing Host model inventory…';status.className='ai-manager-status';
    return Promise.all([api('/api/ai/models').then(function(r){return r.json()}),api('/api/ai/runtime').then(function(r){return r.json()}),api('/api/downloads').then(function(r){return r.json()})]).then(function(values){
      var inventory=values[0]||{},runtime=values[1]||{},jobsData=values[2]||{};
      stats.textContent='';stat('Runtime',runtime.state||'unknown');stat('Loaded model',runtime.loaded?runtime.model:'No model loaded');stat('Available RAM',typeof runtime.available_memory_bytes==='number'?formatSize(runtime.available_memory_bytes):null);stat('Runtime',runtime.available?'Available':'Unavailable');
      var config=runtime.settings||{};context.value=String(config.context_size||1024);threads.textContent='';
      var max=Math.max(1,Number(config.max_threads)||1);for(var t=1;t<=max;t++){var option=node('option','',String(t));option.value=String(t);threads.appendChild(option)}threads.value=String(config.threads||Math.min(2,max));
      models.textContent='';var items=inventory.items||[];
      catalog.textContent='';
      curatedModels.forEach(function(entry){
        var installed=items.some(function(model){return String(model.name||'').toLowerCase()===entry.filename.toLowerCase()&&model.valid_gguf===true});
        var matching=(jobsData.items||[]).filter(function(job){return String(job.file_name||'').toLowerCase()===entry.filename.toLowerCase()});
        var active=matching.find(function(job){return ['queued','downloading','paused'].indexOf(String(job.status||'').toLowerCase())>=0});
        var failed=matching.find(function(job){return String(job.status||'').toLowerCase()==='failed'});
        var card=node('article','ai-model-card'),name=node('strong','',entry.name),meta=node('div','ai-model-meta',entry.size+' · '+entry.category),description=node('p','muted-copy',entry.description),ram=node('div','ai-model-meta',entry.ram),button=node('button','btn primary',installed?'Downloaded':active?'Download '+String(active.status||'').toLowerCase():failed?'Retry download':'Download to Host');
        card.appendChild(name);card.appendChild(meta);card.appendChild(description);card.appendChild(ram);
        if(active){
          var bytes=Number(active.downloaded_bytes)||0,total=Number(active.total_bytes)||0,track=node('div','progress-track'),fill=node('span');
          fill.style.width=total>0?Math.min(100,bytes*100/total)+'%':'0%';track.appendChild(fill);card.appendChild(track);
          card.appendChild(node('div','ai-model-meta',total>0?Math.round(bytes*100/total)+'% · '+formatSize(bytes)+' / '+formatSize(total):String(active.status||'Queued')+' · '+formatSize(bytes)));
        }else if(failed){card.appendChild(node('div','ai-model-meta error','Last download failed. Retry to queue it again.'))}
        button.type='button';button.disabled=installed||!!active;
        button.onclick=function(){
          button.disabled=true;button.textContent='Queueing on Host…';
          api('/api/ai/models/download',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({url:entry.url,filename:entry.filename})})
            .then(function(){status.textContent='Host download queued for '+entry.name+'.';return load()})
            .catch(fail)
            .finally(function(){button.disabled=false});
        };
        card.appendChild(button);catalog.appendChild(card);
      });
      items.forEach(function(model){
        var card=node('article','ai-model-card'),name=node('strong','',model.name||'Unknown model'),meta=node('div','ai-model-meta',formatSize(model.size_bytes||0)+' · '+(model.valid_gguf?'GGUF verified':'Invalid GGUF')),row=node('div','ai-model-actions');
        card.appendChild(name);card.appendChild(meta);
        var loadButton=node('button','btn primary',runtime.loaded&&runtime.model===model.name?'Loaded':'Load');loadButton.type='button';loadButton.disabled=!model.valid_gguf||!runtime.available||runtime.state==='loading'||runtime.state==='unloading'||(runtime.loaded&&runtime.model===model.name);
        loadButton.onclick=function(){loadButton.disabled=true;status.textContent='Loading '+model.name+' on Host…';api('/api/ai/runtime/load',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({filename:model.name,context_size:Number(context.value),threads:Number(threads.value)})}).then(function(){status.textContent='Model loaded on Host.';return load()}).catch(fail).finally(function(){loadButton.disabled=false})};
        row.appendChild(loadButton);
        var exportButton=node('button','btn quiet','Export');exportButton.type='button';exportButton.onclick=function(){api('/api/ai/models/download?filename='+q(model.name)).then(function(r){return r.blob()}).then(function(blob){var objectUrl=URL.createObjectURL(blob),link=node('a');link.href=objectUrl;link.download=model.name;link.click();setTimeout(function(){URL.revokeObjectURL(objectUrl)},1000)}).catch(fail)};
        row.appendChild(exportButton);card.appendChild(row);models.appendChild(card);
      });
      if(!items.length)models.appendChild(emptyBox('No GGUF models found on the Host. Download or import one above.'));
      jobs.textContent='';(jobsData.items||[]).filter(function(job){return (job.file_name||'').toLowerCase().endsWith('.gguf')}).forEach(function(job){
        var card=node('article','ai-model-card'),progress=node('div','progress-track'),fill=node('span');card.appendChild(node('strong','',job.file_name));card.appendChild(node('div','ai-model-meta',(job.status||'unknown')+' · '+formatSize(job.downloaded_bytes||0)+(job.total_bytes?' / '+formatSize(job.total_bytes):'')));fill.style.width=job.total_bytes?Math.min(100,(job.downloaded_bytes||0)*100/job.total_bytes)+'%':(job.status==='completed'?'100%':'0%');progress.appendChild(fill);card.appendChild(progress);jobs.appendChild(card);
      });
      if(!jobs.children.length)jobs.appendChild(emptyBox('No Host GGUF downloads.'));
      var existingUnload=actions.querySelector('[data-unload]');if(existingUnload)existingUnload.remove();
      if(runtime.loaded){
        var unload=node('button','btn quiet','Unload current model');unload.type='button';unload.setAttribute('data-unload','true');unload.onclick=function(){unload.disabled=true;api('/api/ai/runtime/unload',{method:'POST'}).then(function(){status.textContent='Host model unloaded.';return load()}).catch(fail).finally(function(){unload.disabled=false})};actions.appendChild(unload);
      }else{var existing=actions.querySelector('[data-unload]');if(existing)existing.remove()}
      status.textContent=runtime.last_error||((runtime.loaded?'Loaded · '+runtime.model:(runtime.available?'Runtime ready · no model loaded':'Host runtime unavailable')));status.className='ai-manager-status'+(runtime.last_error?' error':'');
    }).catch(fail);
  }
  load();
  downloadRefreshTimer=setInterval(function(){if(currentView==='ai')load()},5000);
}
function renderLocalAiMessage(message){
  var root=$('localAiMessages'),row=node('article','card job-card'),body=node('div','');
  body.appendChild(node('strong','',message.role==='assistant'?'PocketLink AI':'You'));
  var text=node('p','',message.content||'');
  text.style.whiteSpace='pre-wrap';
  text.style.overflowWrap='anywhere';
  body.appendChild(text);
  row.appendChild(body);
  root.appendChild(row);
  root.scrollTop=root.scrollHeight;
  return text;
}
function renderLocalAi(){
  var root=$('dynamicView'),status=node('div','status'),messages=node('div','job-list local-ai-messages'),form=node('form','feature-toolbar'),input=node('input'),send=node('button','btn primary','Send'),stop=node('button','btn','Stop');
  status.id='localAiStatus';messages.id='localAiMessages';input.id='localAiPrompt';
  input.type='text';input.placeholder='Ask your local model…';input.setAttribute('aria-label','Message local AI');
  send.type='submit';stop.type='button';stop.hidden=true;
  form.appendChild(input);form.appendChild(send);form.appendChild(stop);
  root.textContent='';
  root.appendChild(node('p','muted-copy','Prompts are sent to the local model loaded by PocketLink Host. Chat history stays in this browser tab and is not uploaded to an external AI provider.'));
  renderAiModelManager(root);
  root.appendChild(status);root.appendChild(messages);root.appendChild(form);
  localAiMessages.forEach(renderLocalAiMessage);
  status.textContent='Checking the Host AI runtime…';
  input.disabled=true;send.disabled=true;
  api('/v1/models').then(function(r){return r.json()}).then(function(data){
    var models=data.data||[];
    if(!models.length){
      status.textContent='No model is loaded. Load a GGUF model in Host → Modules → Local AI, then return here.';
      return;
    }
    localAiModel=models[0].id||'local';
    status.textContent='Ready · '+localAiModel;
    input.disabled=false;send.disabled=false;
    input.focus();
  }).catch(function(error){status.textContent=error.message||'Could not read the Host AI runtime.'});
  stop.onclick=function(){if(localAiAbort)localAiAbort.abort()};
  form.onsubmit=function(event){
    event.preventDefault();
    var content=input.value.trim();
    if(!content||localAiBusy)return;
    input.value='';
    sendLocalAiMessage(content,{input:input,send:send,stop:stop,status:status,messages:messages});
  };
}
async function sendLocalAiMessage(content,ui){
  localAiBusy=true;
  ui.input.disabled=true;ui.send.disabled=true;ui.stop.hidden=false;
  localAiMessages.push({role:'user',content:content});
  renderLocalAiMessage(localAiMessages[localAiMessages.length-1]);
  var assistant={role:'assistant',content:''};
  localAiMessages.push(assistant);
  var output=renderLocalAiMessage(assistant);
  localAiAbort=new AbortController();
  ui.status.textContent='Generating on the Host…';
  try{
    var response=await api('/v1/chat/completions',{
      method:'POST',
      headers:{'Content-Type':'application/json'},
      signal:localAiAbort.signal,
      body:JSON.stringify({model:localAiModel,messages:localAiMessages.slice(0,-1),max_tokens:512,stream:true})
    });
    if(!response.body)throw new Error('This browser does not support streaming responses.');
    var reader=response.body.getReader(),decoder=new TextDecoder(),buffer='',finished=false;
    while(!finished){
      var part=await reader.read();
      buffer+=decoder.decode(part.value||new Uint8Array(),{stream:!part.done});
      var lines=buffer.split(/\r?\n/);buffer=lines.pop()||'';
      for(var i=0;i<lines.length;i++){
        if(!lines[i].startsWith('data:'))continue;
        var raw=lines[i].slice(5).trim();
        if(raw==='[DONE]'){finished=true;break}
        try{
          var event=JSON.parse(raw);
          if(event.error)throw new Error(event.error.message||'Local AI generation failed.');
          var delta=event.choices&&event.choices[0]&&event.choices[0].delta;
          if(delta&&delta.content){assistant.content+=delta.content;output.textContent=assistant.content;ui.messages.scrollTop=ui.messages.scrollHeight}
        }catch(error){if(error instanceof SyntaxError)continue;throw error}
      }
      if(part.done)finished=true;
    }
    ui.status.textContent='Ready · '+localAiModel;
  }catch(error){
    if(error.name==='AbortError')ui.status.textContent='Generation stopped.';
    else{assistant.content=assistant.content||('Error: '+(error.message||'Local AI generation failed.'));output.textContent=assistant.content;ui.status.textContent='Local AI request failed.'}
  }finally{
    localAiBusy=false;localAiAbort=null;ui.input.disabled=false;ui.send.disabled=false;ui.stop.hidden=true;ui.input.focus();
  }
}
function discoverTrackFrom(item){
  return {kind:'discover',videoId:item.videoId,title:item.title||'Unknown track',artist:item.artist||item.subtitle||'Discover',durationText:item.durationText||'',thumbnailUrl:item.thumbnailUrl||''};
}
function createDiscoverArtwork(item){
  var frame=node('div','discover-artwork'),fallback=node('span','discover-artwork-fallback','♫'),image=node('img','discover-track-art');
  fallback.setAttribute('aria-hidden','true');
  image.loading='lazy';image.decoding='async';image.alt=(item.title||'Discover')+' artwork';
  image.onload=function(){frame.classList.add('is-loaded')};
  image.onerror=function(){image.hidden=true;frame.classList.add('is-fallback')};
  frame.appendChild(fallback);frame.appendChild(image);
  if(item.thumbnailUrl)image.src=item.thumbnailUrl;
  else{image.hidden=true;frame.classList.add('is-fallback')}
  return frame;
}
function renderDiscoverTrackCards(title,tracks){
  var root=$('discoverContent'),section=node('section','discover-shelf'),head=node('div','discover-shelf-head');
  head.appendChild(sectionTitle(title));
  if(tracks.length){var playAll=node('button','discover-play-all','Play all');playAll.type='button';playAll.onclick=function(){startPlayerQueue(tracks.map(discoverTrackFrom),0)};head.appendChild(playAll)}
  section.appendChild(head);
  if(!tracks.length){section.appendChild(emptyBox('No tracks found.'));root.appendChild(section);return}
  var grid=node('div','media-grid');
  grid.setAttribute('role','region');
  grid.setAttribute('aria-label',(title||'Discover')+' tracks');
  grid.setAttribute('tabindex','0');
  tracks.forEach(function(track,index){
    var card=node('article','card media-card discover-track-card'),body=node('div','media-card-body');
    card.appendChild(createDiscoverArtwork(track));
    body.appendChild(node('strong','',track.title||'Unknown track'));
    body.appendChild(node('small','',(track.artist||'Discover')+(track.durationText?' · '+track.durationText:'')));
    var play=node('button','btn primary','Play');
    play.type='button';
    play.onclick=function(){startPlayerQueue(tracks.map(discoverTrackFrom),index)};
    body.appendChild(play);
    card.appendChild(body);
    grid.appendChild(card);
  });
  section.appendChild(grid);
  root.appendChild(section);
}
function browseDiscoverCollection(item){
  var generation=++discoverFeedGeneration,root=$('discoverContent');
  root.textContent='';
  root.appendChild(emptyBox('Loading '+(item.title||'collection')+'…'));
  var url='/api/discover/moods/browse?browse_id='+q(item.browseId)+'&params='+q(item.params||'')+'&limit=30&region='+q(webPreferences.discoverRegion);
  api(url).then(function(r){return r.json()}).then(function(tracks){
    if(currentView!=='discover'||generation!==discoverFeedGeneration)return;
    root.textContent='';
    renderDiscoverTrackCards(item.title||'Discover collection',tracks||[]);
  }).catch(function(error){if(currentView==='discover'&&generation===discoverFeedGeneration){root.textContent='';root.appendChild(emptyBox(error.message||'Could not open this collection.'))}});
}
function renderDiscoverHomeFeed(feed,append){
  var root=$('discoverContent');
  if(!append)root.textContent='';
  discoverContinuation=feed.continuation||'';
  (feed.shelves||[]).forEach(function(shelf){
    var section=node('section','discover-shelf'),items=(shelf.items&&shelf.items.length)?shelf.items:(shelf.tracks||[]),head=node('div','discover-shelf-head');
    head.appendChild(sectionTitle(shelf.title||'Discover'));
    var playableTracks=items.filter(function(value){return !!value.videoId}).map(discoverTrackFrom);
    if(playableTracks.length){var playAll=node('button','discover-play-all','Play all');playAll.type='button';playAll.onclick=function(){startPlayerQueue(playableTracks,0)};head.appendChild(playAll)}
    section.appendChild(head);
    var grid=node('div','media-grid');
    items.forEach(function(item){
      var playable=!!item.videoId,track=playable?discoverTrackFrom(item):null;
      var card=node('article','card media-card discover-track-card'),body=node('div','media-card-body');
      card.appendChild(createDiscoverArtwork(item));
      body.appendChild(node('strong','',item.title||'Untitled'));
      body.appendChild(node('small','',item.subtitle||item.artist||'Discover'));
      if(playable||item.browseId){
        var action=node('button','btn primary',playable?'Play':'Open');
        action.type='button';
        action.onclick=playable
          ? function(){
              var selected=playableTracks.findIndex(function(value){return value.videoId===track.videoId});
              startPlayerQueue(playableTracks,selected);
            }
          : function(){browseDiscoverCollection(item)};
        body.appendChild(action);
      }
      card.appendChild(body);
      grid.appendChild(card);
    });
    section.appendChild(grid);
    root.appendChild(section);
  });
  var oldMore=root.querySelector('#discoverLoadMore');if(oldMore)oldMore.remove();
  if(discoverContinuation){
    var more=node('button','btn','Load more recommendations');
    more.id='discoverLoadMore';
    more.onclick=loadMoreDiscoverHome;
    root.appendChild(more);
  }
}
function loadDiscoverHome(){
  var generation=++discoverFeedGeneration,root=$('discoverContent');
  root.textContent='';
  root.appendChild(emptyBox('Loading Discover recommendations…'));
  api('/api/discover/home?limit=30&region='+q(webPreferences.discoverRegion)).then(function(r){return r.json()}).then(function(feed){
    if(generation!==discoverFeedGeneration||currentView!=='discover')return;
    root.textContent='';
    if(!feed.shelves||!feed.shelves.length){root.appendChild(emptyBox('No recommendations were returned. Try search or browse moods and genres.'));return}
    renderDiscoverHomeFeed(feed,false);
  }).catch(function(error){
    if(generation!==discoverFeedGeneration||currentView!=='discover')return;
    root.textContent='';
    root.appendChild(emptyBox(error.message||'Discover could not load. Check the Host network connection and retry.'));
  });
}
function loadMoreDiscoverHome(){
  if(!discoverContinuation)return;
  var continuation=discoverContinuation,generation=discoverFeedGeneration;
  var button=$('discoverLoadMore');if(button){button.disabled=true;button.textContent='Loading…'}
  api('/api/discover/home/more?continuation='+q(continuation)+'&limit=30&region='+q(webPreferences.discoverRegion)).then(function(r){return r.json()}).then(function(feed){
    if(generation!==discoverFeedGeneration||currentView!=='discover')return;
    renderDiscoverHomeFeed(feed,true);
  }).catch(function(error){if(button){button.disabled=false;button.textContent='Retry loading more'}showError(error)});
}
function renderDiscoverSearchResults(tracks){
  var root=$('discoverContent');root.textContent='';
  renderDiscoverTrackCards('Search results',tracks||[]);
}
function runDiscoverSearch(term){
  var clean=(term||'').trim(),status=$('discoverStatus'),generation=++discoverFeedGeneration;
  if(clean.length<2){status.textContent='Enter at least two characters to search.';return}
  status.textContent='Searching YouTube Music…';
  api('/api/discover/search?q='+q(clean)+'&limit=30&region='+q(webPreferences.discoverRegion)).then(function(r){return r.json()}).then(function(tracks){
    if(currentView!=='discover'||generation!==discoverFeedGeneration)return;
    status.textContent=tracks.length?tracks.length+' tracks found':'No tracks found';
    renderDiscoverSearchResults(tracks||[]);
  }).catch(function(error){if(generation===discoverFeedGeneration)status.textContent=error.message||'Discover search failed.'});
}
function loadDiscoverMoods(){
  var root=$('discoverContent'),generation=++discoverFeedGeneration;
  root.textContent='';
  root.appendChild(emptyBox('Loading moods and genres…'));
  api('/api/discover/moods?region='+q(webPreferences.discoverRegion)).then(function(r){return r.json()}).then(function(sections){
    if(currentView!=='discover'||generation!==discoverFeedGeneration)return;
    root.textContent='';
    if(!sections.length){root.appendChild(emptyBox('No moods or genres are available right now.'));return}
    sections.forEach(function(section){
      var wrapper=node('section','discover-shelf');
      wrapper.appendChild(sectionTitle(section.title||'Moods'));
      var grid=node('div','explore-grid');
      (section.items||[]).filter(function(mood){return !!mood.browseId}).forEach(function(mood){
        var card=node('button','explore-card'),icon=node('span','explore-icon','♫'),body=node('span','');
        card.type='button';body.appendChild(node('strong','',mood.title||'Mood'));body.appendChild(node('small','','Browse music for this mood'));
        card.appendChild(icon);card.appendChild(body);card.onclick=function(){browseDiscoverCollection(mood)};
        grid.appendChild(card);
      });
      wrapper.appendChild(grid);root.appendChild(wrapper);
    });
  }).catch(function(error){if(generation===discoverFeedGeneration){root.textContent='';root.appendChild(emptyBox(error.message||'Could not load moods and genres.'))}});
}
function renderDiscover(){
  var root=$('dynamicView'),toolbar=node('div','feature-toolbar'),input=node('input'),search=node('button','btn primary','Search'),home=node('button','btn','For you'),moods=node('button','btn','Moods & genres'),status=node('div','status'),content=node('div');
  input.type='search';input.id='discoverSearchInput';input.placeholder='Search songs, artists and albums…';input.setAttribute('aria-label','Search Discover');
  search.type='button';home.type='button';moods.type='button';
  search.onclick=function(){runDiscoverSearch(input.value)};
  input.addEventListener('keydown',function(event){if(event.key==='Enter')runDiscoverSearch(input.value)});
  home.onclick=loadDiscoverHome;moods.onclick=loadDiscoverMoods;
  toolbar.appendChild(input);toolbar.appendChild(search);toolbar.appendChild(home);toolbar.appendChild(moods);
  status.id='discoverStatus';content.id='discoverContent';
  root.textContent='';root.appendChild(toolbar);root.appendChild(status);root.appendChild(content);
  loadDiscoverHome();
}
function renderDocuments(){var root=$('dynamicView'),toolbar=node('div','feature-toolbar'),input=node('input');input.type='search';input.placeholder='Search documents…';var button=node('button','btn','Search');button.onclick=function(){runDocumentSearch(input.value)};input.addEventListener('keydown',function(e){if(e.key==='Enter')runDocumentSearch(input.value)});toolbar.appendChild(input);toolbar.appendChild(button);root.appendChild(toolbar);root.appendChild(sectionTitle('Documents'));root.appendChild(emptyBox('Search the index, then open supported PDFs and text documents directly in the browser.'))}
function runDocumentSearch(qry){
var root=$('dynamicView'),term=(qry||'').trim();if(!term){root.appendChild(emptyBox('Enter a search term to find documents.'));return}root.querySelectorAll(':scope > .empty-inline').forEach(function(x){x.remove()});
var request=++pageRequest,offset=0,pageSize=100,loading=false,results=root.querySelector('.document-results');
if(!results){results=node('div','document-results');root.appendChild(results)}results.textContent='';var status=emptyBox('Searching documents…'),more=node('button','btn','Load more');results.appendChild(status);more.hidden=true;results.appendChild(more);
function loadNext(){if(loading||request!==pageRequest)return;if(offset>0)browserEvent('index_page_requested');loading=true;more.disabled=true;more.textContent='Loading…';
api('/api/index/files?q='+q(term)+'&limit='+pageSize+'&offset='+offset).then(function(r){return r.json()}).then(function(data){
if(request!==pageRequest)return;var items=data.items||[],docs=items.filter(function(x){return /\.(pdf|docx?|odt|rtf|txt|md|csv|xlsx?|pptx?)$/i.test(x.name)});
docs.forEach(function(item){var row=node('div','card job-card'),head=node('div','job-head'),title=node('strong','',item.name),meta=node('span','pill',formatSize(item.size));head.appendChild(title);head.appendChild(meta);row.appendChild(head);row.appendChild(node('div','job-meta',item.path));var actions=node('div','job-actions'),vol=item.volume&&item.volume!=='internal'?item.volume:null,url=vol?'/api/storage/download?volume='+q(vol)+'&path='+q(item.path):'/api/files/stream?path='+q(item.path),ext=item.name.split('.').pop().toLowerCase();if(['pdf','txt','md','csv','log'].includes(ext)){var open=node('button','btn primary','Open / Preview');open.onclick=function(){showStreamPreview(item.name,url,ext==='pdf'?'pdf':'text')};actions.appendChild(open)}var b=node('button','btn','Download');b.onclick=function(){var downloadUrl=vol?url:'/api/files/download?path='+q(item.path);var a=node('a');a.href=downloadUrl;a.download=item.name;a.click()};actions.appendChild(b);row.appendChild(actions);results.insertBefore(row,more)});
offset+=items.length;loading=false;status.textContent=docs.length?'Showing '+results.querySelectorAll('.job-card').length+' matching documents':(offset?'No documents in this page. Load more to continue.':'No matching documents found.');
if(items.length===pageSize){more.hidden=false;more.disabled=false;more.textContent='Load more'}else{more.remove()}
}).catch(function(e){if(request!==pageRequest)return;browserEvent('index_page_failed');loading=false;status.textContent=e.message||'Document search failed.';more.hidden=false;more.disabled=false;more.textContent=offset?'Retry loading more':'Retry'})}
more.onclick=loadNext;loadNext();
}
function renderSearch(){var root=$('dynamicView'),toolbar=node('div','feature-toolbar'),input=node('input'),button=node('button','btn primary','Search');input.type='search';input.placeholder='Search files and folders';button.onclick=function(){runGlobalSearch(input.value)};input.addEventListener('keydown',function(e){if(e.key==='Enter')runGlobalSearch(input.value)});toolbar.appendChild(input);toolbar.appendChild(button);root.appendChild(toolbar);root.appendChild(emptyBox('Search uses the host index. Start a scan in Host status if results are missing.'))}
function runGlobalSearch(term){
browserEvent('search_submitted');var root=$('dynamicView'),queryTerm=(term||'').trim();if(!queryTerm){root.appendChild(emptyBox('Enter a search term.'));return}root.querySelectorAll(':scope > .empty-inline').forEach(function(x){x.remove()});
var request=++pageRequest,offset=0,pageSize=100,loading=false,results=root.querySelector('.search-results');
if(!results){results=node('div','search-results');root.appendChild(results)}results.textContent='';var status=emptyBox('Searching…'),more=node('button','btn','Load more');results.appendChild(status);more.hidden=true;results.appendChild(more);
function loadNext(){if(loading||request!==pageRequest)return;if(offset>0)browserEvent('index_page_requested');loading=true;more.disabled=true;more.textContent='Loading…';
api('/api/index/files?q='+q(queryTerm)+'&limit='+pageSize+'&offset='+offset).then(function(r){return r.json()}).then(function(data){
if(request!==pageRequest)return;var items=data.items||[];items.forEach(function(item){var row=node('div','card job-card'),head=node('div','job-head');head.appendChild(node('strong','',item.name));head.appendChild(node('span','pill',item.type));row.appendChild(head);row.appendChild(node('div','job-meta',item.path+' · '+formatSize(item.size)));var actions=node('div','job-actions'),open=node('button','btn','Open in Files');open.onclick=function(){currentVolume=item.volume&&item.volume!=='internal'?item.volume:'internal';currentPath=item.path.split('/').slice(0,item.type==='directory'?undefined:-1).join('/');switchView('files')};actions.appendChild(open);if(item.type!=='directory'){var dl=node('button','btn','Download');dl.onclick=function(){var vol=item.volume&&item.volume!=='internal'?item.volume:null;downloadUrl(vol?'/api/storage/download?volume='+q(vol)+'&path='+q(item.path):'/api/files/download?path='+q(item.path),item.name)};actions.appendChild(dl)}row.appendChild(actions);results.insertBefore(row,more)});
offset+=items.length;loading=false;status.textContent=offset?('Showing '+results.querySelectorAll('.job-card').length+' results'):'No matching files or folders.';
if(items.length===pageSize){more.hidden=false;more.disabled=false;more.textContent='Load more'}else{more.remove()}
}).catch(function(e){if(request!==pageRequest)return;browserEvent('index_page_failed');loading=false;status.textContent=e.message||'Search failed.';more.hidden=false;more.disabled=false;more.textContent=offset?'Retry loading more':'Retry'})}
more.onclick=loadNext;loadNext();
}
function renderDownloads(silent){var root=$('dynamicView');if(!silent)root.textContent='';if(!silent){var toolbar=node('div','feature-toolbar'),input=node('input'),add=node('button','btn primary','Add URL download');input.type='url';input.placeholder='https://example.com/file.zip';add.onclick=function(){if(!input.value.trim())return;api('/api/downloads',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({url:input.value.trim()})}).then(function(){browserEvent('url_download_added');input.value='';renderDownloads()}).catch(showError)};toolbar.appendChild(input);toolbar.appendChild(add);root.appendChild(toolbar);root.appendChild(sectionTitle('Download queue'))}api('/api/downloads').then(function(r){return r.json()}).then(function(data){if(currentView!=='downloads')return;var old=root.querySelector('.job-list');if(old)old.remove();var list=node('div','job-list');(data.items||[]).forEach(function(job){var card=node('article','card job-card'),head=node('div','job-head');head.appendChild(node('strong','',job.file_name));head.appendChild(node('span','pill',job.status));card.appendChild(head);card.appendChild(node('div','job-meta',(job.destination_path||'Waiting for destination')+' · '+formatSize(job.downloaded_bytes||0)+(job.total_bytes?' / '+formatSize(job.total_bytes):'')));var progress=node('div','progress-track'),fill=node('span');fill.style.width=job.total_bytes?Math.min(100,job.downloaded_bytes*100/job.total_bytes)+'%':(job.status==='completed'?'100%':'0%');progress.appendChild(fill);card.appendChild(progress);var actions=node('div','job-actions');[['Pause','pause'],['Resume','resume'],['Cancel','cancel'],['Remove','remove']].forEach(function(pair){var b=node('button','btn quiet',pair[0]);b.onclick=function(){var url='/api/downloads/'+q(job.id);if(pair[1]==='remove'){api(url,{method:'DELETE'}).then(function(){browserEvent('url_download_action');renderDownloads()}).catch(showError)}else api(url+'/'+pair[1],{method:'POST'}).then(function(){browserEvent('url_download_action');renderDownloads()}).catch(showError)};actions.appendChild(b)});card.appendChild(actions);if(job.error)card.appendChild(node('div','status error',job.error));list.appendChild(card)});if(!list.children.length)list.appendChild(emptyBox('No URL downloads yet. Add a URL above to let the host fetch it.'));root.appendChild(list)}).catch(function(e){if(currentView==='downloads')showError(e)})}
function renderHostTransferJobs(){
  var root=$('hostTransferList');if(!root)return;
  api('/api/downloads').then(function(r){return r.json()}).then(function(data){
    if(currentView!=='transfers')return;
    root.textContent='';
    (data.items||[]).forEach(function(job){
      var card=node('article','card job-card'),head=node('div','job-head');
      head.appendChild(node('strong','',job.file_name));
      head.appendChild(node('span','pill',job.status));
      card.appendChild(head);
      card.appendChild(node('div','job-meta',(job.destination_path||'Waiting for destination')+' · '+formatSize(job.downloaded_bytes||0)+(job.total_bytes?' / '+formatSize(job.total_bytes):'')));
      var progress=node('div','progress-track'),fill=node('span');
      fill.style.width=job.total_bytes?Math.min(100,job.downloaded_bytes*100/job.total_bytes)+'%':(job.status==='completed'?'100%':'0%');
      progress.appendChild(fill);card.appendChild(progress);
      var actions=node('div','job-actions');
      [['Pause','pause'],['Resume','resume'],['Cancel','cancel'],['Remove','remove']].forEach(function(pair){
        var button=node('button','btn quiet',pair[0]);
        button.type='button';
        button.onclick=function(){
          var url='/api/downloads/'+q(job.id);
          if(pair[1]==='remove')api(url,{method:'DELETE'}).then(renderHostTransferJobs).catch(showError);
          else api(url+'/'+pair[1],{method:'POST'}).then(renderHostTransferJobs).catch(showError);
        };
        actions.appendChild(button);
      });
      card.appendChild(actions);
      if(job.error)card.appendChild(node('div','status error',job.error));
      root.appendChild(card);
    });
    if(!root.children.length)root.appendChild(emptyBox('No host URL downloads yet. Add a URL in Download manager.'));
  }).catch(function(error){if(currentView==='transfers')root.textContent=error.message||'Could not load host transfers.'});
}
function renderTransfers(){
  var root=$('dynamicView'),toolbar=node('div','feature-toolbar'),refresh=node('button','btn','Refresh'),clear=node('button','btn','Clear finished'),downloads=node('button','btn','Download manager');
  refresh.type='button';clear.type='button';downloads.type='button';
  refresh.onclick=function(){renderBrowserTransferList();renderHostTransferJobs()};
  clear.onclick=function(){
    transferTasks=transferTasks.filter(function(task){return !['completed','failed','cancelled'].includes(task.status)});
    renderBrowserTransferList();
  };
  downloads.onclick=function(){switchView('downloads')};
  toolbar.appendChild(refresh);toolbar.appendChild(clear);toolbar.appendChild(downloads);
  root.textContent='';
  root.appendChild(node('p','muted-copy','Browser uploads are tracked in this tab. Host URL downloads are managed by PocketLink and remain available across browser sessions.'));
  root.appendChild(toolbar);
  root.appendChild(sectionTitle('Browser uploads'));
  var uploads=node('div','job-list');uploads.id='browserTransferList';root.appendChild(uploads);
  root.appendChild(sectionTitle('Host URL downloads'));
  var hostJobs=node('div','job-list');hostJobs.id='hostTransferList';root.appendChild(hostJobs);
  renderBrowserTransferList();
  renderHostTransferJobs();
}
function applyWebTheme(theme){
  var selected=theme==='light'?'light':'dark';
  document.documentElement.dataset.theme=selected;
  var control=$('web-setting-appearance');if(control)control.value=selected;
  try{localStorage.setItem('pocketlink-web-theme',selected)}catch(error){}
}
function webPreferencesKey(){return 'pocketlink.web.preferences.'+location.host}
function loadWebPreferences(){
  try{
    var saved=JSON.parse(localStorage.getItem(webPreferencesKey())||'{}');
    if(saved&&typeof saved==='object'){
      if(typeof saved.discoverRegion==='string'&&/^[A-Z]{2}$/.test(saved.discoverRegion))webPreferences.discoverRegion=saved.discoverRegion;
      if(Number.isFinite(saved.playerVolume))webPreferences.playerVolume=Math.max(0,Math.min(1,saved.playerVolume));
      if(typeof saved.autoplayNext==='boolean')webPreferences.autoplayNext=saved.autoplayNext;
      if([0.5,0.75,1,1.25,1.5,2].includes(Number(saved.videoSpeed)))webPreferences.videoSpeed=Number(saved.videoSpeed);
    }
  }catch(error){}
  playerAudio.volume=webPreferences.playerVolume;
}
function saveWebPreferences(){
  try{localStorage.setItem(webPreferencesKey(),JSON.stringify(webPreferences))}catch(error){}
}
function renderWebSettings(){
  var root=$('dynamicView'),grid=node('div','web-settings-grid'),status=node('div','status');
  function setting(title,description,control){
    var card=node('section','card web-setting'),id='web-setting-'+title.toLowerCase().replace(/[^a-z0-9]+/g,'-'),label=node('label','',title);
    control.id=id;label.htmlFor=id;
    card.appendChild(label);
    card.appendChild(node('small','',description));
    card.appendChild(control);
    grid.appendChild(card);
  }
  var theme=node('select','settings-select');
  [['dark','Dark'],['light','Light']].forEach(function(entry){var option=node('option','',entry[1]);option.value=entry[0];theme.appendChild(option)});
  theme.value=document.documentElement.dataset.theme==='light'?'light':'dark';
  theme.onchange=function(){applyWebTheme(theme.value);status.textContent='Appearance saved.'};
  setting('Appearance','Choose the color scheme used by this browser.',theme);
  var region=node('select','settings-select');
  [['IN','India'],['US','United States'],['GB','United Kingdom'],['CA','Canada'],['AU','Australia'],['JP','Japan'],['KR','South Korea'],['DE','Germany'],['FR','France']].forEach(function(entry){var option=node('option','',entry[1]+' ('+entry[0]+')');option.value=entry[0];region.appendChild(option)});
  region.value=webPreferences.discoverRegion;
  region.onchange=function(){webPreferences.discoverRegion=region.value;saveWebPreferences();status.textContent='Discover region saved.'};
  setting('Discover region','Used for YouTube Music recommendations, search and radio.',region);
  var volume=node('input','settings-range');
  volume.type='range';volume.min='0';volume.max='1';volume.step='0.05';volume.value=String(webPreferences.playerVolume);
  volume.oninput=function(){webPreferences.playerVolume=Number(volume.value);playerAudio.volume=webPreferences.playerVolume;saveWebPreferences();status.textContent='Player volume: '+Math.round(webPreferences.playerVolume*100)+'%'};
  setting('Music player volume','Controls the persistent music player in this browser.',volume);
  var autoplay=node('input','');
  autoplay.type='checkbox';autoplay.checked=webPreferences.autoplayNext;
  autoplay.onchange=function(){webPreferences.autoplayNext=autoplay.checked;saveWebPreferences();status.textContent='Autoplay next '+(autoplay.checked?'enabled':'disabled')+'.'};
  setting('Autoplay next track','Automatically advance when the current track finishes.',autoplay);
  var speed=node('select','settings-select');
  [0.5,0.75,1,1.25,1.5,2].forEach(function(value){var option=node('option','',value+'×');option.value=String(value);speed.appendChild(option)});
  speed.value=String(webPreferences.videoSpeed);
  speed.onchange=function(){webPreferences.videoSpeed=Number(speed.value);saveWebPreferences();status.textContent='Default video speed saved.'};
  setting('Default video speed','Applied whenever a video is opened.',speed);
  var actions=node('div','feature-toolbar'),clear=node('button','btn','Clear browser favourites'),reset=node('button','btn danger','Reset web preferences');
  clear.type='button';reset.type='button';
  clear.onclick=function(){
    try{var prefix='pocketlink.web.favorites.'+location.host+'.';for(var i=localStorage.length-1;i>=0;i--){var key=localStorage.key(i);if(key&&key.indexOf(prefix)===0)localStorage.removeItem(key)}}catch(error){}
    mediaFavoriteMemory={};status.textContent='Browser media favourites cleared.';
  };
  reset.onclick=function(){
    webPreferences={discoverRegion:'IN',playerVolume:1,autoplayNext:true,videoSpeed:1};
    saveWebPreferences();playerAudio.volume=1;applyWebTheme('dark');
    theme.value='dark';region.value='IN';volume.value='1';autoplay.checked=true;speed.value='1';
    status.textContent='Web preferences reset.';
  };
  actions.appendChild(clear);actions.appendChild(reset);
  root.textContent='';
  root.appendChild(node('p','muted-copy','These preferences are stored only in this browser. Host security, network, storage permissions and server configuration remain managed in Host → Modules and Settings in the PocketLink app.'));
  root.appendChild(grid);root.appendChild(actions);root.appendChild(status);
}
function renderRemoteManagement(){
 var root=$('dynamicView');root.textContent='';
 var status=node('div','status');status.setAttribute('role','status');root.appendChild(status);
 function panel(title,description){var p=node('section','card host-panel');p.style.margin='14px 0';p.appendChild(node('h2','',title));p.appendChild(node('p','muted-copy',description));root.appendChild(p);return p}
 function button(parent,label,action,primary){var b=node('button','btn'+(primary?' primary':''),label);b.type='button';b.onclick=action;parent.appendChild(b);return b}
 function toggle(parent,label,initial,onchange){var wrap=node('label','kv'),text=node('strong','',label),input=node('input');input.type='checkbox';input.checked=!!initial;input.onchange=function(){input.disabled=true;Promise.resolve(onchange(input.checked)).then(function(){status.textContent=label+' updated.'}).catch(function(e){input.checked=!input.checked;status.textContent=e.message||'Update failed';status.className='status error'}).finally(function(){input.disabled=false})};wrap.appendChild(text);wrap.appendChild(input);parent.appendChild(wrap);return input}
 function request(path,method,body){return api(path,{method:method,headers:body?{'Content-Type':'application/json'}:{},body:body?JSON.stringify(body):undefined}).then(function(r){return r.json()})}
 var webdav=panel('WebDAV','Control authenticated WebDAV access. Write access should be enabled only when required.');
 var dlna=panel('DLNA','Discover this Host on the private local network. This does not expose DLNA through Cloudflare.');
 var trans=panel('Media transcoding','Enable or disable Host-side media transcoding.');
 var cloud=panel('Cloudflare connection','Configure the optional Cloudflare tunnel. Secrets are write-only and are never displayed.');
 var mcp=panel('MCP integration','Manage the Host MCP server and revoke paired clients. New pairing and sensitive approvals remain Host-local.');
 var diag=panel('Diagnostics','Review the latest Host diagnostic events. Sensitive credentials are not returned.');
 function loadWebDav(){request('/api/network-sharing/webdav','GET').then(function(d){webdav.querySelectorAll('.kv').forEach(function(x){x.remove()});toggle(webdav,'Enabled',d.enabled,function(v){return request('/api/network-sharing/webdav','POST',{enabled:v,read_enabled:d.read_enabled,write_enabled:d.write_enabled})});toggle(webdav,'Read access',d.read_enabled,function(v){return request('/api/network-sharing/webdav','POST',{enabled:d.enabled,read_enabled:v,write_enabled:d.write_enabled})});toggle(webdav,'Write access',d.write_enabled,function(v){return request('/api/network-sharing/webdav','POST',{enabled:d.enabled,read_enabled:d.read_enabled,write_enabled:v})});webdav.appendChild(node('p','muted-copy','Port '+d.port+' · '+d.path+' · '+(d.running?'Running':'Stopped')+' · '+d.access))}).catch(function(e){webdav.appendChild(node('p','status error',e.message))})}
 function loadDlna(){request('/api/network-sharing/dlna','GET').then(function(d){toggle(dlna,'Enabled',d.enabled,function(v){return request('/api/network-sharing/dlna','POST',{enabled:v})});dlna.appendChild(node('p','muted-copy','HTTP '+d.port+' · Discovery UDP '+d.discovery_port+' · '+(d.running?'Running':'Stopped')+' · '+d.access))}).catch(function(e){dlna.appendChild(node('p','status error',e.message))})}
 function loadTrans(){request('/api/network-sharing/transcoding','GET').then(function(d){toggle(trans,'Enabled',d.enabled,function(v){return request('/api/network-sharing/transcoding','POST',{enabled:v})})}).catch(function(e){trans.appendChild(node('p','status error',e.message))})}
 function loadCloud(){request('/api/remote/cloudflare','GET').then(function(d){var mode=node('select','settings-select');[['permanent','Permanent'],['quick','Quick Tunnel']].forEach(function(x){var o=node('option','',x[1]);o.value=x[0];mode.appendChild(o)});mode.value=d.mode||'permanent';var url=node('input','field-input');url.placeholder='https://your-worker.example.workers.dev';url.value=d.worker_url||'';url.setAttribute('aria-label','Cloudflare Worker URL');var secret=node('input','field-input');secret.type='password';secret.placeholder=d.has_secret?'Secret configured — leave blank to retain':'Cloudflare secret';secret.setAttribute('aria-label','Cloudflare secret');var auto=node('input');auto.type='checkbox';auto.checked=!!d.auto_start;var fields=node('div','ai-manager-form');fields.appendChild(mode);fields.appendChild(url);fields.appendChild(secret);fields.appendChild(auto);fields.appendChild(node('span','muted-copy','Auto-start'));cloud.appendChild(fields);button(cloud,'Save settings',function(){request('/api/remote/cloudflare/config','POST',{mode:mode.value,worker_url:url.value,secret:secret.value,auto_start:auto.checked}).then(function(){secret.value='';status.textContent='Cloudflare settings saved.';loadCloudStatus()}).catch(function(e){status.textContent=e.message;status.className='status error'})},true);button(cloud,'Start',function(){request('/api/remote/cloudflare/start','POST').then(loadCloudStatus).catch(function(e){status.textContent=e.message;status.className='status error'})});button(cloud,'Stop',function(){request('/api/remote/cloudflare/stop','POST').then(loadCloudStatus).catch(function(e){status.textContent=e.message;status.className='status error'})});var state=node('p','muted-copy','Status: '+(d.status.state||'unknown'));state.id='cloudflare-web-status';cloud.appendChild(state)}).catch(function(e){cloud.appendChild(node('p','status error',e.message))})}
 function loadCloudStatus(){request('/api/remote/cloudflare','GET').then(function(d){var s=$('cloudflare-web-status');if(s)s.textContent='Status: '+(d.status.state||'unknown')+(d.status.publicUrl?' · '+d.status.publicUrl:'')})}
 function loadMcp(){request('/api/remote/mcp','GET').then(function(d){var state=d.status||{};toggle(mcp,'MCP server enabled',state.enabled,function(v){return request('/api/remote/mcp','POST',{enabled:v})});(d.clients||[]).forEach(function(client){var row=node('div','kv'),label=node('span','',client.label+' · '+(client.scopes||[]).join(', ')),revoke=node('button','btn danger','Revoke');revoke.type='button';revoke.onclick=function(){if(!confirm('Revoke '+client.label+'?'))return;request('/api/remote/mcp/clients?id='+q(client.id),'DELETE').then(function(){switchView('remote')}).catch(function(e){status.textContent=e.message;status.className='status error'})};row.appendChild(label);row.appendChild(revoke);mcp.appendChild(row)});(d.pending_approvals||[]).forEach(function(item){var row=node('div','kv'),label=node('span','',item.tool_name+' · pending approval'),reject=node('button','btn danger','Reject');reject.type='button';reject.onclick=function(){request('/api/remote/mcp/approvals?id='+q(item.id),'DELETE').then(function(){switchView('remote')}).catch(function(e){status.textContent=e.message;status.className='status error'})};row.appendChild(label);row.appendChild(reject);mcp.appendChild(row)});if(!(d.clients||[]).length)mcp.appendChild(node('p','muted-copy','No paired clients.'))}).catch(function(e){mcp.appendChild(node('p','status error',e.message))})}
 function loadDiagnostics(){request('/api/diagnostics','GET').then(function(d){var list=node('div','job-list');(d.items||[]).slice().reverse().forEach(function(item){var row=node('article','card job-card');row.appendChild(node('strong','',String(item.level||'INFO')+' · '+String(item.component||'system')));row.appendChild(node('p','muted-copy',String(item.message||'Event')));list.appendChild(row)});if(!list.children.length)list.appendChild(node('p','muted-copy','No diagnostic events.'));diag.appendChild(list);button(diag,'Refresh diagnostics',function(){switchView('remote')});button(diag,'Clear diagnostics',function(){if(!confirm('Clear the Host diagnostic journal?'))return;request('/api/diagnostics','DELETE').then(function(){switchView('remote')}).catch(function(e){status.textContent=e.message;status.className='status error'})})}).catch(function(e){diag.appendChild(node('p','status error',e.message))})}
 loadWebDav();loadDlna();loadTrans();loadCloud();loadMcp();loadDiagnostics();
 root.appendChild(node('p','muted-copy','Android runtime permissions, SAF grants, USB access, Host login credential rotation and core Host service lifecycle remain Host-device operations. This browser view only exposes settings backed by authenticated Host APIs.'));
}
function renderHostStatus(){var root=$('dynamicView');root.textContent='';var grid=node('div','workspace-grid');root.appendChild(grid);var panels=node('div','workspace-grid');root.appendChild(panels);var scan=node('button','btn primary','Scan media and files');scan.onclick=function(){scan.disabled=true;browserEvent('index_scan_requested');api('/api/index/scan',{method:'POST'}).then(function(){renderHostStatus()}).catch(showError).finally(function(){scan.disabled=false})};var refresh=node('button','btn','Refresh status');refresh.onclick=function(){switchView('host')};var actions=node('div','feature-toolbar');actions.appendChild(scan);actions.appendChild(refresh);root.appendChild(actions);Promise.all([api('/api/system/telemetry').then(function(r){return r.json()}),api('/api/storage/volumes').then(function(r){return r.json()}),api('/api/index/status').then(function(r){return r.json()})]).then(function(values){var t=values[0],v=values[1].items||[],ix=values[2],d=t.device||{},cpu=t.cpu||{},mem=t.memory||{},storage=t.storage||{},bat=t.battery||{};[['Device',d.manufacturer+' '+d.model],['Android',d.android_version+' (API '+d.sdk+')'],['CPU',cpu.model||'Unavailable'],['CPU usage',cpu.usage_percent==null?cpu.usage_status:Math.round(cpu.usage_percent)+'%'],['Memory',mem.usage_percent==null?'Unavailable':Math.round(mem.usage_percent)+'% used'],['Internal storage',storage.available_bytes==null?'Unavailable':formatSize(storage.available_bytes)+' free'],['Battery',bat.percent==null?'Unavailable':bat.percent+'% · '+bat.status],['Index',ix.state||'Unknown'],['Indexed files',String(ix.file_count||ix.files_count||0)],['Last successful scan',ix.last_successful_at?new Date(ix.last_successful_at).toLocaleString():'Not reported']].forEach(function(x){grid.appendChild(metric(x[0],x[1]||'Unavailable',''))});var panel=node('section','card host-panel');panel.appendChild(node('h2','','Storage volumes'));v.forEach(function(vol){var row=node('div','kv');row.appendChild(node('strong','',vol.name));row.appendChild(node('span','',!vol.available?'Unavailable':vol.writable?'Writable':'Read only'));panel.appendChild(row)});if(!v.length)panel.appendChild(node('p','muted-copy','No removable volumes are currently available.'));panels.appendChild(panel);var ixPanel=node('section','card host-panel');ixPanel.appendChild(node('h2','','Media index'));ixPanel.appendChild(node('p','muted-copy',(ix.state||'unknown')+' · '+(ix.current_source||'No active scan')));ixPanel.appendChild(node('p','muted-copy','A scan runs on the host and can take time on large storage volumes.'));panels.appendChild(ixPanel)}).catch(showError)}


document.querySelectorAll('[data-view]').forEach(function(button){button.addEventListener('click',function(){switchView(button.dataset.view)})});
var originalShowApp=showApp;showApp=function(){ $('password').type='password';$('togglePasswordVisibility').setAttribute('aria-label','Show password');$('togglePasswordVisibility').setAttribute('aria-pressed','false');$('password').value='';loginView.style.display='none';appView.hidden=false;switchView('home') };

fetch('/api/auth/config',{cache:'no-store'}).then(function(r){if(!r.ok)throw new Error('Could not load server login settings');return r.json()}).then(function(config){if(config&&typeof config.username==='string')$('username').value=config.username}).catch(function(){});
 var passwordInput=$('password'),passwordToggle=$('togglePasswordVisibility');passwordToggle.addEventListener('click',function(){var visible=passwordInput.type==='password';passwordInput.type=visible?'text':'password';passwordToggle.setAttribute('aria-label',visible?'Hide password':'Show password');passwordToggle.setAttribute('aria-pressed',String(visible))});$('loginForm').addEventListener('submit',function(e){e.preventDefault();var user=$('username').value,password=$('password').value;var button=$('loginButton');button.disabled=true;$('loginError').textContent='';credential=btoa(unescape(encodeURIComponent(user+':'+password)));password='';api('/api/auth/check').then(showApp).catch(function(err){credential=null;if(err.message==='Unauthorized')$('loginError').textContent='Incorrect username or password.';else $('loginError').textContent=err.message}).finally(function(){button.disabled=false})});
$('logoutButton').onclick=function(){var button=this;button.disabled=true;fetch('/api/auth/logout',{method:'POST',credentials:'same-origin',cache:'no-store'}).catch(function(){}).finally(function(){credential=null;currentPath='';currentVolume='internal';showLogin('');button.disabled=false})};
$('storageSelect').onchange=function(){currentVolume=this.value;currentPath='';renderStorageMeta();loadFiles().catch(showError)};
$('searchInput').oninput=renderFiles;
$('upButton').onclick=function(){if(!currentPath)return;var i=currentPath.lastIndexOf('/');currentPath=i<0?'':currentPath.slice(0,i);loadFiles()};
$('newFolderButton').onclick=createFolder;
$('uploadButton').onclick=function(){$('fileInput').click()};
$('fileInput').onchange=function(){uploadFiles(this.files);this.value=''};

$('refreshButton').onclick=refresh;
$('themeButton').onclick=function(){applyWebTheme(document.documentElement.dataset.theme==='light'?'dark':'light')};
function isMobileNavigation(){return window.matchMedia('(max-width: 850px)').matches}
function closeSidebar(restoreFocus){
  var wasOpen=$('sidebar').classList.contains('open');
  $('sidebar').classList.remove('open');
  $('sidebarScrim').classList.remove('open');
  $('menuButton').setAttribute('aria-expanded','false');
  document.body.classList.remove('navigation-open');
  if(restoreFocus&&wasOpen&&isMobileNavigation())$('menuButton').focus();
}
$('menuButton').onclick=function(){
  var opening=!$('sidebar').classList.contains('open');
  $('sidebar').classList.toggle('open',opening);
  $('sidebarScrim').classList.toggle('open',opening);
  $('menuButton').setAttribute('aria-expanded',opening?'true':'false');
  document.body.classList.toggle('navigation-open',opening);
  if(opening&&isMobileNavigation()){
    var first=$('sidebar').querySelector('.nav-item:not([disabled])');
    if(first)first.focus();
  }
};
$('sidebarScrim').onclick=function(){closeSidebar(true)};
$('closePreview').onclick=closePreview;
$('playerPrev').onclick=previousPlayerTrack;
$('playerNext').onclick=nextPlayerTrack;
$('playerToggle').onclick=togglePlayerPlayback;
$('playerOpen').onclick=openNowPlaying;
$('playerOpenNow').onclick=openNowPlaying;
$('nowPlayingPrev').onclick=previousPlayerTrack;
$('nowPlayingNext').onclick=nextPlayerTrack;
$('nowPlayingToggle').onclick=togglePlayerPlayback;
$('closeNowPlaying').onclick=closeNowPlaying;
$('showQueue').onclick=function(){var opening=$('playerQueueList').hidden;$('playerQueueList').hidden=!opening;this.setAttribute('aria-expanded',opening?'true':'false')};
$('nowPlayingSeek').onpointerdown=function(){playerSeeking=true};
$('nowPlayingSeek').onpointerup=function(){playerSeeking=false};
$('nowPlayingSeek').onpointercancel=function(){playerSeeking=false};
$('nowPlayingSeek').oninput=function(){if(Number.isFinite(playerAudio.duration)&&playerAudio.duration>0)playerAudio.currentTime=(Number(this.value)/1000)*playerAudio.duration};
$('loadPlayerLyrics').onclick=loadPlayerLyrics;
$('discoverRadioButton').onclick=function(){
  if(!playerTrack||playerTrack.kind!=='discover')return;
  var seed=playerTrack.videoId;
  $('nowPlayingStatus').textContent='Loading radio recommendations…';
  api('/api/discover/radio?video_id='+q(seed)+'&limit=25&region='+q(webPreferences.discoverRegion)).then(function(r){return r.json()}).then(function(tracks){
    if(tracks&&tracks.length)startPlayerQueue(tracks.map(discoverTrackFrom),0);
    else $('nowPlayingStatus').textContent='No radio recommendations were returned.';
  }).catch(function(error){$('nowPlayingStatus').textContent=error.message||'Could not load radio recommendations.'});
};
$('closeVideoPlayer').onclick=closeVideoPlayer;
$('videoPlayerModal').onclick=function(event){if(event.target===$('videoPlayerModal'))closeVideoPlayer()};
$('videoSpeed').onchange=function(){$('videoElement').playbackRate=Number(this.value)||1};

$('previewModal').onclick=function(e){if(e.target===$('previewModal'))closePreview()};
document.addEventListener('keydown',function(e){
  if(e.key==='Escape'){
    closePreview();closeVideoPlayer();closeNowPlaying();closeSidebar(true);
  }
  if(e.key==='Tab'&&isMobileNavigation()&&$('sidebar').classList.contains('open')){
    var focusable=$('sidebar').querySelectorAll('button:not([disabled]),a[href],input:not([disabled]),select:not([disabled]),[tabindex]:not([tabindex="-1"])');
    if(!focusable.length)return;
    var first=focusable[0],last=focusable[focusable.length-1];
    if(e.shiftKey&&document.activeElement===first){e.preventDefault();last.focus()}
    else if(!e.shiftKey&&document.activeElement===last){e.preventDefault();first.focus()}
  }
});
try{var theme=localStorage.getItem('pocketlink-web-theme');if(theme==='light')document.documentElement.dataset.theme='light'}catch(e){}
loadWebPreferences();
// Restore the authenticated same-origin HttpOnly session after refresh/reopen.
// Never persist the password or session token in JavaScript-readable storage.
fetch('/api/auth/check',{credentials:'same-origin',cache:'no-store'})
  .then(function(response){return response.ok?response.json():null})
  .then(function(session){if(session&&session.authenticated===true)showApp()})
  .catch(function(){});
})();
</script>
</body>
</html>
""".trimIndent()
}
