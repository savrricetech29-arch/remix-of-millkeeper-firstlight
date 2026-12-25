/**
 * A lock that is taken the moment a button is tapped. A "saving" flag kept in screen state
 * only disables the button on the next repaint, so a fast second tap can still get through;
 * this one answers straight away.
 */
export function createInFlight() {
  const running = new Set<string>();
  return {
    isRunning: (key: string) => running.has(key),
    /** Runs `action` unless the same key is already running; a repeat returns undefined. */
    async run<T>(key: string, action: () => Promise<T> | T): Promise<T | undefined> {
      if (running.has(key)) return undefined;
      running.add(key);
      try {
        return await action();
      } finally {
        running.delete(key);
      }
    },
  };
}
