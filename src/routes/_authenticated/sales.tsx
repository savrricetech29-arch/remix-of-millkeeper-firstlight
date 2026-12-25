import { loadedRows } from "@/lib/loaded-rows";
import { createFileRoute } from "@tanstack/react-router";
import {
  findPartyByName,
  insertOrReuseParty,
  resolveTruckOwner,
  truckOwnerUpdates,
} from "@/lib/party-match";
import { useLanguage } from "@/lib/language";
import { useEffect, useMemo, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/lib/db";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Button } from "@/components/ui/button";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { StorageActivityCard } from "@/components/storage-activity-card";
import { toast } from "sonner";
import { inr, ton, fmtDate, fmtAmount } from "@/lib/format";
import { PLACE_KIND_LABELS, placeEntries } from "@/lib/storage-moves";
import { useRiceLotRecords } from "@/lib/use-rice-lots";
import {
  SELLABLE_PLACE_KINDS,
  allocateSaleLots,
  saleLotLabel,
  sellableRiceLots,
} from "@/lib/rice-sales";
import { isPlacePicked } from "@/lib/place-picks";
import { usePlacePick } from "@/lib/use-place-picks";
import { useRoles, useSession } from "@/lib/auth";

export const Route = createFileRoute("/_authenticated/sales")({
  head: () => ({ meta: [{ title: "Sales & Dispatch — Rice Mill Ops" }] }),
  component: Sales,
});

const PRODUCTS = ["rice", "bran", "broken_rice", "husk", "paddy"] as const;
const PRODUCT_LABELS: Record<string, string> = {
  rice: "Rice",
  bran: "Bran",
  broken_rice: "Broken Rice",
  husk: "Husk",
  paddy: "Paddy",
};

function Sales() {
  const { t } = useLanguage();
  const qc = useQueryClient() as any;
  const supabaseAny = supabase as any;
  const { user } = useSession();
  const { data: roles = [] } = useRoles(user);
  const canEditAmount = roles.includes("owner") || roles.includes("accounts");

  // New state for sales list sorting, searching and pagination
  const [activeTab, setActiveTab] = useState<"dispatches" | "sales-batches">("sales-batches");

  const [form, setForm] = useState({
    sale_date: new Date().toISOString().slice(0, 10),
    dispatch_type: "sale" as "sale" | "government_return",
    party_id: "",
    customer_name: "",
    customer_phone: "",
    govt_centre_id: "",
    product: "rice" as (typeof PRODUCTS)[number],
    truck_number: "",
    truck_owner_party_id: "",
    truck_owner_name: "",
    truck_owner_number: "",
    quantity: "",
    rate: "",
    amount: "",
    notes: "",
  });
  const [riceLot, setRiceLot] = useState("");
  const [selectedFinalRiceSiloId, setSelectedFinalRiceSiloId] = useState("");
  const [pendingLoads, setPendingLoads] = useState<any[]>([]);

  useEffect(() => {
    if (typeof window === "undefined") return;
    try {
      const stored = window.localStorage.getItem("sales-pending-loads");
      if (stored) setPendingLoads(JSON.parse(stored));
    } catch {
      // ignore invalid local storage
    }
  }, []);

  useEffect(() => {
    if (typeof window === "undefined") return;
    window.localStorage.setItem("sales-pending-loads", JSON.stringify(pendingLoads));
  }, [pendingLoads]);
  const { data: parties } = useQuery<any[]>({
    queryKey: ["parties"],
    queryFn: async () =>
      loadedRows(await supabaseAny.from("parties").select("*").order("name"), "sales"),
  });
  const { data: truckOwners } = useQuery<any[]>({
    queryKey: ["truck-owners"],
    queryFn: async () => {
      const res = await supabaseAny
        .from("parties")
        .select("id, name, phone, truck_number")
        .eq("party_category", "truck_owner")
        .order("created_at", { ascending: false })
        .limit(200);
      if (res.error) throw res.error;
      return res.data ?? [];
    },
  });
  const { data: agencies } = useQuery({
    queryKey: ["govt-agencies"],
    queryFn: async () =>
      loadedRows(await supabaseAny.from("govt_agencies").select("*").order("name"), "sales"),
  });
  // Rice can be loaded from wherever it is kept; Settings picks which places are offered.
  const salesPick = usePlacePick("sales");
  const riceRecords = useRiceLotRecords(true);
  const { data: ricePlaces, isLoading: finalRiceAvailabilityLoading } = useQuery<any[]>({
    queryKey: ["sales-rice-places"],
    queryFn: async () => {
      const res = await supabaseAny
        .from("storage_places")
        .select(
          "id, name, type, quantity, capacity, activity_status, loading_qty_qtl, drying_qty, drying_status, unloading_qty, loading_started_at, loaded_at, drying_started_at, drying_completed_at",
        )
        .in("type", [...SELLABLE_PLACE_KINDS])
        .order("name");
      if (res.error) throw res.error;
      return res.data ?? [];
    },
  });
  const ricePlaceIds = useMemo(
    () => (ricePlaces ?? []).map((place: any) => String(place.id)),
    [ricePlaces],
  );
  // What moved into and out of those places, and what was sold from them.
  const { data: riceMovements } = useQuery<any[]>({
    queryKey: ["sales-rice-movements", ricePlaceIds],
    enabled: ricePlaceIds.length > 0,
    queryFn: async () => {
      const ids = ricePlaceIds.join(",");
      const res = await supabaseAny
        .from("drying_events")
        .select(
          "id, qty, status, dryer_id, paddy_silo_id, unload_silo_id, created_at, unloaded_at, process, variety, process_done, rice_stage, issued_group_key, plant_batch_id, dried_plant_batch_id, cooked_plant_batch_id, paddy_issued_for_production_id",
        )
        .in("status", ["unloaded", "issued_to_production", "sold"])
        .or(`paddy_silo_id.in.(${ids}),unload_silo_id.in.(${ids})`)
        .order("created_at", { ascending: false });
      if (res.error) throw res.error;
      return res.data ?? [];
    },
  });
  // What each dryer is holding right now.
  const dryerIds = useMemo(
    () =>
      (ricePlaces ?? [])
        .filter((place: any) => place.type === "dryer")
        .map((place: any) => String(place.id)),
    [ricePlaces],
  );
  const { data: dryerLoads } = useQuery<any[]>({
    queryKey: ["sales-dryer-loads", dryerIds],
    enabled: dryerIds.length > 0,
    queryFn: async () => {
      const res = await supabaseAny
        .from("drying_events")
        .select(
          "id, qty, status, dryer_id, paddy_silo_id, unload_silo_id, created_at, unloaded_at, process, variety, issued_group_key",
        )
        .in("status", ["issued", "unloaded"])
        .in("dryer_id", dryerIds)
        .order("created_at", { ascending: false });
      if (res.error) throw res.error;
      return res.data ?? [];
    },
  });
  useEffect(() => {
    if (
      form.product !== "rice" ||
      (form.dispatch_type !== "sale" && form.dispatch_type !== "government_return")
    ) {
      setRiceLot("");
      setSelectedFinalRiceSiloId("");
    }
  }, [form.product, form.dispatch_type]);

  useEffect(() => {
    if (activeTab === "sales-batches" && form.product !== "rice") {
      setForm({ ...form, product: "rice" });
    }
  }, [activeTab, form.product]);

  const sanitizePhoneInput = (value: string, existingValue?: string) => {
    const digits = (value ?? "").replace(/\D/g, "");
    const existingDigits = (existingValue ?? "").replace(/\D/g, "");
    if (!digits) return "";
    if (existingDigits && digits === existingDigits) return existingValue ?? digits;
    if (digits.length > 10) {
      toast.error(t("Phone number cannot exceed 10 digits"));
      return digits.slice(0, 10);
    }
    return digits;
  };

  const normalizeIdValue = (value: string) =>
    value
      .trim()
      .toLowerCase()
      .replace(/[^a-z0-9]/g, "");

  const customerParties = useMemo(
    () => (parties ?? []).filter((p: any) => p.party_category === "customer"),
    [parties],
  );
  const customerSuggestions = useMemo(() => {
    const needle = form.customer_name.trim().toLowerCase();
    if (!needle) return [];
    return customerParties
      .filter((p: any) => {
        const name = (p.name || "").toLowerCase();
        const phone = (p.phone || "").toLowerCase();
        return name.includes(needle) || phone.includes(needle);
      })
      .slice(0, 6);
  }, [customerParties, form.customer_name]);

  const truckNumberSuggestions = useMemo(() => {
    const needle = normalizeIdValue(form.truck_number || "");
    if (!needle) return [];
    return (truckOwners ?? [])
      .filter((row: any) => {
        const truckNumber = normalizeIdValue(row.truck_number || "");
        if (!truckNumber || truckNumber === needle) return false;
        return truckNumber.includes(needle);
      })
      .slice(0, 6);
  }, [truckOwners, form.truck_number]);

  const truckOwnerSuggestions = useMemo(() => {
    const needle = (form.truck_owner_name || "").trim().toLowerCase();
    if (!needle) return [];
    return (truckOwners ?? [])
      .filter((row: any) => {
        const ownerName = (row.name || "").trim().toLowerCase();
        if (!ownerName || ownerName === needle) return false;
        return ownerName.includes(needle);
      })
      .slice(0, 6);
  }, [truckOwners, form.truck_owner_name]);

  const finalRiceSiloOptions = useMemo(() => {
    return (ricePlaces ?? [])
      .filter((place: any) => isPlacePicked(salesPick, place))
      .map((place: any) => ({
        place,
        entries: sellableRiceLots(
          placeEntries(place, {
            ...riceRecords,
            dryingEvents: place.type === "dryer" ? (dryerLoads ?? []) : (riceMovements ?? []),
          }),
        ),
      }))
      .filter((option: any) => option.entries.length > 0);
  }, [ricePlaces, riceRecords, riceMovements, dryerLoads, salesPick]);
  const selectedSource = useMemo(
    () =>
      finalRiceSiloOptions.find(
        (option: any) => String(option.place.id) === String(selectedFinalRiceSiloId),
      ) ?? null,
    [finalRiceSiloOptions, selectedFinalRiceSiloId],
  );
  const selectedFinalRiceEntries: any[] = selectedSource?.entries ?? [];

  const unloadingSiloIds = useMemo(
    () =>
      new Set<string>(
        (pendingLoads || [])
          .map((p: any) => String(p.source_place_id || p.final_rice_silo_id || ""))
          .filter(Boolean),
      ),
    [pendingLoads],
  );

  const riceLotOptions = useMemo(() => {
    const lotSet = new Set<string>();
    selectedFinalRiceEntries.forEach((entry: any) => {
      const lot = saleLotLabel(entry);
      if (lot !== "—") lotSet.add(lot);
    });
    return Array.from(lotSet).sort((a, b) => a.localeCompare(b));
  }, [selectedFinalRiceEntries]);
  const availableRiceSilosForLot = useMemo(() => {
    return selectedFinalRiceEntries
      .filter((entry: any) => !riceLot || saleLotLabel(entry) === riceLot)
      .map((entry: any) => ({
        id: entry.id,
        entry,
        batchNumber: saleLotLabel(entry),
        availableQty: entry.quantity,
        completedAt: entry.loadedAt || null,
        unpolished: entry.riceStage === "unpolished",
      }));
  }, [selectedFinalRiceEntries, riceLot]);
  const selectedRiceSiloName: string = selectedSource?.place?.name || "";

  const quantityTon = +form.quantity || 0;
  const quantityQtl = quantityTon * 10;
  const computed = quantityQtl * (+form.rate || 0);
  const total = form.amount !== "" ? +form.amount : computed;

  const startLoading = useMutation({
    mutationFn: async () => {
      if (form.dispatch_type === "government_return" && !form.govt_centre_id)
        throw new Error("Select government centre");
      const q = +form.quantity;
      if (!q || q <= 0) throw new Error("Quantity must be positive");

      let customerId: string | null = null;
      let customerPartyId: string | null = null;
      let savedCustomerParty: any = null;
      if (form.dispatch_type === "sale") {
        const trimmedCustomerName = form.customer_name.trim();
        if (!trimmedCustomerName) throw new Error("Enter customer party name");

        const sanitizedCustomerPhone = sanitizePhoneInput(
          form.customer_phone || "",
          (parties ?? []).find((p: any) => p.id === form.party_id)?.phone || "",
        );
        let customerParty = (parties ?? []).find((p: any) => p.id === form.party_id);
        if (!customerParty) {
          customerParty = findPartyByName<any>(parties ?? [], trimmedCustomerName);
        }

        if (
          customerParty &&
          (customerParty.phone || "") !== sanitizedCustomerPhone &&
          (sanitizedCustomerPhone || customerParty.party_category === "customer")
        ) {
          const { error: updatePhoneErr } = await supabaseAny
            .from("parties")
            .update({ phone: sanitizedCustomerPhone || null })
            .eq("id", customerParty.id);
          if (updatePhoneErr) throw updatePhoneErr;
          customerParty = { ...customerParty, phone: sanitizedCustomerPhone || null };
        }

        if (!customerParty) {
          const newParty = await insertOrReuseParty(supabaseAny, {
            name: trimmedCustomerName,
            party_category: "customer",
            phone: sanitizedCustomerPhone || null,
          });
          customerParty = newParty as any;
        }

        customerPartyId = customerParty.id;
        savedCustomerParty = customerParty;
        const { data: existingCustomer, error: customerLookupError } = await supabaseAny
          .from("customers")
          .select("id")
          .eq("name", customerParty.name)
          .limit(1)
          .maybeSingle();
        if (customerLookupError) throw customerLookupError;

        if (existingCustomer) {
          customerId = existingCustomer.id;
        } else {
          const { data: newCustomer, error: createCustomerError } = await supabaseAny
            .from("customers")
            .insert({ name: customerParty.name, outstanding: 0 })
            .select("id")
            .single();
          if (createCustomerError || !newCustomer)
            throw createCustomerError || new Error("Failed to create customer record");
          customerId = newCustomer.id;
        }
      }

      const trimmedTruckOwnerName = form.truck_owner_name.trim();
      const truckOwnerPhone = sanitizePhoneInput(
        form.truck_owner_number || "",
        (parties ?? []).find((p: any) => p.id === form.truck_owner_party_id)?.phone || "",
      );
      const normalizedTruckNumber = normalizeIdValue(form.truck_number || "");
      // The customer saved just above may not be in the cached list yet.
      const knownParties: any[] = [...(parties ?? [])];
      if (
        savedCustomerParty?.id &&
        !knownParties.some((p: any) => p.id === savedCustomerParty.id)
      ) {
        knownParties.push(savedCustomerParty);
      }
      let truckOwnerParty: any = resolveTruckOwner<any>(knownParties, {
        selectedId: form.truck_owner_party_id,
        name: trimmedTruckOwnerName,
        truckNumber: normalizedTruckNumber,
      });

      if ((normalizedTruckNumber || truckOwnerPhone) && !trimmedTruckOwnerName) {
        throw new Error("Enter truck owner name when truck details are provided");
      }

      if (!truckOwnerParty && trimmedTruckOwnerName) {
        truckOwnerParty = await insertOrReuseParty(supabaseAny, {
          name: trimmedTruckOwnerName,
          party_category: "truck_owner",
          phone: truckOwnerPhone || null,
          truck_number: form.truck_number || null,
        });
      } else if (truckOwnerParty) {
        const updatePayload = truckOwnerUpdates(truckOwnerParty, {
          name: trimmedTruckOwnerName,
          phone: truckOwnerPhone,
          truckNumber: form.truck_number || "",
        });
        if (Object.keys(updatePayload).length > 0) {
          const { error: updateTruckOwnerError } = await supabaseAny
            .from("parties")
            .update(updatePayload)
            .eq("id", truckOwnerParty.id);
          if (updateTruckOwnerError) throw updateTruckOwnerError;
        }
      }

      const selectedRiceSiloRows =
        form.product === "rice" &&
        (form.dispatch_type === "sale" || form.dispatch_type === "government_return")
          ? availableRiceSilosForLot
          : [];
      if (
        form.product === "rice" &&
        (form.dispatch_type === "sale" || form.dispatch_type === "government_return")
      ) {
        if (!selectedFinalRiceSiloId) throw new Error("Select where the rice is loaded from");
        if (selectedRiceSiloRows.length === 0)
          throw new Error("No rice is available to sell in the selected place");

        const totalAvailable = selectedRiceSiloRows.reduce(
          (sum: number, item: any) => sum + Number(item.availableQty || 0),
          0,
        );
        if (q > totalAvailable)
          throw new Error(
            `Quantity exceeds what the selected place holds (${ton(totalAvailable)})`,
          );
      }

      const noteParts = [] as string[];
      if (form.notes?.trim()) noteParts.push(form.notes.trim());
      if (form.product === "rice" && selectedFinalRiceSiloId) {
        noteParts.push(`Loaded from: ${selectedRiceSiloName}`);
        if (riceLot) {
          noteParts.push(`Batch: ${riceLot}`);
        }
      }
      if (form.customer_name.trim()) {
        noteParts.push(
          `Customer: ${form.customer_name.trim()}${form.customer_phone ? ` (${form.customer_phone})` : ""}`,
        );
      }
      if (form.truck_owner_name.trim()) {
        noteParts.push(
          `Truck owner: ${form.truck_owner_name.trim()}${form.truck_owner_number ? ` (${form.truck_owner_number})` : ""}`,
        );
      }
      const notes = noteParts.length > 0 ? noteParts.join(" | ") : null;

      const salePayload = {
        sale_date: form.sale_date,
        dispatch_type: form.dispatch_type,
        customer_id: customerId,
        party_id: customerPartyId,
        agency_id: form.dispatch_type === "government_return" ? form.govt_centre_id || null : null,
        product: form.product,
        truck_number: form.truck_number || null,
        quantity_qtl: q,
        rate: form.dispatch_type === "sale" ? +form.rate || 0 : 0,
        total_amount: form.dispatch_type === "sale" ? total : 0,
        notes,
      } as any;

      // Instead of recording the sale immediately, create a pending load
      // that the user can complete from the Dispatches tab. Store enough
      // allocation information so completion can perform the final RPC.
      const pending: any = {
        id: String(Date.now()) + "-" + Math.random().toString(36).slice(2, 8),
        sale_date: form.sale_date,
        dispatch_type: form.dispatch_type,
        customer_name: form.customer_name.trim() || null,
        customer_phone: form.customer_phone || null,
        party_id: customerPartyId || null,
        product: form.product,
        truck_number: form.truck_number || null,
        truck_owner_name: form.truck_owner_name || null,
        truck_owner_number: form.truck_owner_number || null,
        truck_owner_party_id: form.truck_owner_party_id || null,
        quantity_qtl: q,
        rate: form.dispatch_type === "sale" ? +form.rate || 0 : 0,
        total_amount: form.dispatch_type === "sale" ? total : 0,
        notes,
        source_place_id: selectedFinalRiceSiloId || null,
        source_place_name: selectedRiceSiloName || null,
        rice_lot: riceLot || null,
        // The lots this load takes, oldest first, so completion is deterministic
        lots: [],
      };

      if (selectedRiceSiloRows.length > 0) {
        const lots = allocateSaleLots(
          selectedRiceSiloRows.map((row: any) => row.entry),
          q,
        );
        if (!lots)
          throw new Error(
            "Unable to allocate the sale quantity to the rice in the selected place.",
          );
        pending.lots = lots;
      }

      // Add to pending loads in local state (persisted to localStorage)
      setPendingLoads((prev) => [pending, ...prev]);
    },
    onSuccess: () => {
      toast.success(form.dispatch_type === "sale" ? t("Load started") : t("Return load started"));
      qc.invalidateQueries();
      setForm({
        ...form,
        party_id: "",
        customer_name: "",
        customer_phone: "",
        govt_centre_id: "",
        truck_number: "",
        truck_owner_party_id: "",
        truck_owner_name: "",
        truck_owner_number: "",
        quantity: "",
        rate: "",
        amount: "",
        notes: "",
      });
      setRiceLot("");
      setSelectedFinalRiceSiloId("");
    },
    onError: (e: any) => toast.error(t(e.message)),
  });

  const completeLoading = useMutation({
    mutationFn: async (load: any) => {
      const q = Number(load.quantity_qtl || 0);
      if (q <= 0) throw new Error("Invalid load quantity");

      const sourcePlaceId = load.source_place_id || load.final_rice_silo_id || null;
      if (load.product === "rice" && sourcePlaceId) {
        // A load started before rice could be sold from any place names its polishing records.
        const lots = load.lots?.length
          ? load.lots
          : (load.destination_ids ?? []).length > 0
            ? load.destination_ids.map((id: string, index: number) => ({
                quantity: load.destination_qtys[index],
                rice_stage: "finished",
                destination_id: id,
              }))
            : [{ quantity: q, rice_stage: "finished" }];
        const { data: rpcSale, error: rpcError } = await supabaseAny.rpc("record_rice_sale", {
          _sale_date: load.sale_date,
          _dispatch_type: load.dispatch_type,
          _customer_id: null,
          _party_id: load.party_id || null,
          _agency_id:
            load.dispatch_type === "government_return" ? load.govt_centre_id || null : null,
          _quantity_qtl: q,
          _rate: load.rate || 0,
          _total_amount: load.total_amount || 0,
          _truck_number: load.truck_number || null,
          _notes: load.notes || null,
          _source_place_id: sourcePlaceId,
          _lots: lots,
        });

        if (rpcError || !rpcSale) {
          throw rpcError || new Error("Failed to record the rice sale");
        }
      } else {
        const { data: insertedSale, error: salesError } = await supabaseAny
          .from("sales")
          .insert({
            sale_date: load.sale_date,
            dispatch_type: load.dispatch_type,
            customer_id: null,
            party_id: load.party_id || null,
            agency_id:
              load.dispatch_type === "government_return" ? load.govt_centre_id || null : null,
            product: load.product,
            truck_number: load.truck_number || null,
            quantity_qtl: q,
            rate: load.rate || 0,
            total_amount: load.total_amount || 0,
            notes: load.notes || null,
          })
          .select("id")
          .single();
        if (salesError || !insertedSale)
          throw salesError || new Error("Failed to create sale record");
      }
    },
    onSuccess: (_data, load) => {
      toast.success(t("Load completed"));
      // remove from pending loads
      setPendingLoads((prev) =>
        (prev || []).filter((p: any) => String(p.id) !== String((load as any).id)),
      );
      qc.invalidateQueries();
    },
    onError: (e: any) => toast.error(t(e.message)),
  });

  return (
    <div className="max-w-6xl mx-auto">
      <PageHeader
        title={t("Sales & Dispatch")}
        description={t(
          "Complete final rice dispatches from batch inventory and review existing dispatches.",
        )}
      />
      <Tabs
        value={activeTab}
        onValueChange={(value) => setActiveTab(value as "dispatches" | "sales-batches")}
        className="space-y-6"
      >
        <TabsList className="grid grid-cols-2 gap-2">
          <TabsTrigger value="sales-batches">{t("Sales Batches")}</TabsTrigger>
          <TabsTrigger value="dispatches">{t("Dispatches")}</TabsTrigger>
        </TabsList>

        <TabsContent value="sales-batches">
          <div className="grid lg:grid-cols-3 gap-6">
            <Card className="lg:col-span-2 p-6">
              <h3 className="font-semibold mb-4">{t("Complete Final Rice Dispatch")}</h3>
              <form
                onSubmit={(e) => {
                  e.preventDefault();
                  startLoading.mutate();
                }}
                className="grid sm:grid-cols-2 gap-4"
              >
                <div className="space-y-2">
                  <Label>{t("Date")}</Label>
                  <Input
                    type="date"
                    value={form.sale_date}
                    onChange={(e) => setForm({ ...form, sale_date: e.target.value })}
                  />
                </div>
                <div className="space-y-2">
                  <Label>{t("Dispatch Type")}</Label>
                  <Select
                    value={form.dispatch_type}
                    onValueChange={(v: any) =>
                      setForm({
                        ...form,
                        dispatch_type: v,
                        product: "rice",
                        govt_centre_id: v === "sale" ? "" : form.govt_centre_id,
                        party_id: v === "government_return" ? "" : form.party_id,
                      })
                    }
                  >
                    <SelectTrigger>
                      <SelectValue />
                    </SelectTrigger>
                    <SelectContent>
                      <SelectItem value="sale">{t("Sale (Private)")}</SelectItem>
                      <SelectItem value="government_return">{t("Government Return")}</SelectItem>
                    </SelectContent>
                  </Select>
                </div>
                {form.dispatch_type === "sale" ? (
                  <>
                    <div className="space-y-2 sm:col-span-2 relative">
                      <Label>{t("Customer Party")}</Label>
                      <Input
                        value={form.customer_name}
                        onChange={(e) =>
                          setForm({ ...form, customer_name: e.target.value, party_id: "" })
                        }
                        placeholder={t("Type customer name or mobile")}
                      />
                      {customerSuggestions.length > 0 && (
                        <div className="absolute z-20 mt-1 w-full rounded-md border border-border bg-popover p-1 shadow-lg">
                          {customerSuggestions.map((row: any) => (
                            <button
                              key={`customer-${row.id}`}
                              type="button"
                              className="flex w-full items-center justify-between rounded px-2 py-1 text-left text-sm hover:bg-muted"
                              onClick={() =>
                                setForm({
                                  ...form,
                                  customer_name: row.name || "",
                                  customer_phone: row.phone || "",
                                  party_id: row.id,
                                })
                              }
                            >
                              <span>{row.name}</span>
                              <span className="text-xs text-muted-foreground">
                                {row.phone || t("No phone")}
                              </span>
                            </button>
                          ))}
                        </div>
                      )}
                    </div>
                    <div className="space-y-2">
                      <Label>{t("Customer Mobile")}</Label>
                      <Input
                        value={form.customer_phone}
                        onChange={(e) =>
                          setForm({
                            ...form,
                            customer_phone: sanitizePhoneInput(
                              e.target.value,
                              (parties ?? []).find((p: any) => p.id === form.party_id)?.phone || "",
                            ),
                            party_id: "",
                          })
                        }
                        placeholder={t("Enter customer mobile")}
                        maxLength={10}
                      />
                    </div>
                  </>
                ) : (
                  <div className="space-y-2 sm:col-span-2">
                    <Label>{t("Government Centre")}</Label>
                    <Select
                      value={form.govt_centre_id}
                      onValueChange={(v) => setForm({ ...form, govt_centre_id: v })}
                    >
                      <SelectTrigger>
                        <SelectValue placeholder={t("Select government centre")} />
                      </SelectTrigger>
                      <SelectContent>
                        {(agencies ?? [])
                          .filter((a: any) => a.name?.startsWith("Rice - "))
                          .map((a: any) => (
                            <SelectItem key={a.id} value={a.id}>
                              {a.name.replace(/^Rice - /, "")}
                            </SelectItem>
                          ))}
                      </SelectContent>
                    </Select>
                  </div>
                )}
                <div className="space-y-2">
                  <Label>{t("Product")}</Label>
                  <div className="rounded-md border border-input bg-muted/50 px-3 py-2 text-sm">
                    {t("Rice")}
                  </div>
                </div>
                <div className="space-y-2 sm:col-span-2">
                  <Label>{t("Loaded from")}</Label>
                  {finalRiceAvailabilityLoading ? (
                    <div className="rounded-md border border-muted p-3 text-sm text-muted-foreground">
                      {t("Loading rice stock…")}
                    </div>
                  ) : finalRiceSiloOptions.length > 0 ? (
                    <div className="grid grid-cols-1 gap-3">
                      {finalRiceSiloOptions.map(({ place: silo, entries: inventory }: any) => {
                        const processes = Array.from(
                          new Set<string>(
                            inventory.map((entry: any) => entry.processStage).filter(Boolean),
                          ),
                        );
                        const varieties = Array.from(
                          new Set<string>(
                            inventory
                              .map((entry: any) => entry.variety)
                              .filter((v: any) => v && v !== "—"),
                          ),
                        );
                        return (
                          <StorageActivityCard
                            key={silo.id}
                            id={String(silo.id)}
                            name={silo.name}
                            type={t(PLACE_KIND_LABELS[silo.type] || "Silo")}
                            quantity={inventory.reduce(
                              (sum: number, entry: any) => sum + Number(entry.quantity || 0),
                              0,
                            )}
                            capacity={silo.capacity ?? null}
                            processes={processes}
                            varieties={varieties}
                            inventory={inventory}
                            activity={
                              unloadingSiloIds.has(String(silo.id)) ? t("Unloading") : t("Holding")
                            }
                            isSelected={String(silo.id) === String(selectedFinalRiceSiloId)}
                            onClick={() => {
                              setSelectedFinalRiceSiloId(String(silo.id));
                              setRiceLot("");
                            }}
                            viewMode="graphics"
                            siloGraphicType={silo.type || "rice_silo"}
                            graphicHeight="h-[140px]"
                            graphicWidth="w-[120px]"
                            loading_qty_qtl={silo.loading_qty_qtl}
                            drying_qty={silo.drying_qty}
                            drying_status={silo.drying_status}
                            unloading_qty={silo.unloading_qty}
                            loading_started_at={silo.loading_started_at}
                            loaded_at={silo.loaded_at}
                            drying_started_at={silo.drying_started_at}
                            drying_completed_at={silo.drying_completed_at}
                          />
                        );
                      })}
                    </div>
                  ) : (
                    <div className="rounded-md border border-muted p-3 text-sm text-muted-foreground">
                      {t("Nothing in stock to sell in the places chosen in Settings")}
                    </div>
                  )}
                  <div className="text-xs text-muted-foreground">
                    {t(
                      "Every place holding rice that can be sold is listed. The load takes the oldest rice in the chosen place first.",
                    )}
                  </div>
                </div>
                {selectedFinalRiceSiloId ? (
                  <div className="space-y-2 sm:col-span-2">
                    <Label>{t("Batch / Lot Filter")}</Label>
                    <Select
                      value={riceLot || "all"}
                      onValueChange={(v: any) => setRiceLot(v === "all" ? "" : v)}
                    >
                      <SelectTrigger>
                        <SelectValue placeholder={t("All batches")} />
                      </SelectTrigger>
                      <SelectContent>
                        <SelectItem value="all">{t("All batches")}</SelectItem>
                        {riceLotOptions.map((lot) => (
                          <SelectItem key={lot} value={lot}>
                            {lot}
                          </SelectItem>
                        ))}
                      </SelectContent>
                    </Select>
                  </div>
                ) : null}
                {selectedFinalRiceSiloId ? (
                  <div className="space-y-2 sm:col-span-2">
                    <Label>
                      {t("Rice available in")} {selectedRiceSiloName}
                    </Label>
                    {availableRiceSilosForLot.length > 0 ? (
                      <div className="space-y-2">
                        {availableRiceSilosForLot.map((row: any) => (
                          <div key={row.id} className="rounded-md border p-3">
                            <div className="flex items-center justify-between gap-3">
                              <div className="min-w-0">
                                <div className="font-medium text-sm">
                                  {row.batchNumber}
                                  {row.unpolished ? (
                                    <span className="ml-2 rounded-full border border-border px-2 py-0.5 text-xs font-normal text-muted-foreground">
                                      {t("Unpolished")}
                                    </span>
                                  ) : null}
                                </div>
                                <div className="text-xs text-muted-foreground">
                                  {ton(row.availableQty)} {t("available")}
                                </div>
                              </div>
                              <div className="text-xs text-muted-foreground">
                                {row.completedAt ? fmtDate(row.completedAt) : "—"}
                              </div>
                            </div>
                          </div>
                        ))}
                      </div>
                    ) : (
                      <div className="rounded-md border border-muted p-3 text-sm text-muted-foreground">
                        {t("No rice available to sell in this place.")}
                      </div>
                    )}
                  </div>
                ) : null}
                <div className="space-y-2 sm:col-span-2 relative">
                  <Label>{t("Truck Number")}</Label>
                  <Input
                    value={form.truck_number}
                    onChange={(e) =>
                      setForm({ ...form, truck_number: e.target.value, truck_owner_party_id: "" })
                    }
                    placeholder={t("MH-12-AB-1234")}
                  />
                  {truckNumberSuggestions.length > 0 && (
                    <div className="absolute z-20 mt-1 w-full rounded-md border border-border bg-popover p-1 shadow-lg">
                      {truckNumberSuggestions.map((row: any) => (
                        <button
                          key={`truck-${row.id}`}
                          type="button"
                          className="flex w-full items-center justify-between rounded px-2 py-1 text-left text-sm hover:bg-muted"
                          onClick={() =>
                            setForm({
                              ...form,
                              truck_number: row.truck_number || "",
                              truck_owner_name: row.name || "",
                              truck_owner_number: row.phone || "",
                              truck_owner_party_id: row.id,
                            })
                          }
                        >
                          <span>{row.truck_number}</span>
                          <span className="text-xs text-muted-foreground">{row.name}</span>
                        </button>
                      ))}
                    </div>
                  )}
                </div>
                <div className="space-y-2 sm:col-span-2 relative">
                  <Label>{t("Truck Owner")}</Label>
                  <Input
                    value={form.truck_owner_name}
                    onChange={(e) =>
                      setForm({
                        ...form,
                        truck_owner_name: e.target.value,
                        truck_owner_party_id: "",
                      })
                    }
                    placeholder={t("Enter truck owner")}
                  />
                  {truckOwnerSuggestions.length > 0 && (
                    <div className="absolute z-20 mt-1 w-full rounded-md border border-border bg-popover p-1 shadow-lg">
                      {truckOwnerSuggestions.map((row: any) => (
                        <button
                          key={`truck-owner-${row.id}`}
                          type="button"
                          className="flex w-full items-center justify-between rounded px-2 py-1 text-left text-sm hover:bg-muted"
                          onClick={() =>
                            setForm({
                              ...form,
                              truck_owner_name: row.name || "",
                              truck_owner_number: row.phone || "",
                              truck_owner_party_id: row.id,
                              truck_number: row.truck_number || form.truck_number,
                            })
                          }
                        >
                          <span>{row.name}</span>
                          <span className="text-xs text-muted-foreground">
                            {row.truck_number || t("No truck")}
                          </span>
                        </button>
                      ))}
                    </div>
                  )}
                </div>
                <div className="space-y-2">
                  <Label>{t("Truck Owner Number")}</Label>
                  <Input
                    value={form.truck_owner_number}
                    onChange={(e) =>
                      setForm({
                        ...form,
                        truck_owner_number: sanitizePhoneInput(
                          e.target.value,
                          (parties ?? []).find((p: any) => p.id === form.truck_owner_party_id)
                            ?.phone || "",
                        ),
                      })
                    }
                    placeholder={t("Enter truck owner mobile")}
                    maxLength={10}
                  />
                </div>
                <div className="space-y-2 sm:col-span-2">
                  <Label>{t("Quantity (ton)")}</Label>
                  <Input
                    type="number"
                    step="0.001"
                    value={form.quantity}
                    onChange={(e) => setForm({ ...form, quantity: e.target.value })}
                    required
                  />
                </div>
                {form.dispatch_type === "sale" && canEditAmount && (
                  <>
                    <div className="space-y-2">
                      <Label>{t("Rate (₹/qtl)")}</Label>
                      <Input
                        type="number"
                        step="0.01"
                        value={form.rate}
                        onChange={(e) => setForm({ ...form, rate: e.target.value })}
                      />
                    </div>
                    <div className="text-xs text-muted-foreground">
                      {t(
                        "Assumes rate is per quintal; quantity is entered in tons and amount is auto-calculated from quantity × 10 × rate when left blank.",
                      )}
                    </div>
                    <div className="space-y-2">
                      <Label>
                        Amount{" "}
                        {form.amount === "" && (
                          <span className="text-xs text-muted-foreground">
                            (auto {inr(computed)})
                          </span>
                        )}
                      </Label>
                      <Input
                        type="number"
                        step="0.01"
                        value={form.amount}
                        onChange={(e) => setForm({ ...form, amount: e.target.value })}
                        placeholder={computed ? fmtAmount(computed, 2) : ""}
                      />
                    </div>
                  </>
                )}
                <div className="space-y-2 sm:col-span-2">
                  <Label>{t("Notes")}</Label>
                  <Textarea
                    value={form.notes}
                    onChange={(e) => setForm({ ...form, notes: e.target.value })}
                  />
                </div>
                <div className="sm:col-span-2">
                  <Button
                    type="submit"
                    size="lg"
                    className="w-full"
                    disabled={startLoading.isPending}
                  >
                    {startLoading.isPending
                      ? t("Starting...")
                      : form.dispatch_type === "sale"
                        ? t("Start Loading")
                        : t("Start Return Loading")}
                  </Button>
                </div>
              </form>
            </Card>
          </div>
        </TabsContent>

        <TabsContent value="dispatches">
          <Card className="p-5 h-fit">
            <div className="mb-4 flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
              <h3 className="font-semibold">{t("Pending Loads")}</h3>
              {pendingLoads.length > 0 ? (
                <div className="text-sm text-muted-foreground">
                  {pendingLoads.length} load{pendingLoads.length === 1 ? "" : "s"} pending
                  completion
                </div>
              ) : null}
            </div>
            {pendingLoads.length > 0 ? (
              <div className="space-y-4">
                {pendingLoads.map((load: any) => (
                  <div key={load.id} className="rounded-xl border border-border bg-background p-4">
                    <div className="flex flex-col gap-2 sm:flex-row sm:items-start sm:justify-between">
                      <div className="min-w-0">
                        <div className="font-medium text-sm text-foreground truncate">
                          {load.customer_name ||
                            (load.dispatch_type === "government_return"
                              ? t("Government Return")
                              : t("Unnamed Customer"))}
                        </div>
                        <div className="text-xs text-muted-foreground">
                          {fmtDate(load.sale_date)} · {PRODUCT_LABELS[load.product]}
                        </div>
                      </div>
                      <div className="text-right text-sm text-foreground">
                        <div>{ton(load.quantity_qtl)}</div>
                        {load.truck_number ? (
                          <div className="text-xs text-muted-foreground">{load.truck_number}</div>
                        ) : null}
                      </div>
                    </div>
                    <div className="mt-3 flex flex-wrap gap-2 text-xs text-muted-foreground">
                      {load.source_place_name || load.final_rice_silo_name ? (
                        <div className="rounded-full border border-muted px-2 py-1">
                          {t("Loaded from")}: {load.source_place_name || load.final_rice_silo_name}
                        </div>
                      ) : null}
                      {load.rice_lot ? (
                        <div className="rounded-full border border-muted px-2 py-1">
                          Batch: {load.rice_lot}
                        </div>
                      ) : null}
                      {load.truck_owner_name ? (
                        <div className="rounded-full border border-muted px-2 py-1">
                          Owner: {load.truck_owner_name}
                          {load.truck_owner_number ? ` • ${load.truck_owner_number}` : ""}
                        </div>
                      ) : null}
                    </div>
                    <div className="mt-4 flex flex-wrap gap-2">
                      <Button
                        onClick={() => completeLoading.mutate(load)}
                        disabled={completeLoading.isPending}
                      >
                        {completeLoading.isPending ? t("Completing...") : t("Complete Loading")}
                      </Button>
                    </div>
                  </div>
                ))}
              </div>
            ) : (
              <div className="rounded-md border border-muted p-5 text-sm text-muted-foreground">
                {t("No loads started yet. Start loading from the Sales Batches tab.")}
              </div>
            )}
          </Card>
        </TabsContent>
      </Tabs>
    </div>
  );
}
