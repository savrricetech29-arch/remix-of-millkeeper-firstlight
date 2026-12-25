self.addEventListener("push", (event) => {
  const data = event.data ? event.data.json() : {};
  event.waitUntil(
    self.registration.showNotification(data.title || "Mill alarm", {
      body: data.body || "A Dryer or Cooker target has been reached.",
      icon: "/favicon.ico",
      tag: data.runId || "mill-alarm",
      renotify: true,
      requireInteraction: true,
      silent: false,
      data: { url: data.url || "/plant" },
    }),
  );
});

self.addEventListener("notificationclick", (event) => {
  event.notification.close();
  event.waitUntil(clients.openWindow(event.notification.data?.url || "/plant"));
});
