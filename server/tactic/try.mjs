// 실제 Gemini가 감독 글을 얼마나 잘 정리하는지 재보는 도구. 키는 화면에 안 보이고 어디에도 저장하지 않아요.
// 쓰는 법: node server/tactic/try.mjs  (키를 붙여 넣고 Enter) · 결과는 server/tactic/try-result.json
import fs from "fs"; import { fileURLToPath } from "url"; import { SYSTEM, SCHEMA, ask, clean } from "./prompt.js";
const T = JSON.parse(fs.readFileSync(new URL("./try-texts.json", import.meta.url), "utf8")), model = process.env.GEMINI_MODEL || "gemini-3.5-flash-lite", base = process.env.GEMINI_URL || "https://generativelanguage.googleapis.com", out = fileURLToPath(new URL("./try-result.json", import.meta.url));
const hidden = q => new Promise(ok => { const I = process.stdin; process.stdout.write(q); let s = ""; if (I.isTTY) I.setRawMode(true); I.setEncoding("utf8"); I.resume();
  I.on("data", function f(d) { for (const c of d) { if (c === "\u0003") process.exit(1); if (c === "\r" || c === "\n") { if (I.isTTY) I.setRawMode(false); I.pause(); I.off("data", f); process.stdout.write("\n"); return ok(s.replace(/\x1b\[\d*~/g, "").trim()); } if (c === "\u007f") s = s.slice(0, -1); else s += c; } }); });
const key = await hidden("Gemini 키를 붙여 넣고 Enter (화면에 안 보여요): "); if (!key) { console.log("키가 비어 있어요."); process.exit(1); }
const wait = ms => new Promise(r => setTimeout(r, ms)), res = []; let limit = 0;
for (const [i, text] of T.entries()) { let r, j, t0 = Date.now(), n = 0;
  for (; n < 3; n++) { r = await fetch(`${base}/v1beta/models/${model}:generateContent`, { method: "POST", signal: AbortSignal.timeout(30000), headers: { "x-goog-api-key": key, "Content-Type": "application/json" }, body: JSON.stringify({ systemInstruction: { parts: [{ text: SYSTEM }] }, contents: [{ role: "user", parts: [{ text: ask(text, "4-4-2") }] }], generationConfig: { temperature: 0.2, maxOutputTokens: 1200, responseMimeType: "application/json", responseJsonSchema: SCHEMA } }) }).catch(e => ({ ok: false, status: 0, json: async () => ({ error: { message: String(e.message) } }) }));
    j = await r.json().catch(() => null); if (r.status !== 429) break; limit++; console.log("  무료 한도에 걸려 20초 쉬어요"); await wait(20000); }
  if (!r.ok) { const m = String(j?.error?.message || "").split(key).join("***").slice(0, 200); console.log(`${i + 1}. 실패 ${r.status} ${m}`); res.push({ text, error: r.status, message: m }); if ([400, 401, 403, 404].includes(r.status)) break; continue; }
  let c; try { c = clean((j.candidates?.[0]?.content?.parts || []).filter(p => !p.thought).map(p => p.text || "").join("")); } catch { c = { lines: [], skipped: [], bad: 1 }; }
  const ms = Date.now() - t0; res.push({ text, ...c, ms, tokens: j.usageMetadata?.totalTokenCount }); console.log(`\n${i + 1}. ${text}\n${c.lines.map(l => "   → " + l).join("\n")}${c.skipped.length ? "\n   뺀 말: " + c.skipped.join(" / ") : ""}  (${(ms / 1000).toFixed(1)}초)`); }
fs.writeFileSync(out, JSON.stringify({ model, limit, res }, null, 1)); console.log(`\n끝났어요. ${res.filter(x => x.lines).length}/${T.length}개 성공${limit ? `, 한도 ${limit}번` : ""}. 결과: ${out}`); process.exit(0);
