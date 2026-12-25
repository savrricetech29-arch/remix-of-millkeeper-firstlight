import { useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/lib/db";
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogDescription,
  DialogFooter,
} from "@/components/ui/dialog";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Card } from "@/components/ui/card";
import { toast } from "sonner";
import { Plus, Trash2, ChevronDown, ChevronUp } from "lucide-react";
import { useLanguage } from "@/lib/language";

type Party = { name: string; amount: string };
type PaddyBatch = {
  batch_number: string;
  quantity: string;
  owner_name: string;
  owner_type: "private" | "government";
  variety: string;
};
type RiceBatch = { batch_number: string; quantity: string; grade: string; variety: string };

const PRODUCTS = [
  { key: "paddy", label: "Paddy" },
  { key: "rice", label: "Rice" },
  { key: "bran", label: "Bran" },
  { key: "broken_rice", label: "Broken Rice" },
  { key: "husk", label: "Husk" },
] as const;

export function OpeningBalancesWizard({
  open,
  onOpenChange,
}: {
  open: boolean;
  onOpenChange: (v: boolean) => void;
}) {
  const { t } = useLanguage();
  const qc = useQueryClient() as any;
  const [cash, setCash] = useState("");
  const [bank, setBank] = useState("");
  const [stocks, setStocks] = useState<Record<string, string>>({});
  const [receivables, setReceivables] = useState<Party[]>([]);
  const [payables, setPayables] = useState<Party[]>([]);
  const [paddyBatches, setPaddyBatches] = useState<PaddyBatch[]>([]);
  const [riceBatches, setRiceBatches] = useState<RiceBatch[]>([]);
  const [showPaddyBatches, setShowPaddyBatches] = useState(false);
  const [showRiceBatches, setShowRiceBatches] = useState(false);

  const save = useMutation({
    mutationFn: async () => {
      // 1) Mill settings — opening cash/bank
      const { error: msErr } = await supabase.from("mill_settings" as any).upsert(
        {
          id: 1,
          opening_cash: Number(cash) || 0,
          opening_bank: Number(bank) || 0,
          opening_balances_set: true,
          set_at: new Date().toISOString(),
        },
        { onConflict: "id" },
      );
      if (msErr) throw msErr;

      // 2) Inventory — set absolute opening quantities (upsert)
      for (const p of PRODUCTS) {
        const q = Number(stocks[p.key]) || 0;
        const { error } = await supabase
          .from("inventory")
          .upsert(
            { product: p.key as any, quantity_qtl: q, updated_at: new Date().toISOString() },
            { onConflict: "product" },
          );
        if (error) throw error;
      }

      // 3) Receivables — create customers with opening outstanding
      for (const r of receivables) {
        const amt = Number(r.amount) || 0;
        if (!r.name.trim() || amt <= 0) continue;
        const { error } = await supabase
          .from("customers")
          .insert({ name: r.name.trim(), outstanding: amt });
        if (error) throw error;
      }

      // 4) Payables — create suppliers with opening outstanding
      for (const p of payables) {
        const amt = Number(p.amount) || 0;
        if (!p.name.trim() || amt <= 0) continue;
        const { error } = await supabase
          .from("suppliers")
          .insert({ name: p.name.trim(), outstanding: amt });
        if (error) throw error;
      }

      // 5) Paddy Batches — insert opening batches
      for (const pb of paddyBatches) {
        if (!pb.batch_number.trim() || !pb.quantity || Number(pb.quantity) <= 0) continue;
        const { error } = await supabase.from("paddy_batches").insert({
          batch_number: pb.batch_number.trim(),
          net_quantity_qtl: Number(pb.quantity),
          remaining_qtl: Number(pb.quantity),
          owner_name: pb.owner_name.trim() || "Unknown",
          owner_type: pb.owner_type,
          variety: pb.variety.trim() || null,
          status: "available",
          moisture_pct: null,
          location: null,
          storage_choice: "stored",
        });
        if (error) throw error;
      }

      // 6) Rice Batches — insert opening batches
      for (const rb of riceBatches) {
        if (!rb.batch_number.trim() || !rb.quantity || Number(rb.quantity) <= 0) continue;
        const { error } = await supabase.from("rice_batches").insert({
          batch_number: rb.batch_number.trim(),
          quantity_qtl: Number(rb.quantity),
          remaining_qtl: Number(rb.quantity),
          grade: rb.grade.trim() || null,
          variety: rb.variety.trim() || null,
          status: "available",
        });
        if (error) throw error;
      }
    },
    onSuccess: () => {
      toast.success(t("Opening balances saved"));
      qc.invalidateQueries();
      onOpenChange(false);
    },
    onError: (e: any) => toast.error(e.message || t("Could not save opening balances")),
  });

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-w-2xl max-h-[90vh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle>{t("Welcome — Set Up Your Mill")}</DialogTitle>
          <DialogDescription>
            {t(
              "Enter the current state of your plant. Calculations will start from these opening figures. You can skip any field that is zero.",
            )}
          </DialogDescription>
        </DialogHeader>

        <div className="space-y-5 py-2">
          <Card className="p-4 space-y-3">
            <h3 className="text-sm font-semibold">{t("Cash & Bank")}</h3>
            <div className="grid grid-cols-2 gap-3">
              <div>
                <Label>{t("Cash in hand (₹)")}</Label>
                <Input
                  type="number"
                  min="0"
                  step="0.01"
                  value={cash}
                  onChange={(e) => setCash(e.target.value)}
                  placeholder="0"
                />
              </div>
              <div>
                <Label>{t("Bank balance (₹)")}</Label>
                <Input
                  type="number"
                  min="0"
                  step="0.01"
                  value={bank}
                  onChange={(e) => setBank(e.target.value)}
                  placeholder="0"
                />
              </div>
            </div>
          </Card>

          <Card className="p-4 space-y-3">
            <h3 className="text-sm font-semibold">{t("Stock on hand (in tons)")}</h3>
            <div className="grid grid-cols-2 sm:grid-cols-3 gap-3">
              {PRODUCTS.map((p) => (
                <div key={p.key}>
                  <Label>{t(p.label)}</Label>
                  <Input
                    type="number"
                    min="0"
                    step="0.001"
                    value={stocks[p.key] || ""}
                    onChange={(e) => setStocks((s) => ({ ...s, [p.key]: e.target.value }))}
                    placeholder="0"
                  />
                </div>
              ))}
            </div>
          </Card>

          <Card className="p-4 space-y-3">
            <div className="flex items-center justify-between">
              <h3 className="text-sm font-semibold">{t("Receivables (customers who owe you)")}</h3>
              <Button
                type="button"
                size="sm"
                variant="outline"
                onClick={() => setReceivables((r) => [...r, { name: "", amount: "" }])}
              >
                <Plus className="h-3 w-3 mr-1" /> {t("Add")}
              </Button>
            </div>
            {receivables.length === 0 && (
              <p className="text-xs text-muted-foreground">
                {t("None — click Add to enter pending receivables.")}
              </p>
            )}
            {receivables.map((r, i) => (
              <div key={i} className="grid grid-cols-[1fr_140px_auto] gap-2">
                <Input
                  placeholder={t("Customer name")}
                  value={r.name}
                  onChange={(e) =>
                    setReceivables((arr) =>
                      arr.map((x, j) => (j === i ? { ...x, name: e.target.value } : x)),
                    )
                  }
                />
                <Input
                  type="number"
                  min="0"
                  step="0.01"
                  placeholder={t("Amount (₹)")}
                  value={r.amount}
                  onChange={(e) =>
                    setReceivables((arr) =>
                      arr.map((x, j) => (j === i ? { ...x, amount: e.target.value } : x)),
                    )
                  }
                />
                <Button
                  type="button"
                  size="icon"
                  variant="ghost"
                  onClick={() => setReceivables((arr) => arr.filter((_, j) => j !== i))}
                >
                  <Trash2 className="h-4 w-4" />
                </Button>
              </div>
            ))}
          </Card>

          <Card className="p-4 space-y-3">
            <div className="flex items-center justify-between">
              <h3 className="text-sm font-semibold">{t("Payables (suppliers you owe)")}</h3>
              <Button
                type="button"
                size="sm"
                variant="outline"
                onClick={() => setPayables((r) => [...r, { name: "", amount: "" }])}
              >
                <Plus className="h-3 w-3 mr-1" /> {t("Add")}
              </Button>
            </div>
            {payables.length === 0 && (
              <p className="text-xs text-muted-foreground">
                {t("None — click Add to enter pending payables.")}
              </p>
            )}
            {payables.map((r, i) => (
              <div key={i} className="grid grid-cols-[1fr_140px_auto] gap-2">
                <Input
                  placeholder={t("Supplier name")}
                  value={r.name}
                  onChange={(e) =>
                    setPayables((arr) =>
                      arr.map((x, j) => (j === i ? { ...x, name: e.target.value } : x)),
                    )
                  }
                />
                <Input
                  type="number"
                  min="0"
                  step="0.01"
                  placeholder={t("Amount (₹)")}
                  value={r.amount}
                  onChange={(e) =>
                    setPayables((arr) =>
                      arr.map((x, j) => (j === i ? { ...x, amount: e.target.value } : x)),
                    )
                  }
                />
                <Button
                  type="button"
                  size="icon"
                  variant="ghost"
                  onClick={() => setPayables((arr) => arr.filter((_, j) => j !== i))}
                >
                  <Trash2 className="h-4 w-4" />
                </Button>
              </div>
            ))}
          </Card>

          <Card className="p-4 space-y-3">
            <button
              type="button"
              className="w-full flex items-center justify-between"
              onClick={() => setShowPaddyBatches(!showPaddyBatches)}
            >
              <h3 className="text-sm font-semibold">{t("Paddy Batches (Optional)")}</h3>
              {showPaddyBatches ? (
                <ChevronUp className="h-4 w-4" />
              ) : (
                <ChevronDown className="h-4 w-4" />
              )}
            </button>
            {showPaddyBatches && (
              <div className="space-y-3 pt-2 border-t">
                <p className="text-xs text-muted-foreground">
                  {t("Add any existing paddy batches in your mill.")}
                </p>
                {paddyBatches.length === 0 && (
                  <p className="text-xs text-muted-foreground">
                    {t("None — click Add to enter paddy batches.")}
                  </p>
                )}
                {paddyBatches.map((pb, i) => (
                  <div key={i} className="space-y-2 p-2 border rounded-md">
                    <div className="grid grid-cols-2 gap-2">
                      <Input
                        placeholder={t("Batch number")}
                        value={pb.batch_number}
                        onChange={(e) =>
                          setPaddyBatches((arr) =>
                            arr.map((x, j) =>
                              j === i ? { ...x, batch_number: e.target.value } : x,
                            ),
                          )
                        }
                      />
                      <Input
                        type="number"
                        placeholder={t("Quantity (ton)")}
                        step="0.001"
                        value={pb.quantity}
                        onChange={(e) =>
                          setPaddyBatches((arr) =>
                            arr.map((x, j) => (j === i ? { ...x, quantity: e.target.value } : x)),
                          )
                        }
                      />
                      <Input
                        placeholder={t("Owner name")}
                        value={pb.owner_name}
                        onChange={(e) =>
                          setPaddyBatches((arr) =>
                            arr.map((x, j) => (j === i ? { ...x, owner_name: e.target.value } : x)),
                          )
                        }
                      />
                      <select
                        value={pb.owner_type}
                        onChange={(e) =>
                          setPaddyBatches((arr) =>
                            arr.map((x, j) =>
                              j === i
                                ? { ...x, owner_type: e.target.value as "private" | "government" }
                                : x,
                            ),
                          )
                        }
                        className="px-2 py-1 text-sm border rounded"
                      >
                        <option value="private">{t("Private")}</option>
                        <option value="government">{t("Government")}</option>
                      </select>
                      <Input
                        placeholder={t("Variety (e.g., HMT)")}
                        value={pb.variety}
                        onChange={(e) =>
                          setPaddyBatches((arr) =>
                            arr.map((x, j) => (j === i ? { ...x, variety: e.target.value } : x)),
                          )
                        }
                      />
                      <Button
                        type="button"
                        size="sm"
                        variant="ghost"
                        onClick={() => setPaddyBatches((arr) => arr.filter((_, j) => j !== i))}
                        className="col-span-2"
                      >
                        <Trash2 className="h-3 w-3 mr-1" /> {t("Remove")}
                      </Button>
                    </div>
                  </div>
                ))}
                <Button
                  type="button"
                  size="sm"
                  variant="outline"
                  onClick={() =>
                    setPaddyBatches((r) => [
                      ...r,
                      {
                        batch_number: "",
                        quantity: "",
                        owner_name: "",
                        owner_type: "private",
                        variety: "",
                      },
                    ])
                  }
                >
                  <Plus className="h-3 w-3 mr-1" /> {t("Add Paddy Batch")}
                </Button>
              </div>
            )}
          </Card>

          <Card className="p-4 space-y-3">
            <button
              type="button"
              className="w-full flex items-center justify-between"
              onClick={() => setShowRiceBatches(!showRiceBatches)}
            >
              <h3 className="text-sm font-semibold">{t("Rice Batches (Optional)")}</h3>
              {showRiceBatches ? (
                <ChevronUp className="h-4 w-4" />
              ) : (
                <ChevronDown className="h-4 w-4" />
              )}
            </button>
            {showRiceBatches && (
              <div className="space-y-3 pt-2 border-t">
                <p className="text-xs text-muted-foreground">
                  {t("Add any existing rice batches in your mill.")}
                </p>
                {riceBatches.length === 0 && (
                  <p className="text-xs text-muted-foreground">
                    {t("None — click Add to enter rice batches.")}
                  </p>
                )}
                {riceBatches.map((rb, i) => (
                  <div key={i} className="space-y-2 p-2 border rounded-md">
                    <div className="grid grid-cols-2 gap-2">
                      <Input
                        placeholder={t("Batch number")}
                        value={rb.batch_number}
                        onChange={(e) =>
                          setRiceBatches((arr) =>
                            arr.map((x, j) =>
                              j === i ? { ...x, batch_number: e.target.value } : x,
                            ),
                          )
                        }
                      />
                      <Input
                        type="number"
                        placeholder={t("Quantity (ton)")}
                        step="0.001"
                        value={rb.quantity}
                        onChange={(e) =>
                          setRiceBatches((arr) =>
                            arr.map((x, j) => (j === i ? { ...x, quantity: e.target.value } : x)),
                          )
                        }
                      />
                      <Input
                        placeholder={t("Grade (e.g., A, B, C)")}
                        value={rb.grade}
                        onChange={(e) =>
                          setRiceBatches((arr) =>
                            arr.map((x, j) => (j === i ? { ...x, grade: e.target.value } : x)),
                          )
                        }
                      />
                      <Input
                        placeholder={t("Variety (e.g., Basmati)")}
                        value={rb.variety}
                        onChange={(e) =>
                          setRiceBatches((arr) =>
                            arr.map((x, j) => (j === i ? { ...x, variety: e.target.value } : x)),
                          )
                        }
                      />
                      <Button
                        type="button"
                        size="sm"
                        variant="ghost"
                        onClick={() => setRiceBatches((arr) => arr.filter((_, j) => j !== i))}
                        className="col-span-2"
                      >
                        <Trash2 className="h-3 w-3 mr-1" /> {t("Remove")}
                      </Button>
                    </div>
                  </div>
                ))}
                <Button
                  type="button"
                  size="sm"
                  variant="outline"
                  onClick={() =>
                    setRiceBatches((r) => [
                      ...r,
                      { batch_number: "", quantity: "", grade: "", variety: "" },
                    ])
                  }
                >
                  <Plus className="h-3 w-3 mr-1" /> {t("Add Rice Batch")}
                </Button>
              </div>
            )}
          </Card>
        </div>

        <DialogFooter>
          <Button variant="outline" onClick={() => onOpenChange(false)}>
            {t("Skip for now")}
          </Button>
          <Button onClick={() => save.mutate()} disabled={save.isPending}>
            {save.isPending ? t("Saving…") : t("Save & start")}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
