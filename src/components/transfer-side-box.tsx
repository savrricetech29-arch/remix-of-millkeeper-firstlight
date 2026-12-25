import { doneText } from "@/lib/grain-mismatch";
import { useLanguage } from "@/lib/language";
import { processLabel } from "@/lib/processes";
import { useDoneSequences } from "@/lib/use-done-sequences";
import type { MovingLot } from "@/components/grain-mismatch-guard";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function text(value: unknown): string {
  const result = String(value ?? "").trim();
  return result === "—" || result === "-" ? "" : result;
}

function qty(value: number): string {
  return `${Number(value.toFixed(3))} ton`;
}

/** What one side of a transfer holds: variety, process and process done of each batch. */
export function TransferSideBox({
  heading,
  name,
  kind,
  lots,
  quantity,
  capacity,
}: {
  heading: string;
  name: string | null;
  kind?: string | undefined;
  lots: MovingLot[];
  quantity: number;
  capacity?: number | null | undefined;
}) {
  const { t } = useLanguage();
  const present = lots.filter((lot) => lot.quantity === undefined || Number(lot.quantity) > 0.0001);
  const done = useDoneSequences(
    present.map((lot) => String(lot.batchId ?? "")).filter((id) => UUID.test(id)),
  );
  const rows = present.map((lot) => {
    const sequence = lot.batchId ? done.get(String(lot.batchId)) : undefined;
    return {
      variety: text(lot.variety) || t("Not recorded"),
      process: text(lot.process) ? processLabel(lot.process) : t("Not recorded"),
      done: sequence ? doneText(sequence) : t("Not known"),
    };
  });
  const distinct = rows.filter(
    (row, index) =>
      rows.findIndex(
        (other) =>
          other.variety === row.variety && other.process === row.process && other.done === row.done,
      ) === index,
  );

  return (
    <section className="min-w-0 rounded-md border border-border bg-muted/40 p-3 text-sm">
      <div className="text-xs font-semibold uppercase tracking-wide text-muted-foreground">
        {heading}
      </div>
      {name === null ? (
        <p className="mt-1 text-muted-foreground">
          {t("Choose a destination to see what it holds.")}
        </p>
      ) : (
        <>
          <div className="mt-1 truncate font-semibold">{name}</div>
          {kind && <div className="truncate text-muted-foreground">{kind}</div>}
          <div className="mt-1 tabular-nums">
            {qty(quantity)}
            {capacity != null && ` / ${qty(Number(capacity))}`}
          </div>
          {quantity <= 0.0001 ? (
            <p className="mt-2 text-muted-foreground">{t("Empty")}</p>
          ) : distinct.length === 0 ? (
            <p className="mt-2 text-muted-foreground">{t("No batch details recorded.")}</p>
          ) : (
            <ul className="mt-2 grid gap-2">
              {distinct.map((row) => (
                <li
                  key={`${row.variety}|${row.process}|${row.done}`}
                  className="grid gap-0.5 border-t border-border pt-2"
                >
                  <div>
                    <span className="text-muted-foreground">{t("Variety")}: </span>
                    {row.variety}
                  </div>
                  <div>
                    <span className="text-muted-foreground">{t("Process")}: </span>
                    {row.process}
                  </div>
                  <div className="break-words">
                    <span className="text-muted-foreground">{t("Process done")}: </span>
                    {row.done}
                  </div>
                </li>
              ))}
              {distinct.length > 1 && (
                <li className="font-medium">
                  {t("Mixed")} ({distinct.length})
                </li>
              )}
            </ul>
          )}
        </>
      )}
    </section>
  );
}
