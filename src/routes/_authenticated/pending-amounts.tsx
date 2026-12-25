import { failIfNotLoaded, loadedRows } from "@/lib/loaded-rows";
import { createFileRoute } from "@tanstack/react-router";
import { useLanguage } from "@/lib/language";
import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/lib/db";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Tabs, TabsList, TabsTrigger, TabsContent } from "@/components/ui/tabs";
import { Badge } from "@/components/ui/badge";
import { toast } from "sonner";
import { qtl, ton, tonToQtl, fmtDate, fmtAmount } from "@/lib/format";
import { getIntlLocale } from "@/lib/language-settings";
import { usePendingCounts } from "@/lib/pending-counts";

const parseNumber = (value: string) => value.replace(/[^0-9.]/g, "");

export const Route = createFileRoute("/_authenticated/pending-amounts")({
  head: () => ({ meta: [{ title: "Pending Amounts — Rice Mill Ops" }] }),
  component: PendingAmounts,
});

function PendingAmounts() {
  const { t } = useLanguage();
  const counts = usePendingCounts();

  const { data: pendingBatches } = useQuery({
    queryKey: ["pending-batches"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("paddy_batches")
        .select(
          "*, paddy_intakes(truck_number, gross_weight_qtl, tare_weight_qtl, deduction_qtl, lot_number, purchase_rate_qtl, cancelled_at), procurements(id, purchase_rate, total_amount, payment_mode, supplier_id, suppliers(name))",
        )
        .eq("owner_type", "private")
        .order("created_at", { ascending: false });
      failIfNotLoaded(error, "pending-amounts");
      return (data ?? []).filter((b: any) => {
        // A cancelled truck brought nothing, so nothing is owed for it.
        const trucks = Array.isArray(b.paddy_intakes) ? b.paddy_intakes : [];
        if (trucks.length > 0 && trucks.every((i: any) => i?.cancelled_at)) return false;
        const p = b.procurements?.[0];
        return !p || !p.total_amount || +p.total_amount === 0;
      });
    },
  });

  const { data: pendingSales } = useQuery({
    queryKey: ["pending-sales"],
    queryFn: async () =>
      loadedRows(
        await supabase
          .from("sales")
          .select("*, customers(name)")
          .eq("dispatch_type", "sale")
          .or("total_amount.is.null,total_amount.eq.0")
          .order("created_at", { ascending: false }),
        "pending-amounts",
      ),
  });

  return (
    <div className="max-w-6xl mx-auto">
      <PageHeader
        title={t("Pending Amounts")}
        description={t(
          "Batches and sales recorded by staff that still need their purchase or sale amount entered.",
        )}
      />
      <Tabs defaultValue="batches" className="space-y-4">
        <TabsList>
          <TabsTrigger value="batches" className="gap-2">
            Purchase Amounts
            {(counts.data?.batches ?? 0) > 0 && (
              <Badge variant="destructive" className="h-5 px-1.5">
                {counts.data?.batches}
              </Badge>
            )}
          </TabsTrigger>
          <TabsTrigger value="sales" className="gap-2">
            Sale Amounts
            {(counts.data?.sales ?? 0) > 0 && (
              <Badge variant="destructive" className="h-5 px-1.5">
                {counts.data?.sales}
              </Badge>
            )}
          </TabsTrigger>
        </TabsList>

        <TabsContent value="batches" className="space-y-3">
          {(pendingBatches ?? []).length === 0 && (
            <Card className="p-6 text-sm text-muted-foreground">
              {t("No batches pending — all purchase amounts entered.")}
            </Card>
          )}
          {(pendingBatches ?? []).map((b: any) => (
            <BatchAmountRow key={b.id} batch={b} />
          ))}
        </TabsContent>

        <TabsContent value="sales" className="space-y-3">
          {(pendingSales ?? []).length === 0 && (
            <Card className="p-6 text-sm text-muted-foreground">
              {t("No sales pending — all sale amounts entered.")}
            </Card>
          )}
          {(pendingSales ?? []).map((s: any) => (
            <SaleAmountRow key={s.id} sale={s} />
          ))}
        </TabsContent>
      </Tabs>
    </div>
  );
}

