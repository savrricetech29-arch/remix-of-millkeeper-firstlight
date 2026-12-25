// Web Push (RFC 8291 message encryption + RFC 8292 VAPID) on standard Web Crypto,
// so it runs on the server runtime without Node-only packages.

export type PushTarget = { endpoint: string; p256dh: string; auth: string };

const encoder = new TextEncoder();

export function toBase64Url(bytes: Uint8Array): string {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function fromBase64Url(value: string): Uint8Array<ArrayBuffer> {
  const normalized = value.replace(/-/g, "+").replace(/_/g, "/");
  const binary = atob(normalized + "=".repeat((4 - (normalized.length % 4)) % 4));
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) bytes[i] = binary.charCodeAt(i);
  return bytes;
}

function concat(...parts: Uint8Array[]): Uint8Array<ArrayBuffer> {
  const out = new Uint8Array(parts.reduce((total, part) => total + part.length, 0));
  let offset = 0;
  for (const part of parts) {
    out.set(part, offset);
    offset += part.length;
  }
  return out;
}

// PKCS#8 wrapper for a bare P-256 private scalar (public key omitted; the runtime derives it).
const PKCS8_P256_PREFIX = new Uint8Array([
  0x30, 0x41, 0x02, 0x01, 0x00, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
  0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x04, 0x27, 0x30, 0x25, 0x02, 0x01,
  0x01, 0x04, 0x20,
]);

export type VapidKeys = { privateKey: CryptoKey; publicKey: string };

/** The server's push identity, derived from the VAPID_KEY_SEED secret. */
export async function loadVapidKeys(seed: string): Promise<VapidKeys> {
  const scalar = new Uint8Array(await crypto.subtle.digest("SHA-256", encoder.encode(seed)));
  const privateKey = await crypto.subtle.importKey(
    "pkcs8",
    concat(PKCS8_P256_PREFIX, scalar),
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign"],
  );
  const jwk = await crypto.subtle.exportKey("jwk", privateKey);
  if (!jwk.x || !jwk.y) throw new Error("Could not derive the push public key");
  const publicKey = toBase64Url(
    concat(new Uint8Array([0x04]), fromBase64Url(jwk.x), fromBase64Url(jwk.y)),
  );
  return { privateKey, publicKey };
}

async function vapidAuthorization(endpoint: string, keys: VapidKeys, subject: string) {
  const header = toBase64Url(encoder.encode(JSON.stringify({ typ: "JWT", alg: "ES256" })));
  const claims = toBase64Url(
    encoder.encode(
      JSON.stringify({
        aud: new URL(endpoint).origin,
        exp: Math.floor(Date.now() / 1000) + 12 * 60 * 60,
        sub: subject,
      }),
    ),
  );
  const signature = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    keys.privateKey,
    encoder.encode(`${header}.${claims}`),
  );
  return `vapid t=${header}.${claims}.${toBase64Url(new Uint8Array(signature))}, k=${keys.publicKey}`;
}

async function hkdf(
  salt: Uint8Array<ArrayBuffer>,
  ikm: Uint8Array<ArrayBuffer>,
  info: Uint8Array<ArrayBuffer>,
  length: number,
) {
  const key = await crypto.subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits(
    { name: "HKDF", hash: "SHA-256", salt, info },
    key,
    length * 8,
  );
  return new Uint8Array(bits);
}

/** Encrypts a payload for one browser subscription (aes128gcm content encoding). */
export async function encryptPushPayload(target: PushTarget, payload: string) {
  const clientPublic = fromBase64Url(target.p256dh);
  const authSecret = fromBase64Url(target.auth);
  const clientKey = await crypto.subtle.importKey(
    "raw",
    clientPublic,
    { name: "ECDH", namedCurve: "P-256" },
    false,
    [],
  );
  const serverPair = (await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, [
    "deriveBits",
  ])) as CryptoKeyPair;
  const serverPublic = new Uint8Array(await crypto.subtle.exportKey("raw", serverPair.publicKey));
  const shared = new Uint8Array(
    await crypto.subtle.deriveBits({ name: "ECDH", public: clientKey }, serverPair.privateKey, 256),
  );

  const keyMaterial = await hkdf(
    authSecret,
    shared,
    concat(encoder.encode("WebPush: info\0"), clientPublic, serverPublic),
    32,
  );
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const contentKey = await hkdf(
    salt,
    keyMaterial,
    encoder.encode("Content-Encoding: aes128gcm\0"),
    16,
  );
  const nonce = await hkdf(salt, keyMaterial, encoder.encode("Content-Encoding: nonce\0"), 12);

  const aesKey = await crypto.subtle.importKey("raw", contentKey, "AES-GCM", false, ["encrypt"]);
  const ciphertext = new Uint8Array(
    await crypto.subtle.encrypt(
      { name: "AES-GCM", iv: nonce },
      aesKey,
      concat(encoder.encode(payload), new Uint8Array([0x02])),
    ),
  );

  // Header: salt (16) | record size (4) | key id length (1) | server public key (65).
  const recordSize = new Uint8Array([0x00, 0x00, 0x10, 0x00]);
  return concat(salt, recordSize, new Uint8Array([serverPublic.length]), serverPublic, ciphertext);
}

export type PushResult = { ok: boolean; status: number; gone: boolean };

export async function sendPushNotification(
  target: PushTarget,
  payload: string,
  keys: VapidKeys,
  subject: string,
): Promise<PushResult> {
  const body = await encryptPushPayload(target, payload);
  const response = await fetch(target.endpoint, {
    method: "POST",
    headers: {
      Authorization: await vapidAuthorization(target.endpoint, keys, subject),
      "Content-Encoding": "aes128gcm",
      "Content-Type": "application/octet-stream",
      TTL: "300",
      Urgency: "high",
    },
    body,
    signal: AbortSignal.timeout(3000),
  });
  return {
    ok: response.ok,
    status: response.status,
    gone: response.status === 404 || response.status === 410,
  };
}
