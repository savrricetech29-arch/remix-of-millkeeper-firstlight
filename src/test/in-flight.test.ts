import { describe, expect, it } from "vitest";
import { createInFlight } from "@/lib/in-flight";

describe("in-flight lock", () => {
  it("lets a second tap through only after the first has finished", async () => {
    const lock = createInFlight();
    let calls = 0;
    let finish: () => void = () => {};
    const first = lock.run("transfer:1", () => {
      calls += 1;
      return new Promise<void>((resolve) => {
        finish = resolve;
      });
    });
    const second = await lock.run("transfer:1", () => {
      calls += 1;
    });
    expect(second).toBeUndefined();
    expect(calls).toBe(1);
    // A different batch is not held up.
    await lock.run("transfer:2", () => {
      calls += 1;
    });
    expect(calls).toBe(2);
    finish();
    await first;
    await lock.run("transfer:1", () => {
      calls += 1;
    });
    expect(calls).toBe(3);
  });

  it("frees the lock when the action fails", async () => {
    const lock = createInFlight();
    await expect(
      lock.run("x", () => {
        throw new Error("refused");
      }),
    ).rejects.toThrow("refused");
    expect(lock.isRunning("x")).toBe(false);
  });
});
