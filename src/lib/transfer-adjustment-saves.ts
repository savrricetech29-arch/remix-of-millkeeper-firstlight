// Entries typed on an active batch are saved a moment after the last change. A screen that
// completes a transfer waits for those saves first, so nothing typed just before the button
// was pressed is left out.

type Flush = () => Promise<void>;

const open = new Set<Flush>();

export function registerAdjustmentSave(flush: Flush): () => void {
  open.add(flush);
  return () => {
    open.delete(flush);
  };
}

/** Saves every unsaved deduction and addition on screen; rejects when one cannot be saved. */
export async function flushTransferAdjustments(): Promise<void> {
  await Promise.all(Array.from(open).map((flush) => flush()));
}
