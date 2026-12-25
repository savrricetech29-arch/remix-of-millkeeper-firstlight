import { toast } from "sonner";

/**
 * The rows of a list read, or a thrown error when the read failed. A failed read must never
 * look like an empty list: the screen keeps what it last showed and says the list is incomplete.
 */
export function loadedRows(
  result: { data: any[] | null; error: unknown },
  screen = "plant",
): any[] {
  if (result.error) {
    console.error(`${screen} could not load a list:`, result.error);
    toast.error("Some records could not be loaded. The lists shown may be incomplete.", {
      id: `${screen}-load-failed`,
    });
    throw result.error;
  }
  return result.data ?? [];
}

/** The same for a read that is not a plain list: throws, and says so, when it failed. */
export function failIfNotLoaded(error: unknown, screen = "plant"): void {
  if (error) loadedRows({ data: null, error }, screen);
}

/** One record (or none) from a read, or a thrown error when the read failed. */
export function loadedRecord(result: { data: any; error: unknown }, screen = "plant"): any {
  failIfNotLoaded(result.error, screen);
  return result.data;
}
