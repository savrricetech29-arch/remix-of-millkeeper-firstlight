import "@testing-library/jest-dom/vitest";

Object.defineProperty(window, "scrollTo", {
  writable: true,
  value: () => {},
});

Object.defineProperty(window, "matchMedia", {
  writable: true,
  value: (query: string) => ({
    matches: false,
    media: query,
    onchange: null,
    addListener: () => {},
    removeListener: () => {},
    addEventListener: () => {},
    removeEventListener: () => {},
    dispatchEvent: () => {},
  }),
});

// Tests run as a mill that has saved the starting list of processes.
import { beforeEach } from "vitest";
import { setProcesses } from "@/lib/processes";
import { STARTING_PROCESSES } from "./starting-processes";

beforeEach(() => setProcesses(STARTING_PROCESSES));
