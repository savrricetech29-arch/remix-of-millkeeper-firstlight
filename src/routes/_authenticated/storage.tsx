import { loadedRows } from "@/lib/loaded-rows";
import { createFileRoute } from "@tanstack/react-router";
import { useMemo, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/lib/db";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Button } from "@/components/ui/button";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { toast } from "sonner";
import { Trash2, Edit2, X, Check } from "lucide-react";
import { fmtDateTime } from "@/lib/format";
import { useLanguage } from "@/lib/language";

export const Route = createFileRoute("/_authenticated/storage")({
  head: () => ({ meta: [{ title: "Storage — Rice Mill Ops" }] }),
  component: Storage,
});

function Storage() {
  const { t } = useLanguage();
  const qc = useQueryClient();
  const [type, setType] = useState("godown");
  const [name, setName] = useState("");
  const [capacity, setCapacity] = useState("");
  const [editingId, setEditingId] = useState<string | null>(null);
  const [editValues, setEditValues] = useState({ name: "", capacity: "" });

  const { data: storagePlaces } = useQuery({
    queryKey: ["storage-places"],
    queryFn: async () =>
      loadedRows(
        await supabase
          .from("storage_places")
          .select("id, type, name, quantity, capacity, created_at")
          .order("created_at", { ascending: false }),
        "storage",
      ),
  });

  const formatStorageType = (value: string) => {
    switch (value) {
      case "godown":
        return t("Godown");
      case "godown_silos":
        return t("Godown Silos");
      case "dryer":
        return t("Dryer");
      case "paddy_silo":
        return t("Paddy Silo");
      case "mill_paddy_silo":
        return t("Mill Paddy Silo");
      case "batti":
        return t("Batti");
      case "rice_silo":
        return t("Rice Silo");
      case "final_rice_silo":
        return t("Final Rice Silo");
      case "polisher":
        return t("Polisher");
      case "cooker":
        return t("Cooker");
      case "boiler":
        return t("Boiler");
      default:
        return value.replace(/_/g, " ");
    }
  };

  const getStorageStatus = (quantity: number | null, capacity: number | null) => {
    if (capacity == null) return t("Capacity unknown");
    if (capacity === 0) return t("No capacity set");
    if ((quantity ?? 0) <= 0) return t("Empty");
    if (quantity !== null && quantity >= capacity) return t("Full");
    return t("Available");
  };

  const sortedStoragePlaces = useMemo(() => {
    return (storagePlaces ?? []).slice().sort((a: any, b: any) => {
      const aLabel = formatStorageType(a.type).toLowerCase();
      const bLabel = formatStorageType(b.type).toLowerCase();
      if (aLabel < bLabel) return -1;
      if (aLabel > bLabel) return 1;
      return 0;
    });
  }, [storagePlaces]);

  const createStorage = useMutation({
    mutationFn: async (payload: any) => {
      const insertPayload: any = { type: payload?.type ?? type, name };
      if (capacity) {
        insertPayload.capacity = parseFloat(capacity);
      }
      const { error } = await supabase.from("storage_places").insert(insertPayload);
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success(t("Storage place created"));
      qc.invalidateQueries({ queryKey: ["storage-places"] });
      setName("");
      setType("godown");
      setCapacity("");
    },
    onError: (e: any) => toast.error(t(e.message)),
  });

  const deleteStorage = useMutation({
    mutationFn: async (id: string) => {
      const { data: runData, error: runError } = await supabase
        .from("production_runs")
        .select("id")
        .eq("paddy_silo_id", id)
        .limit(1);
      if (runError) throw runError;
      if (runData?.length) {
        throw new Error(
          t(
            "Cannot delete this storage place because it is referenced by existing production runs.",
          ),
        );
      }

      const { error } = await supabase.from("storage_places").delete().eq("id", id);
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success(t("Storage place deleted"));
      qc.invalidateQueries({ queryKey: ["storage-places"] });
    },
    onError: (e: any) => toast.error(t(e.message)),
  });

  const updateStorage = useMutation({
    mutationFn: async ({ id, values }: { id: string; values: any }) => {
      const updatePayload: any = { name: values.name };
      if (values.capacity !== undefined && values.capacity !== "") {
        updatePayload.capacity = parseFloat(values.capacity);
      } else {
        updatePayload.capacity = null;
      }
      const { error } = await supabase.from("storage_places").update(updatePayload).eq("id", id);
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success(t("Storage place updated"));
      qc.invalidateQueries({ queryKey: ["storage-places"] });
      setEditingId(null);
    },
    onError: (e: any) => toast.error(t(e.message)),
  });

  const startEdit = (s: any) => {
    setEditingId(s.id);
    setEditValues({ name: s.name, capacity: s.capacity?.toString() || "" });
  };

  return (
    <div className="max-w-7xl mx-auto">
      <PageHeader
        title={t("Storage")}
        description={t(
          "Manage storage places across the plant (godowns, silos, batti, polishers).",
        )}
      />

      <Card className="p-6 mb-6">
        <h2 className="font-semibold text-lg mb-4">{t("Create Storage Place")}</h2>
        <form
          onSubmit={(e) => {
            e.preventDefault();
            createStorage.mutate({});
          }}
          className="space-y-4"
        >
          <div className="grid grid-cols-1 sm:grid-cols-4 gap-3">
            <div>
              <Label>{t("Type")}</Label>
              <select
                value={type}
                onChange={(e) => setType(e.target.value)}
                className="mt-1 block w-full rounded-md border p-2 text-sm"
              >
                <option value="godown">{t("Godown")}</option>
                <option value="godown_silos">{t("Godown Silos")}</option>
                <option value="dryer">{t("Dryer")}</option>
                <option value="paddy_silo">{t("Paddy Silo")}</option>
                <option value="mill_paddy_silo">{t("Mill Paddy Silo")}</option>
                <option value="batti">{t("Batti")}</option>
                <option value="rice_silo">{t("Rice Silo")}</option>
                <option value="final_rice_silo">{t("Final Rice Silo")}</option>
                <option value="polisher">{t("Polisher")}</option>
                <option value="cooker">{t("Cooker")}</option>
                <option value="boiler">{t("Boiler")}</option>
              </select>
            </div>
            <div>
              <Label>{t("Name")}</Label>
              <Input
                value={name}
                onChange={(e) => setName(e.target.value)}
                placeholder={t("e.g. North Godown")}
                className="mt-1"
                required
              />
            </div>
            <div className="sm:col-span-2">
              <Label>{t("Capacity (ton)")}</Label>
              <Input
                value={capacity}
                onChange={(e) => setCapacity(e.target.value)}
                placeholder={t("e.g. 2500")}
                type="number"
                step="0.001"
                className="mt-1"
              />
            </div>
          </div>

          <div className="grid gap-3 sm:grid-cols-1">
            <Button type="submit" size="lg" className="w-full" disabled={createStorage.isPending}>
              {createStorage.isPending ? t("Creating...") : t("Create Storage Place")}
            </Button>
          </div>
        </form>
      </Card>

      <Card className="p-6">
        <h2 className="font-semibold text-lg mb-4">{t("Existing Storage")}</h2>
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>{t("Type")}</TableHead>
              <TableHead>{t("Name")}</TableHead>
              <TableHead>{t("Status")}</TableHead>
              <TableHead>{t("Capacity")}</TableHead>
              <TableHead className="text-right">{t("Created")}</TableHead>
              <TableHead className="text-right">{t("Actions")}</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {(sortedStoragePlaces ?? []).map((s: any) => (
              <TableRow key={s.id}>
                {editingId === s.id ? (
                  <>
                    <TableCell className="font-mono text-sm">{s.type}</TableCell>
                    <TableCell>
                      <Input
                        value={editValues.name}
                        onChange={(e) => setEditValues({ ...editValues, name: e.target.value })}
                        className="h-8"
                      />
                    </TableCell>
                    <TableCell>
                      <Input
                        value={editValues.capacity}
                        onChange={(e) => setEditValues({ ...editValues, capacity: e.target.value })}
                        type="number"
                        step="0.001"
                        placeholder={t("ton")}
                        className="h-8"
                      />
                    </TableCell>
                    <TableCell></TableCell>
                    <TableCell className="text-right space-x-2">
                      <button
                        aria-label={t("Save changes")}
                        onClick={() => updateStorage.mutate({ id: s.id, values: editValues })}
                        className="text-green-600 hover:text-green-800 inline-flex items-center"
                      >
                        <Check size={16} />
                      </button>
                      <button
                        aria-label={t("Cancel editing")}
                        onClick={() => setEditingId(null)}
                        className="text-gray-600 hover:text-gray-800 inline-flex items-center"
                      >
                        <X size={16} />
                      </button>
                    </TableCell>
                  </>
                ) : (
                  <>
                    <TableCell className="font-mono text-sm">{formatStorageType(s.type)}</TableCell>
                    <TableCell className="text-sm">{s.name}</TableCell>
                    <TableCell className="text-sm">
                      {getStorageStatus(s.quantity, s.capacity)}
                    </TableCell>
                    <TableCell className="text-sm">
                      {s.capacity != null ? t("{value} ton", { value: s.capacity }) : "-"}
                    </TableCell>
                    <TableCell className="text-right text-sm">
                      {s.created_at ? fmtDateTime(s.created_at) : "-"}
                    </TableCell>
                    <TableCell className="text-right space-x-2">
                      <button
                        aria-label={t("Edit storage place")}
                        onClick={() => startEdit(s)}
                        className="text-blue-600 hover:text-blue-800 inline-flex items-center"
                      >
                        <Edit2 size={16} />
                      </button>
                      <button
                        aria-label={t("Delete storage place")}
                        onClick={() => deleteStorage.mutate(s.id)}
                        className="text-red-600 hover:text-red-800 inline-flex items-center"
                      >
                        <Trash2 size={16} />
                      </button>
                    </TableCell>
                  </>
                )}
              </TableRow>
            ))}
          </TableBody>
        </Table>
      </Card>
    </div>
  );
}
