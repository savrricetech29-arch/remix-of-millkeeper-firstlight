import { getPushPublicKey, savePushSubscription } from "./push.functions";

export async function enablePushNotifications() {
  if (!("serviceWorker" in navigator) || !("PushManager" in window)) {
    throw new Error("Push notifications are not supported by this browser");
  }
  if (!("Notification" in window)) {
    throw new Error("Browser notifications are not supported");
  }

  const permission = await Notification.requestPermission();
  if (permission !== "granted") throw new Error("Notification permission was not granted");

  const { publicKey } = await getPushPublicKey();
  await navigator.serviceWorker.register("/sw.js");
  // Subscribing needs an active worker; a freshly registered one is still installing.
  const registration = await navigator.serviceWorker.ready;
  let subscription = await registration.pushManager.getSubscription();
  // A subscription made for another server key (the previous hosting) cannot be reused.
  const currentKey = subscription?.options.applicationServerKey;
  if (subscription && currentKey && toBase64Url(new Uint8Array(currentKey)) !== publicKey) {
    await subscription.unsubscribe();
    subscription = null;
  }
  subscription ??= await registration.pushManager.subscribe({
    userVisibleOnly: true,
    applicationServerKey: publicKey,
  });

  const json = subscription.toJSON();
  const p256dh = json.keys?.["p256dh"];
  const auth = json.keys?.["auth"];
  if (!json.endpoint || !p256dh || !auth) throw new Error("Invalid push subscription");
  await savePushSubscription({ data: { endpoint: json.endpoint, p256dh, auth } });
}

function toBase64Url(bytes: Uint8Array): string {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
