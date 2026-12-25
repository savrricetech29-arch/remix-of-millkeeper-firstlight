import { describe, expect, it } from "vitest";
import {
  encryptPushPayload,
  fromBase64Url,
  loadVapidKeys,
  toBase64Url,
} from "@/lib/web-push.server";

const encoder = new TextEncoder();

async function hkdf(
  salt: Uint8Array<ArrayBuffer>,
  ikm: Uint8Array<ArrayBuffer>,
  info: Uint8Array<ArrayBuffer>,
  length: number,
) {
  const key = await crypto.subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
  return new Uint8Array(
    await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info }, key, length * 8),
  );
}

function concat(...parts: Uint8Array[]) {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let offset = 0;
  for (const part of parts) {
    out.set(part, offset);
    offset += part.length;
  }
  return out;
}

describe("alarm notifications", () => {
  it("encrypts a message that only the subscribed browser can read", async () => {
    // The browser's side of a push subscription.
    const browser = (await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, [
      "deriveBits",
    ])) as CryptoKeyPair;
    const browserPublic = new Uint8Array(await crypto.subtle.exportKey("raw", browser.publicKey));
    const authSecret = crypto.getRandomValues(new Uint8Array(16));
    const message = JSON.stringify({ title: "Dryer target reached", url: "/plant" });

    const body = await encryptPushPayload(
      {
        endpoint: "https://push.example.test/abc",
        p256dh: toBase64Url(browserPublic),
        auth: toBase64Url(authSecret),
      },
      message,
    );

    // Decrypt as the browser would (RFC 8291).
    const salt = body.slice(0, 16);
    expect(Array.from(body.slice(16, 20))).toEqual([0, 0, 0x10, 0]);
    expect(body[20]).toBe(65);
    const serverPublic = body.slice(21, 86);
    const ciphertext = body.slice(86);
    const serverKey = await crypto.subtle.importKey(
      "raw",
      serverPublic,
      { name: "ECDH", namedCurve: "P-256" },
      false,
      [],
    );
    const shared = new Uint8Array(
      await crypto.subtle.deriveBits({ name: "ECDH", public: serverKey }, browser.privateKey, 256),
    );
    const ikm = await hkdf(
      authSecret,
      shared,
      concat(encoder.encode("WebPush: info\0"), browserPublic, serverPublic),
      32,
    );
    const cek = await hkdf(salt, ikm, encoder.encode("Content-Encoding: aes128gcm\0"), 16);
    const nonce = await hkdf(salt, ikm, encoder.encode("Content-Encoding: nonce\0"), 12);
    const aes = await crypto.subtle.importKey("raw", cek, "AES-GCM", false, ["decrypt"]);
    const plain = new Uint8Array(
      await crypto.subtle.decrypt({ name: "AES-GCM", iv: nonce }, aes, ciphertext),
    );

    expect(plain[plain.length - 1]).toBe(2);
    expect(new TextDecoder().decode(plain.slice(0, -1))).toBe(message);
  });

  it("derives one stable server identity from the stored secret", async () => {
    const first = await loadVapidKeys("example-seed");
    const second = await loadVapidKeys("example-seed");
    const other = await loadVapidKeys("another-seed");

    expect(first.publicKey).toBe(second.publicKey);
    expect(first.publicKey).not.toBe(other.publicKey);
    const raw = fromBase64Url(first.publicKey);
    expect(raw.length).toBe(65);
    expect(raw[0]).toBe(4);

    // A signature made with the private half verifies against the published public half.
    const publicKey = await crypto.subtle.importKey(
      "raw",
      raw,
      { name: "ECDSA", namedCurve: "P-256" },
      false,
      ["verify"],
    );
    const data = encoder.encode("header.claims");
    const signature = await crypto.subtle.sign(
      { name: "ECDSA", hash: "SHA-256" },
      first.privateKey,
      data,
    );
    expect(
      await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, publicKey, signature, data),
    ).toBe(true);
  });
});
