import { tonToKg } from "./format";

/**
 * Prefill values for the pending-unload form. Weights are stored in tons and
 * the form works in kg, as read off the weighbridge. The deduction is a
 * percentage of the net quantity (gross minus tare).
 */
export function pendingUnloadPrefill(input: {
  grossTon: number | null | undefined;
  tareTon: number | null | undefined;
  deductionTon: number | null | undefined;
  deductionPct: number | null | undefined;
}) {
  const round = (value: number) => Math.round(value * 1000) / 1000;
  const grossKg = tonToKg(input.grossTon);
  const tareKg = tonToKg(input.tareTon);
  const netKg = Math.max(0, grossKg - tareKg);
  const pct = Number(input.deductionPct ?? 0);
  if (pct > 0) {
    return { tareKg: round(tareKg), deductionKg: round((pct / 100) * netKg), deductionPct: pct };
  }
  const deductionKg = tonToKg(input.deductionTon);
  return {
    tareKg: round(tareKg),
    deductionKg: round(deductionKg),
    deductionPct: netKg > 0 ? Math.round((deductionKg / netKg) * 10000) / 100 : 0,
  };
}

/** Deduction quantity (kg) for a percentage of the net weight (kg). */
export function deductionKgFromPct(
  pct: string | number | null | undefined,
  netKg: number | null | undefined,
): number {
  const share = Number(pct ?? 0);
  const net = Number(netKg ?? 0);
  if (!(share > 0) || !(net > 0)) return 0;
  return Math.round((share / 100) * net * 1000) / 1000;
}

/**
 * Keeps the deduction quantity in step with its percentage: a form that holds
 * a percentage but no quantity (an older draft, or a tare that was briefly
 * as large as the gross) gets the quantity worked out again.
 */
export function fillDeductionFromPct<T extends { deduction?: string; deduction_pct?: string }>(
  form: T,
  netKg: number,
): T {
  if (Number(form.deduction || 0) > 0) return form;
  const qty = deductionKgFromPct(form.deduction_pct, netKg);
  return qty > 0 ? { ...form, deduction: String(qty) } : form;
}

/** The optional rate box: blank, zero or junk means no rate yet. */
export function parseRate(value: string | number | null | undefined): number | null {
  if (value == null || String(value).trim() === "") return null;
  const rate = Number(value);
  return Number.isFinite(rate) && rate > 0 ? rate : null;
}

/** Amount to pay = payable quantity (qtl) × rate per quintal; null while the rate is blank. */
export function unloadAmount(
  payableQtl: number | null | undefined,
  ratePerQtl: string | number | null | undefined,
): number | null {
  const rate = parseRate(ratePerQtl);
  if (rate == null) return null;
  return Math.round(Math.max(0, Number(payableQtl ?? 0)) * rate * 100) / 100;
}
