import { loadedRecord } from "@/lib/loaded-rows";
import { createFileRoute, Link } from "@tanstack/react-router";
import { useLanguage } from "@/lib/language";
import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/lib/db";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import { Badge } from "@/components/ui/badge";
import { ton, fmtDate, fmtDateTime, inr } from "@/lib/format";

export const Route = createFileRoute("/_authenticated/sale/$saleId")({
  component: SaleDetail,
});

function Row({ k, v }: { k: string; v: any }) {
  return (
    <div className="flex justify-between py-1.5 border-b border-border last:border-0">
      <span className="text-sm text-muted-foreground">{k}</span>
      <span className="text-sm font-medium text-right">{v ?? "—"}</span>
    </div>
  );
}

function SaleDetail() {
  const { t } = useLanguage();
  const { saleId } = Route.useParams();
  const { data: s, isLoading } = useQuery({
    queryKey: ["sale", saleId],
    queryFn: async () =>
      loadedRecord(
        await supabase
          .from("sales")
          .select(
            "*, parties(name), customers(name), govt_agencies(name), paddy_batches(id, batch_number, owner_name, variety)",
          )
          .eq("id", saleId)
          .maybeSingle(),
        "sale",
      ),
  });

  if (isLoading)
    return (
      <div className="max-w-3xl mx-auto p-6 text-sm text-muted-foreground">{t("Loading…")}</div>
    );
  if (!s)
    return (
      <div className="max-w-3xl mx-auto">
        <PageHeader title={t("Sale not found")} description="" />
        <Link to="/sales" className="text-primary text-sm hover:underline">
          ← Back to sales
        </Link>
      </div>
    );

  const party =
    (s as any).parties?.name || (s as any).customers?.name || (s as any).govt_agencies?.name || "—";

  return (
    <div className="max-w-3xl mx-auto">
      <div className="mb-2">
        <Link
          to="/sales"
          className="text-xs font-mono uppercase tracking-wider text-muted-foreground hover:text-foreground"
        >
          ← SALES
        </Link>
      </div>
      <PageHeader
        title={
          (
            <span className="flex items-center gap-3">
              <span className="capitalize">{String((s as any).product).replace(/_/g, " ")}</span>
              <Badge variant="secondary" className="capitalize">
                {String((s as any).dispatch_type).replace(/_/g, " ")}
              </Badge>
            </span>
          ) as any
        }
        description={`${fmtDate((s as any).sale_date)} · ${party}`}
      />
      <div className="grid md:grid-cols-2 gap-4">
        <Card className="p-5">
          <h3 className="text-xs font-mono uppercase tracking-wider text-muted-foreground mb-3">
            {t("Sale")}
          </h3>
          <Row k={t("Date")} v={fmtDate((s as any).sale_date)} />
          <Row
            k={t("Product")}
            v={<span className="capitalize">{String((s as any).product).replace(/_/g, " ")}</span>}
          />
          <Row
            k={t("Quantity")}
            v={<span className="font-mono tabular-nums">{ton((s as any).quantity_qtl)}</span>}
          />
          <Row
            k={t("Rate")}
            v={
              <span className="font-mono">
                {inr((s as any).rate)}/{(s as any).product === "rice" ? "qtl" : "ton"}
              </span>
            }
          />
          <Row
            k={t("Total")}
            v={
              <span className="font-mono tabular-nums font-semibold">
                {inr((s as any).total_amount)}
              </span>
            }
          />
          <Row
            k={t("Dispatch")}
            v={
              <span className="capitalize">
                {String((s as any).dispatch_type).replace(/_/g, " ")}
              </span>
            }
          />
          <Row k={t("Truck")} v={(s as any).truck_number || "—"} />
          <Row k={t("Loaded from")} v={(s as any).source_place_name || "—"} />
          <Row k={t("Notes")} v={(s as any).notes || "—"} />
        </Card>
        <Card className="p-5">
          <h3 className="text-xs font-mono uppercase tracking-wider text-muted-foreground mb-3">
            {t("Party & Source")}
          </h3>
          <Row k={t("Customer / Agency")} v={party} />
          <Row
            k={t("Recorded by")}
            v={<span className="font-mono text-xs">{(s as any).profiles?.email || "—"}</span>}
          />
          <Row
            k={t("Recorded at")}
            v={<span className="text-xs">{fmtDateTime((s as any).created_at)}</span>}
          />
        </Card>
      </div>
    </div>
  );
}
