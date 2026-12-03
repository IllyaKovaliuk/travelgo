// StoreKit 2 → server entitlement.
//
//   POST { jws: "<Transaction.jwsRepresentation>" }   (with the user's Supabase JWT)
//
// Verifies the transaction really comes from Apple — the x5c chain must end in
// Apple Root CA G3 (pinned below), carry Apple's StoreKit OIDs, and sign the
// JWS — that it's for this app, and that it belongs to the caller
// (appAccountToken = their user id, set at purchase). Then records it in
// public.subscriptions with the service role. Nothing else writes that table.
//
// Xcode's local StoreKit testing signs with a local certificate, not Apple's;
// those transactions are refused here by design (TestFlight / sandbox work).
import { createClient } from "npm:@supabase/supabase-js@2";
import { compactVerify, decodeProtectedHeader, importX509 } from "npm:jose@5";
import * as x509 from "npm:@peculiar/x509@1";

x509.cryptoProvider.set(crypto);

const BUNDLE_ID = "io.nomadterminal.app";
const TIERS: Record<string, "pro" | "crews"> = {
  "io.nomadterminal.pro.monthly": "pro",
  "io.nomadterminal.pro.annual": "pro",
  "io.nomadterminal.crews.monthly": "crews",
  "io.nomadterminal.crews.annual": "crews",
};
// https://www.apple.com/certificateauthority/AppleRootCA-G3.cer
// SHA-256 63:34:3A:BF:B8:9A:6A:03:EB:B5:7E:9B:3F:5F:A7:BE:7C:4F:5C:75:6F:30:17:B3:A8:C4:88:C3:65:3E:91:79
const APPLE_ROOT_CA_G3 = "MIICQzCCAcmgAwIBAgIILcX8iNLFS5UwCgYIKoZIzj0EAwMwZzEbMBkGA1UEAwwSQXBwbGUgUm9vdCBDQSAtIEczMSYwJAYDVQQLDB1BcHBsZSBDZXJ0aWZpY2F0aW9uIEF1dGhvcml0eTETMBEGA1UECgwKQXBwbGUgSW5jLjELMAkGA1UEBhMCVVMwHhcNMTQwNDMwMTgxOTA2WhcNMzkwNDMwMTgxOTA2WjBnMRswGQYDVQQDDBJBcHBsZSBSb290IENBIC0gRzMxJjAkBgNVBAsMHUFwcGxlIENlcnRpZmljYXRpb24gQXV0aG9yaXR5MRMwEQYDVQQKDApBcHBsZSBJbmMuMQswCQYDVQQGEwJVUzB2MBAGByqGSM49AgEGBSuBBAAiA2IABJjpLz1AcqTtkyJygRMc3RCV8cWjTnHcFBbZDuWmBSp3ZHtfTjjTuxxEtX/1H7YyYl3J6YRbTzBPEVoA/VhYDKX1DyxNB0cTddqXl5dvMVztK517IDvYuVTZXpmkOlEKMaNCMEAwHQYDVR0OBBYEFLuw3qFYM4iapIqZ3r6966/ayySrMA8GA1UdEwEB/wQFMAMBAf8wDgYDVR0PAQH/BAQDAgEGMAoGCCqGSM49BAMDA2gAMGUCMQCD6cHEFl4aXTQY2e3v9GwOAEZLuN+yRhHFD/3meoyhpmvOwgPUnPWTxnS4at+qIxUCMG1mihDK1A3UT82NQz60imOlM27jbdoXt2QfyFMm+YhidDkLF1vLUagM6BgD56KyKA==";
const OID_LEAF = "1.2.840.113635.100.6.11.1";
const OID_INTERMEDIATE = "1.2.840.113635.100.6.2.1";

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

const der = (b64: string) => Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
const same = (a: ArrayBuffer, b: ArrayBuffer) => {
  const x = new Uint8Array(a), y = new Uint8Array(b);
  return x.length === y.length && x.every((v, i) => v === y[i]);
};

async function verifyAppleJWS(jws: string): Promise<Record<string, unknown>> {
  const header = decodeProtectedHeader(jws);
  if (header.alg !== "ES256" || !Array.isArray(header.x5c) || header.x5c.length !== 3) throw new Error("bad header");
  const [leaf, intermediate, root] = header.x5c.map((c) => new x509.X509Certificate(der(c)));
  const pinned = new x509.X509Certificate(der(APPLE_ROOT_CA_G3));
  if (!same(root.rawData, pinned.rawData)) throw new Error("not Apple's root");
  if (!(await intermediate.verify({ publicKey: pinned.publicKey, signatureOnly: true }))) throw new Error("bad intermediate");
  if (!(await leaf.verify({ publicKey: intermediate.publicKey, signatureOnly: true }))) throw new Error("bad leaf");
  if (!intermediate.getExtension(OID_INTERMEDIATE) || !leaf.getExtension(OID_LEAF)) throw new Error("not a StoreKit certificate");
  const key = await importX509(leaf.toString("pem"), "ES256");
  const { payload } = await compactVerify(jws, key);
  return JSON.parse(new TextDecoder().decode(payload));
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "method" }, 405);
  const auth = req.headers.get("Authorization") ?? "";
  const url = Deno.env.get("SUPABASE_URL")!;
  const asUser = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, { global: { headers: { Authorization: auth } } });
  const { data: { user } } = await asUser.auth.getUser();
  if (!user) return json({ error: "not authenticated" }, 401);

  let body: { jws?: string };
  try { body = await req.json(); } catch { return json({ error: "bad body" }, 400); }
  if (!body.jws) return json({ error: "jws required" }, 400);

  let t: Record<string, unknown>;
  try { t = await verifyAppleJWS(body.jws); } catch (e) { return json({ error: "unverified", detail: String(e) }, 422); }

  if (t.bundleId !== BUNDLE_ID) return json({ error: "wrong app" }, 422);
  const productId = String(t.productId ?? "");
  const tier = TIERS[productId];
  if (!tier) return json({ error: "unknown product" }, 422);
  const token = typeof t.appAccountToken === "string" ? t.appAccountToken.toLowerCase() : null;
  if (token && token !== user.id.toLowerCase()) return json({ error: "belongs to another account" }, 403);

  const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const original = String(t.originalTransactionId);
  // One Apple subscription unlocks one Nomad account: the first to claim it (or the one it was bought for).
  const { data: existing } = await admin.from("subscriptions").select("user_id").eq("original_transaction_id", original).maybeSingle();
  if (existing && existing.user_id !== user.id && !token) return json({ error: "belongs to another account" }, 403);

  const row = {
    original_transaction_id: original,
    user_id: user.id,
    product_id: productId,
    tier,
    expires_at: t.expiresDate ? new Date(Number(t.expiresDate)).toISOString() : null,
    revoked_at: t.revocationDate ? new Date(Number(t.revocationDate)).toISOString() : null,
    environment: String(t.environment ?? "Production"),
    in_trial: t.offerType === 1 && t.offerDiscountType === "FREE_TRIAL",
    updated_at: new Date().toISOString(),
  };
  const { error } = await admin.from("subscriptions").upsert(row, { onConflict: "original_transaction_id" });
  if (error) return json({ error: error.message }, 500);

  const { data: tierNow } = await asUser.rpc("my_tier");
  return json({ tier: tierNow, expires_at: row.expires_at, in_trial: row.in_trial });
});
