// Supabase Edge Function: /functions/v1/horme/<HORME_KEY>/sync for the app, /mcp for Claude.
// The key in the path is the only credential, like the task-3days connector; a wrong key answers 404.
// HORME_KEY opens the owner's records (horme_records). A guest's key, listed in horme_guests by its SHA-256,
// opens only that guest's records (horme_guest_records), so friends and the owner never see each other's.
// The key can also come as an API key instead of in the path: POST /functions/v1/horme/mcp (or /sync) with
// "Authorization: Bearer <key>" or "X-Api-Key: <key>", for clients that keep keys apart from the URL.
// POST /functions/v1/horme/join {"code"} spends an invite (horme_invites) on a new guest and answers the
// guest's key and links; POST …/horme/<key>/rotate (or /rotate with the key as an API key) gives a guest a
// new key and retires the old one.
// Deploy with JWT verification off (the path key replaces it).

import { createClient } from "npm:@supabase/supabase-js@2.45.4";
import { handleMcp } from "./tools.ts";
import type { RecordStore } from "./tools.ts";
import type { SyncRecord } from "./records.ts";

const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false },
});

const ownerStore: RecordStore = {
  // Read in pages: the API returns at most 1000 rows per request, and deleted items stay as markers.
  async load() {
    const records: SyncRecord[] = [];
    for (let from = 0; ; from += 1000) {
      const { data, error } = await supabase.from("horme_records").select("payload").order("id").range(from, from + 999);
      if (error) throw new Error(error.message);
      records.push(...(data ?? []).map((row: { payload: SyncRecord }) => row.payload));
      if (!data || data.length < 1000) return records;
    }
  },
  async merge(changes) {
    const { error } = await supabase.rpc("horme_merge", { incoming: changes });
    if (error) throw new Error(error.message);
  },
};

function guestStore(guest: string): RecordStore {
  return {
    async load() {
      const records: SyncRecord[] = [];
      for (let from = 0; ; from += 1000) {
        const { data, error } = await supabase.from("horme_guest_records").select("payload").eq("guest", guest)
          .order("id").range(from, from + 999);
        if (error) throw new Error(error.message);
        records.push(...(data ?? []).map((row: { payload: SyncRecord }) => row.payload));
        if (!data || data.length < 1000) return records;
      }
    },
    async merge(changes) {
      const { error } = await supabase.rpc("horme_guest_merge", { who: guest, incoming: changes });
      if (error) throw new Error(error.message);
    },
  };
}

async function sha256(text: string) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("");
}

function newKey() {
  return Array.from(crypto.getRandomValues(new Uint8Array(20)), (b) => b.toString(16).padStart(2, "0")).join("");
}

// What the app and a connector need for a key.
function linksFor(key: string) {
  const base = `${Deno.env.get("SUPABASE_URL")}/functions/v1/horme`;
  return { key, link: `${base}/${key}`, mcp: `${base}/mcp`, connector: `${base}/${key}/mcp` };
}

// An invite code as typed: letters and digits only, upper case (so "ab3k-7q2m" and "AB3K 7Q2M" match).
function normalizedCode(text: unknown) {
  return typeof text === "string" ? text.toUpperCase().replace(/[^A-Z0-9]/g, "") : "";
}

// The records a key opens: the owner's, one guest's, or none.
async function storeFor(key: string): Promise<RecordStore | null> {
  if (sameSecret(key, Deno.env.get("HORME_KEY") ?? "")) return ownerStore;
  if (key.length < 24) return null;
  const { data, error } = await supabase.from("horme_guests").select("guest").eq("key_hash", await sha256(key)).maybeSingle();
  if (error || !data) return null;
  return guestStore((data as { guest: string }).guest);
}

function sameSecret(a: string, b: string) {
  if (!a || !b || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  const parts = new URL(req.url).pathname.split("/").filter(Boolean);
  const at = parts.indexOf("horme");
  let [key, route] = [parts[at + 1] ?? "", parts[at + 2] ?? ""];

  if (key === "join") {
    if (req.method !== "POST") return json({ error: "method not allowed" }, 405);
    let body: any;
    try { body = await req.json(); } catch { body = null; }
    const code = normalizedCode(body?.code);
    if (code.length < 6) return json({ error: "invite not valid" }, 404);
    const fresh = newKey();
    const { data, error } = await supabase.rpc("horme_redeem_invite", { p_code_hash: await sha256(code), p_key_hash: await sha256(fresh) });
    if (error) return json({ error: "could not join" }, 500);
    if (!data) return json({ error: "invite not valid" }, 404);
    return json(linksFor(fresh));
  }

  const keyInHeader = key === "mcp" || key === "sync" || key === "rotate";
  if (keyInHeader) {
    route = key;
    const bearer = (req.headers.get("authorization") ?? "").match(/^Bearer\s+(\S+)$/i)?.[1];
    key = bearer ?? (req.headers.get("x-api-key") ?? "").trim();
  }
  const store = await storeFor(key);
  if (!store) return keyInHeader ? json({ error: "invalid api key" }, 401) : json({ error: "not found" }, 404);

  if (route === "rotate") {
    if (req.method !== "POST") return json({ error: "method not allowed" }, 405);
    if (store === ownerStore) return json({ error: "the owner's key is changed in the server settings" }, 403);
    const fresh = newKey();
    const { data, error } = await supabase.rpc("horme_rotate_guest_key", { p_old_hash: await sha256(key), p_new_hash: await sha256(fresh) });
    if (error || !data) return json({ error: "could not change the key" }, 500);
    return json(linksFor(fresh));
  }

  if (route === "sync") {
    if (req.method !== "POST") return json({ error: "method not allowed" }, 405);
    try {
      const body = await req.json();
      const records: SyncRecord[] = Array.isArray(body?.records) ? body.records : [];
      if (records.length) await store.merge(records);
      return json({ records: await store.load() });
    } catch (e) {
      return json({ error: String((e as Error).message ?? e) }, 400);
    }
  }

  if (route === "mcp") {
    if (req.method === "GET") return new Response(null, { status: 405, headers: { Allow: "POST" } });
    if (req.method === "DELETE") return new Response(null, { status: 204 });
    if (req.method !== "POST") return json({ error: "method not allowed" }, 405);
    let body: any;
    try { body = await req.json(); } catch { return json({ jsonrpc: "2.0", id: null, error: { code: -32700, message: "parse error" } }, 400); }
    const messages = Array.isArray(body) ? body : [body];
    const replies = (await Promise.all(messages.map((m) => handleMcp(m, store)))).filter((r) => r !== null);
    if (!replies.length) return new Response(null, { status: 202 });
    return json(Array.isArray(body) ? replies : replies[0]);
  }

  return json({ error: "not found" }, 404);
});