function BatchAmountRow({ batch }: { batch: any }) {
  const { t } = useLanguage();
  const qc = useQueryClient() as any;
  const existing = batch.procurements?.[0];
  // Check if procurement has amount recorded OR an auto-recorded supplier_payment exists
  const { data: existingPay } = useQuery({
    queryKey: ["procurement-payment", batch.id],
    queryFn: async () => {
      const ref = `Auto: procurement ${batch.batch_number}`;
      // Check by reference OR by batch_id (some payment flows attach batch_id)
      const cond = `reference.eq.${ref},batch_id.eq.${batch.id}`;
      const { data, error } = await supabase
        .from("supplier_payments")
        .select("id, amount, batch_id, reference")
        .or(cond)
        .limit(1)
        .maybeSingle();
      failIfNotLoaded(error, "pending-amounts");
      return data ?? null;
    },
  });

  const paymentAlreadyRecorded = !!(
    (existing &&
      +existing.total_amount > 0 &&
      (existing.payment_mode === "cash" || existing.payment_mode === "bank")) ||
    existingPay
  );
  const intake = batch.paddy_intakes?.[0] ?? {};
  // The purchase record keeps the rate per ton; this box is per quintal.
  const defaultRate =
    +existing?.purchase_rate > 0
      ? String(+existing.purchase_rate / 10)
      : intake.purchase_rate_qtl != null
        ? String(intake.purchase_rate_qtl)
        : "";
  const [rate, setRate] = useState(defaultRate);
  const [amount, setAmount] = useState(existing?.total_amount ? String(existing.total_amount) : "");
  const [paymentMode, setPaymentMode] = useState<"cash" | "bank" | "upi" | "cheque" | "credit">(
    existing?.payment_mode || "credit",
  );

  const supplierId = existing?.supplier_id || "";
  const supplierName = existing?.suppliers?.name || batch.owner_name;

  const net = Number(batch.net_quantity_qtl ?? 0);
  const grossFromIntake = Number(intake.gross_weight_qtl ?? 0);
  const tareFromIntake = Number(intake.tare_weight_qtl ?? 0);
  const deductionFromIntake = Number(intake.deduction_qtl ?? 0);
  const physicalQty = Math.max(0, grossFromIntake - tareFromIntake);
  const payableQty = Math.max(0, physicalQty - deductionFromIntake);
  const qtyForPayment = payableQty > 0 ? payableQty : net;
  // Amount = payable qtl × rate per qtl; the stored weights are in tons.
  const computed = Math.round(tonToQtl(qtyForPayment) * (+rate || 0) * 100) / 100;
  const total = amount !== "" ? +amount : computed;

  const saveRate = useMutation({
    mutationFn: async () => {
      const r = +rate;
      if (!r || r <= 0) throw new Error("Enter rate");
      const ratePerTonValue = r * 10;
      const intakeUpdate = await supabase
        .from("paddy_intakes")
        .update({ purchase_rate_qtl: r })
        .eq("batch_id", batch.id);
      if (intakeUpdate.error) throw intakeUpdate.error;

      if (existing?.id) {
        const { error } = await supabase
          .from("procurements")
          .update({ purchase_rate: ratePerTonValue })
          .eq("id", existing.id);
        if (error) throw error;
      } else {
        let sid = supplierId;
        if (!sid) {
          const { data: ex, error: lookupError } = await supabase
            .from("suppliers")
            .select("id")
            .eq("name", batch.owner_name)
            .limit(1)
            .maybeSingle();
          if (lookupError) throw lookupError;
          sid = ex?.id || "";
          if (!sid) {
            const { data: ns, error: se } = await supabase
              .from("suppliers")
              .insert({ name: batch.owner_name })
              .select("id")
              .single();
            if (se) throw se;
            sid = ns.id;
          }
        }
        const { error } = await supabase.from("procurements").insert({
          batch_id: batch.id,
          supplier_id: sid,
          purchase_rate: ratePerTonValue,
          total_amount: 0,
          payment_mode: paymentMode,
        });
        if (error) throw error;
      }
    },
    onSuccess: () => {
      toast.success(t("Rate saved"));
      qc.invalidateQueries();
    },
    onError: (e: any) => toast.error(t(e.message)),
  });

  const saveAmount = useMutation({
    mutationFn: async () => {
      const t = total;
      const r = +rate;
      const purchase_rate = r * 10 || existing?.purchase_rate || 0;
      if (!purchase_rate) throw new Error("Enter rate before saving amount");
      if (!t || t <= 0) throw new Error("Enter amount");
      if (existing?.id) {
        const { error } = await supabase
          .from("procurements")
          .update({
            purchase_rate,
            total_amount: t,
            payment_mode: paymentMode,
            supplier_id: supplierId || existing.supplier_id,
          })
          .eq("id", existing.id);
        if (error) throw error;

        // Auto-record supplier payment for cash/bank, but avoid duplicate inserts
        if (
          (paymentMode === "cash" || paymentMode === "bank") &&
          (supplierId || existing.supplier_id)
        ) {
          const supId = supplierId || existing.supplier_id;
          const ref = `Auto: procurement ${batch.batch_number}`;
          const { data: existingPay, error: payLookupError } = await supabase
            .from("supplier_payments")
            .select("id")
            .eq("reference", ref)
            .limit(1)
            .maybeSingle();
          if (payLookupError) throw payLookupError;
          if (!existingPay) {
            const { error: spErr } = await supabase.from("supplier_payments").insert({
              payment_date: new Date().toISOString().slice(0, 10),
              supplier_id: supId,
              amount: t,
              payment_mode: paymentMode,
              reference: ref,
              batch_id: batch.id,
            });
            if (spErr) throw spErr;
          }
        }
      } else {
        let sid = supplierId;
        if (!sid) {
          const { data: ex, error: lookupError } = await supabase
            .from("suppliers")
            .select("id")
            .eq("name", batch.owner_name)
            .limit(1)
            .maybeSingle();
          if (lookupError) throw lookupError;
          sid = ex?.id || "";
          if (!sid) {
            const { data: ns, error: se } = await supabase
              .from("suppliers")
              .insert({ name: batch.owner_name })
              .select("id")
              .single();
            if (se) throw se;
            sid = ns.id;
          }
        }
        const { error } = await supabase.from("procurements").insert({
          batch_id: batch.id,
          supplier_id: sid,
          purchase_rate,
          total_amount: t,
          payment_mode: paymentMode,
        });
        if (error) throw error;

        // Auto-record supplier payment for cash/bank, but avoid duplicate inserts
        if (paymentMode === "cash" || paymentMode === "bank") {
          const ref = `Auto: procurement ${batch.batch_number}`;
          const { data: existingPay, error: payLookupError } = await supabase
            .from("supplier_payments")
            .select("id")
            .eq("reference", ref)
            .limit(1)
            .maybeSingle();
          if (payLookupError) throw payLookupError;
          if (!existingPay) {
            const { error: spErr } = await supabase.from("supplier_payments").insert({
              payment_date: new Date().toISOString().slice(0, 10),
              supplier_id: sid,
              amount: t,
              payment_mode: paymentMode,
              reference: ref,
              batch_id: batch.id,
            });
            if (spErr) throw spErr;
          }
        }
      }
    },
    onSuccess: () => {
      // Invalidate common lists
      qc.invalidateQueries();
      // Invalidate supplier payments and recent list so Supplier Payments and ledgers refresh
      try {
        qc.invalidateQueries(["recent-supplier-payments"]);
      } catch {
        // A refresh or draft save that fails is not worth stopping for.
      }
      try {
        qc.invalidateQueries(["supplier-payments"]);
      } catch {
        // A refresh or draft save that fails is not worth stopping for.
      }
      // Ensure ledger pages refresh for cash and bank views
      try {
        qc.invalidateQueries(["ledger", "cash"]);
      } catch {
        // A refresh or draft save that fails is not worth stopping for.
      }
      try {
        qc.invalidateQueries(["ledger", "bank"]);
      } catch {
        // A refresh or draft save that fails is not worth stopping for.
      }

      if (paymentMode === "cash" || paymentMode === "bank") {
        toast.success(t("Amount saved — payment recorded"));
      } else {
        toast.success(t("Amount saved"));
      }
    },
    onError: (e: any) => toast.error(t(e.message)),
  });

  return (
    <Card className="p-4">
      <div className="flex flex-col sm:flex-row sm:items-center sm:justify-between gap-3 mb-3">
        <div>
          <div className="font-mono text-sm text-primary">{batch.batch_number}</div>
          <div className="text-lg font-semibold">{batch.owner_name}</div>
          <div className="mt-2 grid sm:grid-cols-7 gap-3 text-sm text-slate-700">
            <div className="rounded-md bg-slate-50 px-3 py-2">
              <div className="text-[10px] uppercase tracking-[0.16em] text-slate-500">
                {t("Moisture")}
              </div>
              <div className="font-medium">{batch.moisture_pct ?? "—"}%</div>
            </div>
            <div className="rounded-md bg-slate-50 px-3 py-2">
              <div className="text-[10px] uppercase tracking-[0.16em] text-slate-500">
                {t("Variety")}
              </div>
              <div className="font-medium">{batch.variety || "—"}</div>
            </div>
            <div className="rounded-md bg-slate-50 px-3 py-2">
              <div className="text-[10px] uppercase tracking-[0.16em] text-slate-500">
                {t("Gross")}
              </div>
              <div className="font-medium">
                {batch.paddy_intakes?.[0]?.gross_weight_qtl
                  ? qtl(tonToQtl(batch.paddy_intakes[0].gross_weight_qtl))
                  : t("Pending")}
              </div>
            </div>
            <div className="rounded-md bg-slate-50 px-3 py-2">
              <div className="text-[10px] uppercase tracking-[0.16em] text-slate-500">
                {t("Tare")}
              </div>
              <div className="font-medium">
                {batch.paddy_intakes?.[0]?.tare_weight_qtl
                  ? qtl(tonToQtl(batch.paddy_intakes[0].tare_weight_qtl))
                  : t("Pending")}
              </div>
            </div>
            <div className="rounded-md bg-slate-50 px-3 py-2">
              <div className="text-[10px] uppercase tracking-[0.16em] text-slate-500">
                {t("Deduction")}
              </div>
              <div className="font-medium">
                {Number(batch.net_quantity_qtl ?? 0) > 0 || batch.paddy_intakes?.[0]?.deduction_qtl
                  ? qtl(tonToQtl(batch.paddy_intakes?.[0]?.deduction_qtl ?? 0))
                  : t("Pending")}
              </div>
            </div>
            <div className="rounded-md bg-slate-50 px-3 py-2">
              <div className="text-[10px] uppercase tracking-[0.16em] text-slate-500">
                {t("Net")}
              </div>
              <div className="font-medium">{net > 0 ? qtl(tonToQtl(net)) : t("Pending")}</div>
            </div>
            <div className="rounded-md bg-slate-50 px-3 py-2">
              <div className="text-[10px] uppercase tracking-[0.16em] text-slate-500">
                {t("Payable")}
              </div>
              <div className="font-medium">
                {qtyForPayment > 0 ? qtl(tonToQtl(qtyForPayment)) : t("Pending")}
              </div>
            </div>
            <div className="rounded-md bg-slate-50 px-3 py-2">
              <div className="text-[10px] uppercase tracking-[0.16em] text-slate-500">
                {t("Truck")}
              </div>
              <div className="font-medium">{batch.paddy_intakes?.[0]?.truck_number || "—"}</div>
            </div>
          </div>
        </div>
        {existing && <Badge variant="outline">{t("Procurement exists · amount 0")}</Badge>}
      </div>
      <div className="grid sm:grid-cols-[1.5fr_1.5fr_1fr_auto] gap-3">
        <div className="space-y-2">
          <div>
            <Label className="text-xs">{t("Rate (₹/qtl)")}</Label>
            <Input
              type="number"
              step="0.01"
              value={rate}
              onChange={(e) => {
                setRate(e.target.value);
                setAmount("");
              }}
            />
          </div>
          <div className="text-xs text-muted-foreground">
            {t("Amount = payable qtl × rate per qtl.")}
          </div>
          <div className="flex justify-end">
            <Button
              size="sm"
              className="w-auto px-4"
              onClick={() => saveRate.mutate()}
              disabled={saveRate.isPending}
            >
              {saveRate.isPending ? t("Saving...") : t("Save Rate")}
            </Button>
          </div>
        </div>
        <div className="space-y-2">
          <Label className="text-xs">{t("Amount (₹)")}</Label>
          <Input
            type="text"
            inputMode="decimal"
            step="0.01"
            value={amount === "" ? (computed ? fmtAmount(computed, 2) : "") : fmtAmount(amount, 2)}
            onChange={(e) => setAmount(parseNumber(e.target.value))}
            placeholder={t("auto")}
          />
        </div>
        <div className="space-y-2">
          <Label className="text-xs">{t("Payment")}</Label>
          <Select value={paymentMode} onValueChange={(v: any) => setPaymentMode(v)}>
            <SelectTrigger>
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="cash">{t("Cash")}</SelectItem>
              <SelectItem value="bank">{t("Bank")}</SelectItem>
              <SelectItem value="credit">{t("Credit")}</SelectItem>
            </SelectContent>
          </Select>
        </div>
        <div className="flex items-end justify-end">
          {paymentAlreadyRecorded && (paymentMode === "cash" || paymentMode === "bank") ? (
            <Button size="sm" className="w-full sm:w-auto" disabled>
              {t("Payment recorded")}
            </Button>
          ) : (
            <Button
              size="sm"
              className="w-full sm:w-auto"
              onClick={() => saveAmount.mutate()}
              disabled={saveAmount.isPending}
            >
              {saveAmount.isPending
                ? t("Saving...")
                : paymentMode === "cash" || paymentMode === "bank"
                  ? t("Record Payment")
                  : t("Save Amount")}
            </Button>
          )}
        </div>
      </div>
    </Card>
  );
}

