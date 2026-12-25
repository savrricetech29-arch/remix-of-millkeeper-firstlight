import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";

const report = vi.fn(async (_input: unknown) => ({ recorded: true }));
const histories: Record<string, unknown[]> = {};
let settingsRow: Record<string, unknown> | null = null;

vi.mock("@tanstack/react-start", () => ({ useServerFn: () => report }));
vi.mock("@/lib/grain-mismatch.functions", () => ({ reportGrainMismatch: {} }));
vi.mock("@/lib/language", () => ({ useLanguage: () => ({ t: (text: string) => text }) }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: {
    rpc: async (_name: string, args: { p_batch_id: string }) => ({
      data: histories[args.p_batch_id] ?? [],
      error: null,
    }),
    from: () => ({
      select: () => ({
        eq: () => ({ maybeSingle: async () => ({ data: settingsRow, error: null }) }),
      }),
    }),
  },
}));

import { useMismatchGuard, type MovementCheck } from "@/components/grain-mismatch-guard";

const FRESH = "11111111-1111-4111-8111-111111111111";
const RECOOKED = "22222222-2222-4222-8222-222222222222";

function Harness({ check, action }: { check: MovementCheck; action: () => unknown }) {
  const guard = useMismatchGuard();
  return (
    <>
      <button onClick={() => void guard.run(check, action)}>move</button>
      {guard.dialog}
    </>
  );
}

function show(check: MovementCheck, action: () => unknown) {
  render(
    <QueryClientProvider client={new QueryClient()}>
      <Harness check={check} action={action} />
    </QueryClientProvider>,
  );
  fireEvent.click(screen.getByText("move"));
}

const lot = (batchId: string, variety = "BPT 5204") => ({
  variety,
  process: "steam rice",
  batchId,
});
const into = (
  inside: MovementCheck["destinations"][number]["inside"],
  incoming: MovementCheck["incoming"],
) => ({
  movement: "Silo to Cooker",
  incoming,
  destinations: [{ id: "33333333-3333-4333-8333-333333333333", name: "Cooker 1", inside }],
});

describe("mismatch warning", () => {
  beforeEach(() => {
    report.mockClear();
    settingsRow = null;
    histories[FRESH] = [];
    histories[RECOOKED] = [
      {
        depth: 1,
        started_at: "2026-01-01T00:00:00Z",
        runs: [{ process_done: "dry", seconds: 3600, started_at: "2026-01-01T00:00:00Z" }],
      },
      {
        depth: 0,
        started_at: "2026-01-02T00:00:00Z",
        runs: [{ process_done: "steam", seconds: 7200, started_at: "2026-01-02T00:00:00Z" }],
      },
    ];
  });

  it("moves straight away when the grain matches, and alerts nobody", async () => {
    const action = vi.fn(async () => true);
    show(into([lot(FRESH)], [lot(FRESH)]), action);
    await waitFor(() => expect(action).toHaveBeenCalledTimes(1));
    expect(report).not.toHaveBeenCalled();
  });

  it("moves straight away into an empty container", async () => {
    const action = vi.fn(async () => true);
    show(into([], [lot(RECOOKED, "Sona Masoori")]), action);
    await waitFor(() => expect(action).toHaveBeenCalledTimes(1));
    expect(report).not.toHaveBeenCalled();
  });

  it("warns on a different process done and does nothing when cancelled", async () => {
    const action = vi.fn(async () => true);
    show(into([lot(FRESH)], [lot(RECOOKED)]), action);
    expect(await screen.findByText("Container mismatch warning")).toBeInTheDocument();
    expect(
      screen.getByText("BPT 5204 · Steam rice · Dried (1h) → Cooked (2h)"),
    ).toBeInTheDocument();
    expect(screen.getByText("BPT 5204 · Steam rice · Fresh")).toBeInTheDocument();
    fireEvent.click(screen.getByText("Cancel"));
    await waitFor(() =>
      expect(screen.queryByText("Container mismatch warning")).not.toBeInTheDocument(),
    );
    expect(action).not.toHaveBeenCalled();
    expect(report).not.toHaveBeenCalled();
  });

  it("lets the operator proceed, then records the mismatch", async () => {
    const action = vi.fn(async () => true);
    show(into([lot(FRESH)], [lot(RECOOKED, "Sona Masoori")]), action);
    fireEvent.click(await screen.findByText("Proceed anyway"));
    await waitFor(() => expect(report).toHaveBeenCalledTimes(1));
    expect(action).toHaveBeenCalledTimes(1);
    const sent = report.mock.calls[0]?.[0] as {
      data: { kinds: string[]; destinationName: string };
    };
    expect(sent.data.kinds).toEqual(["variety", "process_done"]);
    expect(sent.data.destinationName).toBe("Cooker 1");
  });

  it("records nothing when the movement itself fails", async () => {
    const action = vi.fn(async () => false);
    show(into([lot(FRESH)], [lot(RECOOKED)]), action);
    fireEvent.click(await screen.findByText("Proceed anyway"));
    await waitFor(() => expect(action).toHaveBeenCalledTimes(1));
    expect(report).not.toHaveBeenCalled();
  });
});

