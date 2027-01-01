// Supabase Edge Function "tactic": 감독 글을 Gemini 무료 구간으로 정리해요. 임원만 쓸 수 있고, 키는 서버 비밀 값에만 있어요.
// 비밀 값: GEMINI_API_KEY(필수), GEMINI_MODEL(안 넣으면 gemini-3.5-flash-lite). 안 되면 앱이 원래 엔진으로 만들어요.
import { SYSTEM, SCHEMA, ask, clean, dropForm } from "./prompt.js";
const env = (k: string) => Deno.env.get(k) || "";
const H = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "content-type, apikey, authorization", "Access-Control-Allow-Methods": "POST, OPTIONS" };
const out = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { ...H, "Content-Type": "application/json" } });
Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: H });
  if (req.method !== "POST") return out({ error: "BAD" }, 405);
  const b = await req.json().catch(() => null), text = String(b?.text || "").trim().slice(0, 1500);
  if (text.length < 2) return out({ error: "BAD" }, 400);
  const url = env("SUPABASE_URL"), key = env("SUPABASE_SERVICE_ROLE_KEY"), ai = env("GEMINI_API_KEY");
  if (!ai) return out({ error: "NOKEY" }, 503);
  // 임원인지 보고, 하루 횟수를 세요
  const t = await fetch(`${url}/rest/v1/rpc/club_ai_take`, { method: "POST", headers: { apikey: key, Authorization: `Bearer ${key}`, "Content-Type": "application/json" }, body: JSON.stringify({ k: String(b?.admin || "") }) });
  if (!t.ok) { const m = (await t.json().catch(() => null))?.message; return out({ error: m === "ADMIN" || m === "MANYAI" ? m : "SERVER" }, m === "ADMIN" ? 401 : m === "MANYAI" ? 429 : 500); }
  try {
    const call = () => fetch(`${env("GEMINI_URL") || "https://generativelanguage.googleapis.com"}/v1beta/models/${env("GEMINI_MODEL") || "gemini-3.5-flash-lite"}:generateContent`, {
      method: "POST", signal: AbortSignal.timeout(15000), headers: { "x-goog-api-key": ai, "Content-Type": "application/json" },
      body: JSON.stringify({ systemInstruction: { parts: [{ text: SYSTEM }] }, contents: [{ role: "user", parts: [{ text: ask(text) }] }], generationConfig: { temperature: 0.2, maxOutputTokens: 1200, responseMimeType: "application/json", responseJsonSchema: SCHEMA } }) });
    let r = await call(); for (const ms of [1000, 2500]) { if (r.status !== 500 && r.status !== 503) break; await r.body?.cancel(); await new Promise(ok => setTimeout(ok, ms)); r = await call(); } // 구글이 붐빌 때(503)는 잠깐 쉬고 다시
    if (!r.ok) { console.error("gemini", r.status, (await r.text()).slice(0, 300)); return out({ error: r.status === 429 ? "QUOTA" : "AI" }, 502); }
    const j = await r.json(), raw = (j?.candidates?.[0]?.content?.parts || []).filter((p: any) => !p.thought).map((p: any) => p.text || "").join("");
    const c = clean(raw); c.lines = dropForm(c.lines, text); return c.lines.length || c.skipped.length ? out(c) : out({ error: "AI" }, 502);
  } catch (e) { console.error(String(e)); return out({ error: "AI" }, 502); }
});