function SaleAmountRow({ sale }: { sale: any }) {
  const { t } = useLanguage();
  const qc = useQueryClient();
  const [rate, setRate] = useState("");
  const [amount, setAmount] = useState("");
  const [paymentMode, setPaymentMode] = useState<"cash" | "bank" | "upi" | "cheque" | "credit">(
    "credit",
  );
  const q = +sale.quantity_qtl || 0;
  const computed = (+rate || 0) * q;
  const total = amount !== "" ? +amount : computed;

  const save = useMutation({
    mutationFn: async () => {
      const receiptCustomerId = sale.customer_id || sale.party_id;
      if (!total || total <= 0) throw new Error("Enter amount");
      if (!receiptCustomerId) throw new Error("Sale customer is missing");

      const saleRate = +rate || total / q;
      if (!saleRate || saleRate <= 0) throw new Error("Enter rate or amount to calculate rate");

      const { error: updateError } = await supabase
        .from("sales")
        .update({ rate: saleRate, total_amount: total })
        .eq("id", sale.id);
      if (updateError) throw updateError;

      // Ensure customer outstanding correctly reflects this sale
      const { data: cust, error: custLookupError } = await supabase
        .from("customers")
        .select("outstanding")
        .eq("id", receiptCustomerId)
        .maybeSingle();
      if (custLookupError) throw custLookupError;
      const outstanding = +cust?.outstanding || 0;
      const { error: custUpdateError } = await supabase
        .from("customers")
        .update({ outstanding: outstanding + total })
        .eq("id", receiptCustomerId);
      if (custUpdateError) throw custUpdateError;

      // For cash/bank/upi/cheque sales, record the receipt so it flows into collections and cashbook/bankbook
      if (paymentMode !== "credit") {
        const reference = `Auto: sale ${sale.id}`;
        const { data: existingCollection, error: collLookupError } = await supabase
          .from("collections")
          .select("id")
          .eq("reference", reference)
          .limit(1)
          .maybeSingle();
        if (collLookupError) throw collLookupError;
        if (!existingCollection) {
          const { error: collError } = await supabase.from("collections").insert({
            receipt_date: new Date().toISOString().slice(0, 10),
            customer_id: receiptCustomerId,
            amount: total,
            payment_mode: paymentMode,
            reference,
          });
          if (collError) throw collError;
        }
      }
    },
    onSuccess: () => {
      toast.success(
        paymentMode === "credit"
          ? t("Sale amount saved")
          : t("Sale amount saved and payment recorded"),
      );
      qc.invalidateQueries();
    },
    onError: (e: any) => toast.error(t(e.message)),
  });

  return (
    <Card className="p-4">
      <div className="flex items-center justify-between mb-3">
        <div>
          <div className="text-sm font-medium">{sale.customers?.name || "—"}</div>
          <div className="text-xs text-muted-foreground">
            {fmtDate(sale.sale_date)} · {sale.product?.replace(/_/g, " ")} · {ton(q)}{" "}
            {sale.truck_number ? `· ${sale.truck_number}` : ""}{" "}
            {sale.source_place_name ? `· Loaded from: ${sale.source_place_name}` : ""}
          </div>
        </div>
      </div>
      <div className="grid sm:grid-cols-4 gap-3 items-end">
        <div className="space-y-1">
          <Label className="text-xs">{t("Rate (₹/qtl)")}</Label>
          <Input
            type="number"
            step="0.01"
            value={rate}
            onChange={(e) => {
              setRate(e.target.value);
              setAmount("");
            }}
          />
        </div>
        <div className="space-y-1">
          <Label className="text-xs">{t("Amount (₹)")}</Label>
          <Input
            type="text"
            inputMode="decimal"
            step="0.01"
            value={amount === "" ? (computed ? fmtAmount(computed, 2) : "") : fmtAmount(amount, 2)}
            onChange={(e) => setAmount(parseNumber(e.target.value))}
            placeholder={t("auto")}
          />
        </div>
        <div className="space-y-1">
          <Label className="text-xs">{t("Payment Mode")}</Label>
          <Select value={paymentMode} onValueChange={(v: any) => setPaymentMode(v)}>
            <SelectTrigger>
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="cash">{t("Cash")}</SelectItem>
              <SelectItem value="bank">{t("Bank")}</SelectItem>
              <SelectItem value="upi">{t("UPI")}</SelectItem>
              <SelectItem value="cheque">{t("Cheque")}</SelectItem>
              <SelectItem value="credit">{t("Credit")}</SelectItem>
            </SelectContent>
          </Select>
        </div>
        <div>
          <Button
            size="sm"
            className="w-full"
            onClick={() => save.mutate()}
            disabled={save.isPending}
          >
            {save.isPending
              ? t("Saving...")
              : paymentMode === "credit"
                ? t("Save Amount")
                : t("Record Payment")}
          </Button>
        </div>
      </div>
    </Card>
  );
}
