// How many different paddy batches one input batch draws from.
export function countIssuedBatches(items: Array<{ batch_id?: string | null; id?: string }>) {
  return new Set(items.map((item) => item.batch_id ?? item.id)).size;
}
