/* 하나해 FC 앱: 폰 알림 받기 + 인터넷이 끊겼을 때 마지막 화면 보여주기 */
const CACHE="hhfc-v33", SHELL=["./","club.css","club.js","tactic.js","poster.js","club-config.js","manifest.webmanifest","icon-192.png","crest.webp","kit-back.webp","kit-front.webp"];
self.addEventListener("install",e=>{ e.waitUntil(caches.open(CACHE).then(c=>c.addAll(SHELL)).catch(()=>{})); self.skipWaiting(); });
self.addEventListener("activate",e=>e.waitUntil(Promise.all([self.clients.claim(),caches.keys().then(ks=>Promise.all(ks.filter(k=>k.startsWith("hhfc-")&&k!==CACHE&&k!=="hhfc-font").map(k=>caches.delete(k))))])));
self.addEventListener("fetch",e=>{ const r=e.request, u=new URL(r.url); // 항상 인터넷 먼저. 안 될 때만 저장해 둔 것
  if(r.method==="GET"&&(r.destination==="font"||u.host==="fonts.googleapis.com")){ e.respondWith(caches.open("hhfc-font").then(async c=>{ const h=await c.match(r.url); if(h) return h; const x=await fetch(r); if(x.ok||x.type==="opaque") c.put(r.url,x.clone()); return x; })); return; } // 글꼴은 한 번만 받아요
  if(r.method!=="GET"||u.origin!==location.origin||r.cache==="no-store") return;
  const q=r.mode==="navigate"?new Request(r.url,{cache:"no-cache",credentials:"same-origin"}):r.destination==="script"||r.destination==="style"?new Request(r,{cache:"no-cache"}):r; // 새로 올린 화면과 코드를 바로 받아요 (안 그러면 10분 동안 옛 화면이 나와요)
  e.respondWith(fetch(q).then(x=>{ if(x.ok&&!u.search.includes("v=")){ const y=x.clone(); caches.open(CACHE).then(c=>c.put(r.mode==="navigate"?u.origin+u.pathname:r,y)).catch(()=>{}); } return x; })
    .catch(async err=>{ const c=await caches.match(r.mode==="navigate"?u.origin+u.pathname:r,{ignoreSearch:true}); if(c) return c; throw err; })); });
self.addEventListener("push",e=>{ let d={}; try{ d=e.data.json(); }catch(_){}
  e.waitUntil(self.registration.showNotification(d.title||"하나해 FC",{body:d.body||"",icon:"icon-192.png",badge:"icon-192.png",tag:d.id?"n"+d.id:undefined,data:{url:d.url||"#home"},lang:"ko"})
    .then(()=>self.clients.matchAll({type:"window"})).then(cs=>cs.forEach(c=>c.postMessage({type:"refresh"})))); });
self.addEventListener("notificationclick",e=>{ e.notification.close(); const h=(e.notification.data||{}).url||"#home";
  e.waitUntil(self.clients.matchAll({type:"window",includeUncontrolled:true}).then(cs=>{ const c=cs.find(x=>new URL(x.url).pathname.startsWith(new URL(self.registration.scope).pathname)); if(c){ c.postMessage({type:"go",hash:h}); return c.focus(); } return self.clients.openWindow(self.registration.scope+h); })); });
