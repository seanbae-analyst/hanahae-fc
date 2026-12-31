// Supabase Edge Function "push": 대기 중인 알림을 꺼내 폰으로 보내요. DB의 club.kick()이 부르고, x-club-key가 맞아야만 동작해요.
import { newVapid, send } from "./webpush.js";
const URL_ = Deno.env.get("SUPABASE_URL")!, KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const CONTACT = "https://seanbae-analyst.github.io/hanahae-fc/";
const rpc = async (fn: string, args: unknown) => {
  const r = await fetch(`${URL_}/rest/v1/rpc/${fn}`, { method: "POST", headers: { apikey: KEY, Authorization: `Bearer ${KEY}`, "Content-Type": "application/json" }, body: JSON.stringify(args) });
  if (!r.ok) throw new Error(`${fn} ${r.status} ${await r.text()}`);
  return r.status === 204 ? null : r.json().catch(() => null);
};
Deno.serve(async req => {
  const k = req.headers.get("x-club-key") || "";
  if (req.method !== "POST" || !k) return new Response("no", { status: 401 });
  try {
    let total = 0;
    for (let round = 0; round < 5; round++) {
      let { vapid, jobs } = await rpc("club_push_take", { k });
      if (!vapid) { await rpc("club_push_done", { k, sent: [], failed: [], gone: [], vapid: await newVapid() }); continue; }
      if (!jobs.length) break;
      const sent: number[] = [], failed: number[] = [], gone: string[] = [];
      await Promise.all(jobs.map(async (j: any) => {
        const rs = await Promise.all((j.subs || []).map(async (s: any) => { const r = await send(s, { id: j.id, title: j.title, body: j.body, url: j.url, kind: j.kind }, vapid, CONTACT); if (r === "gone") gone.push(s.endpoint); return r; }));
        (rs.includes("ok") ? sent : failed).push(j.id);
      }));
      await rpc("club_push_done", { k, sent, failed, gone }); total += sent.length;
    }
    return Response.json({ sent: total });
  } catch (e) { console.error(String(e)); return new Response("error", { status: 500 }); }
});
