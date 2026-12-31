// 웹 푸시(RFC 8291 암호화 + RFC 8292 VAPID)를 브라우저 표준 암호 기능만으로 구현. Deno와 Node에서 똑같이 돌아가요.
const te = new TextEncoder();
export const b64u = b => btoa(String.fromCharCode(...new Uint8Array(b))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
export const unb64u = s => Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/")), c => c.charCodeAt(0));
const cat = (...a) => { const o = new Uint8Array(a.reduce((n, x) => n + x.length, 0)); let i = 0; for (const x of a) { o.set(x, i); i += x.length; } return o; };
const EC = { name: "ECDH", namedCurve: "P-256" }, SIG = { name: "ECDSA", namedCurve: "P-256" };

export async function newVapid() {
  const k = await crypto.subtle.generateKey(SIG, true, ["sign", "verify"]);
  return { pub: b64u(await crypto.subtle.exportKey("raw", k.publicKey)), jwk: await crypto.subtle.exportKey("jwk", k.privateKey) };
}
async function hkdf(salt, ikm, info, len) {
  const k = await crypto.subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info }, k, len * 8));
}
export async function encrypt(text, p256dh, auth) {
  const ua = unb64u(p256dh), me = await crypto.subtle.generateKey(EC, true, ["deriveBits"]);
  const pub = new Uint8Array(await crypto.subtle.exportKey("raw", me.publicKey));
  const peer = await crypto.subtle.importKey("raw", ua, EC, false, []);
  const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: "ECDH", public: peer }, me.privateKey, 256));
  const ikm = await hkdf(unb64u(auth), shared, cat(te.encode("WebPush: info\0"), ua, pub), 32);
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const cek = await hkdf(salt, ikm, te.encode("Content-Encoding: aes128gcm\0"), 16), nonce = await hkdf(salt, ikm, te.encode("Content-Encoding: nonce\0"), 12);
  const key = await crypto.subtle.importKey("raw", cek, "AES-GCM", false, ["encrypt"]);
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv: nonce }, key, cat(te.encode(text), new Uint8Array([2]))));
  return cat(salt, new Uint8Array([0, 0, 16, 0, pub.length]), pub, ct); // 레코드 크기 4096
}
export async function vapidHeader(endpoint, vapid, sub) {
  const j = o => b64u(te.encode(JSON.stringify(o)));
  const body = j({ typ: "JWT", alg: "ES256" }) + "." + j({ aud: new URL(endpoint).origin, exp: Math.floor(Date.now() / 1000) + 43200, sub });
  const k = await crypto.subtle.importKey("jwk", vapid.jwk, SIG, false, ["sign"]);
  return `vapid t=${body}.${b64u(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, k, te.encode(body)))}, k=${vapid.pub}`;
}
export async function send(sub, payload, vapid, contact) { // "ok" | "gone" | "fail"
  try {
    const r = await fetch(sub.endpoint, { method: "POST", redirect: "error", signal: AbortSignal.timeout(10000), body: await encrypt(JSON.stringify(payload), sub.p256dh, sub.auth),
      headers: { TTL: "86400", Urgency: "high", "Content-Encoding": "aes128gcm", "Content-Type": "application/octet-stream", Authorization: await vapidHeader(sub.endpoint, vapid, contact) } });
    if (r.ok) return "ok";
    console.warn("push", r.status, new URL(sub.endpoint).host, (await r.text()).slice(0, 160));
    return r.status === 404 || r.status === 410 ? "gone" : "fail";
  } catch (e) { console.warn("push error", String(e)); return "fail"; }
}