describe("mismatch warning for time", () => {
  const SHORT = "44444444-4444-4444-8444-444444444444";
  const LONG = "55555555-5555-4555-8555-555555555555";
  const boiled = (minutes: number) => [
    {
      depth: 0,
      started_at: "2026-01-01T00:00:00Z",
      runs: [{ process_done: "boil", seconds: minutes * 60, started_at: "2026-01-01T00:00:00Z" }],
    },
  ];
  beforeEach(() => {
    report.mockClear();
    histories[SHORT] = boiled(60);
    histories[LONG] = boiled(90);
  });

  it("moves straight away when boiling time does not matter", async () => {
    settingsRow = { time_check_boil: false, time_tolerance_boil_min: 15 };
    const action = vi.fn(async () => true);
    show(into([lot(LONG)], [lot(SHORT)]), action);
    await waitFor(() => expect(action).toHaveBeenCalledTimes(1));
    expect(report).not.toHaveBeenCalled();
  });

  it("warns and says which time is over when boiling time matters", async () => {
    settingsRow = { time_check_boil: true, time_tolerance_boil_min: 15 };
    const action = vi.fn(async () => true);
    show(into([lot(LONG)], [lot(SHORT)]), action);
    expect(
      await screen.findByText("Boiling time differs by 30m (15m allowed)"),
    ).toBeInTheDocument();
    expect(action).not.toHaveBeenCalled();
  });
});

describe("mismatch warning for a first drying", () => {
  const COOKED = "66666666-6666-4666-8666-666666666666";
  const DRIED_COOKED = "77777777-7777-4777-8777-777777777777";
  const stage = (depth: number, step: string, at: string) => ({
    depth,
    started_at: at,
    runs: [{ process_done: step, seconds: 3600, started_at: at }],
  });
  beforeEach(() => {
    report.mockClear();
    histories[COOKED] = [stage(0, "steam", "2026-01-02T00:00:00Z")];
    histories[DRIED_COOKED] = [
      stage(1, "dry", "2026-01-01T00:00:00Z"),
      stage(0, "steam", "2026-01-02T00:00:00Z"),
    ];
  });

  it("warns while the first drying matters", async () => {
    settingsRow = { first_dry_matters: true };
    const action = vi.fn(async () => true);
    show(into([lot(COOKED)], [lot(DRIED_COOKED)]), action);
    expect(await screen.findByText("Proceed anyway")).toBeInTheDocument();
    expect(action).not.toHaveBeenCalled();
  });

  it("moves straight away once the mill says the first drying does not matter", async () => {
    settingsRow = { first_dry_matters: false };
    const action = vi.fn(async () => true);
    show(into([lot(COOKED)], [lot(DRIED_COOKED)]), action);
    await waitFor(() => expect(action).toHaveBeenCalledTimes(1));
    expect(report).not.toHaveBeenCalled();
  });
});
