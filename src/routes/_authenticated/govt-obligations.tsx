import { failIfNotLoaded, loadedRows } from "@/lib/loaded-rows";
import { createFileRoute } from "@tanstack/react-router";
import { useEffect, useState } from "react";
import { useQuery, useQueryClient, useMutation } from "@tanstack/react-query";
import { supabase } from "@/lib/db";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import { Tabs, TabsList, TabsTrigger, TabsContent } from "@/components/ui/tabs";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { Input } from "@/components/ui/input";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogTrigger,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogFooter,
} from "@/components/ui/dialog";
import { ton, fmtDate } from "@/lib/format";
import { toast } from "sonner";
import { filterBySearch, sortByKey, SortDirection, paginate } from "@/lib/table-utils";
import { TableSortHeader } from "@/components/table-sort-header";
import { PartyDetailsPanel } from "@/components/party-details";
import { PaginationControls } from "@/components/pagination-controls";
import { useLanguage } from "@/lib/language";

export const Route = createFileRoute("/_authenticated/govt-obligations")({ component: Page });

function Page() {
  const { t } = useLanguage();
  const qc = useQueryClient() as any;
  const [newPaddyCentre, setNewPaddyCentre] = useState("");
  const [newRiceCentre, setNewRiceCentre] = useState("");

  const [activeTab, setActiveTab] = useState<"received" | "sent" | "parties">("received");

  // Paddy received search and sort
  const [paddySearch, setPaddySearch] = useState("");
  const [paddySortKey, setPaddySortKey] = useState<string | null>(null);
  const [paddySortDirection, setPaddySortDirection] = useState<SortDirection>(null);
  const [paddyCurrentPage, setPaddyCurrentPage] = useState(1);

  // Rice sent search and sort
  const [riceSearch, setRiceSearch] = useState("");
  const [riceSortKey, setRiceSortKey] = useState<string | null>(null);
  const [riceSortDirection, setRiceSortDirection] = useState<SortDirection>(null);
  const [riceCurrentPage, setRiceCurrentPage] = useState(1);

  const createCentre = useMutation({
    mutationFn: async ({ name, prefix }: { name: string; prefix: string }) => {
      const { error } = await supabase
        .from("govt_agencies")
        .insert({ name: `${prefix} - ${name}` });
      if (error) throw error;
    },
    onSuccess: () => {
      qc.invalidateQueries(["govt-agencies"]);
      qc.invalidateQueries(["govt-paddy-received"]);
      qc.invalidateQueries(["govt-rice-sent"]);
    },
    onError: (e: any) => {
      toast.error(t(e?.message || "Failed to create centre"));
    },
  });

  const { data: paddyReceived } = useQuery({
    queryKey: ["govt-paddy-received"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("paddy_intakes")
        .select(
          "id, intake_date, net_quantity_qtl, truck_number, remarks, paddy_batches(owner_type, govt_agency_id, govt_agencies(name))",
        )
        .order("created_at", { ascending: false });
      failIfNotLoaded(error, "govt-obligations");
      return (data ?? []).filter((item: any) => item.paddy_batches?.owner_type === "government");
    },
  });

  const { data: paddyTotals } = useQuery({
    queryKey: ["govt-paddy-totals"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("paddy_intakes")
        .select("net_quantity_qtl, paddy_batches(owner_type)");
      failIfNotLoaded(error, "govt-obligations");
      const sum = (data ?? []).reduce((s: number, r: any) => {
        if (r.paddy_batches?.owner_type === "government") return s + (+r.net_quantity_qtl || 0);
        return s;
      }, 0);
      return { paddy_received_qtl: sum };
    },
  });

  const { data: riceTotals } = useQuery({
    queryKey: ["govt-rice-totals"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("sales")
        .select("quantity_qtl")
        .eq("dispatch_type", "government_return");
      failIfNotLoaded(error, "govt-obligations");
      const sum = (data ?? []).reduce((s: number, r: any) => s + (+r.quantity_qtl || 0), 0);
      return { rice_returned_qtl: sum };
    },
  });

  const { data: riceSent } = useQuery({
    queryKey: ["govt-rice-sent"],
    queryFn: async () =>
      loadedRows(
        await supabase
          .from("sales")
          .select(
            "id, sale_date, quantity_qtl, truck_number, notes, total_amount, source_place_name, govt_agencies(name)",
          )
          .eq("dispatch_type", "government_return")
          .order("created_at", { ascending: false }),
        "govt-obligations",
      ),
  });

  // Paddy received filtering, sorting and pagination
  const filteredPaddy = filterBySearch(paddyReceived ?? [], {
    query: paddySearch,
    fields: ["paddy_batches.govt_agencies.name", "truck_number", "remarks", "intake_date"],
  });
  const sortedPaddy = sortByKey(filteredPaddy, {
    key: paddySortKey,
    direction: paddySortDirection,
  });
  const pageSize = 10;
  const {
    items: pagePaddy,
    total: totalPaddy,
    totalPages: totalPaddyPages,
  } = paginate(sortedPaddy, paddyCurrentPage, pageSize);

  const handlePaddySort = (newKey: string) => {
    if (paddySortKey === newKey) {
      if (paddySortDirection === "asc") {
        setPaddySortDirection("desc");
      } else if (paddySortDirection === "desc") {
        setPaddySortDirection(null);
        setPaddySortKey(null);
      }
    } else {
      setPaddySortKey(newKey);
      setPaddySortDirection("asc");
    }
    setPaddyCurrentPage(1);
  };

  // Rice sent filtering, sorting and pagination
  const filteredRice = filterBySearch(riceSent ?? [], {
    query: riceSearch,
    fields: ["govt_agencies.name", "truck_number", "sale_date"],
  });
  const sortedRice = sortByKey(filteredRice, { key: riceSortKey, direction: riceSortDirection });
  const {
    items: pageRice,
    total: totalRice,
    totalPages: totalRicePages,
  } = paginate(sortedRice, riceCurrentPage, pageSize);

  const handleRiceSort = (newKey: string) => {
    if (riceSortKey === newKey) {
      if (riceSortDirection === "asc") {
        setRiceSortDirection("desc");
      } else if (riceSortDirection === "desc") {
        setRiceSortDirection(null);
        setRiceSortKey(null);
      }
    } else {
      setRiceSortKey(newKey);
      setRiceSortDirection("asc");
    }
    setRiceCurrentPage(1);
  };

  return (
    <div className="max-w-7xl mx-auto">
      <PageHeader
        title={t("Government Reporting")}
        description={t("Track paddy received and rice returned for government centres.")}
      />
      <div className="grid grid-cols-1 sm:grid-cols-3 gap-3 mb-3">
        <Card className="p-3 text-center">
          <div className="text-xs text-muted-foreground">{t("Paddy Received")}</div>
          <div className="text-lg font-mono font-semibold">
            {ton(paddyTotals?.paddy_received_qtl || 0)}
          </div>
        </Card>
        <Card className="p-3 text-center">
          <div className="text-xs text-muted-foreground">{t("Rice Due (67%)")}</div>
          <div className="text-lg font-mono font-semibold">
            {ton((paddyTotals?.paddy_received_qtl || 0) * 0.67)}
          </div>
        </Card>
        <Card className="p-3 text-center">
          <div className="text-xs text-muted-foreground">{t("Rice Returned")}</div>
          <div className="text-lg font-mono font-semibold">
            {ton(riceTotals?.rice_returned_qtl || 0)}
          </div>
        </Card>
      </div>

      <Card className="p-3">
        <Tabs defaultValue="received" className="space-y-4">
          <TabsList>
            <TabsTrigger value="received">{t("Paddy Received")}</TabsTrigger>
            <TabsTrigger value="sent">{t("Rice Sent")}</TabsTrigger>
            <TabsTrigger value="parties">{t("Party Details")}</TabsTrigger>
          </TabsList>

          <TabsContent value="received" className="space-y-4">
            <div className="flex items-center justify-end mb-2">
              <Dialog>
                <DialogTrigger asChild>
                  <Button size="sm">{t("Add Paddy Centre")}</Button>
                </DialogTrigger>
                <DialogContent>
                  <DialogHeader>
                    <DialogTitle>{t("Add Paddy Centre")}</DialogTitle>
                  </DialogHeader>
                  <div className="grid gap-2">
                    <Input
                      placeholder={t("Paddy centre name")}
                      value={newPaddyCentre}
                      onChange={(e) => setNewPaddyCentre(e.target.value)}
                    />
                    <DialogFooter>
                      <Button
                        disabled={createCentre.isPending}
                        onClick={async () => {
                          if (!newPaddyCentre.trim()) return;
                          try {
                            await createCentre.mutateAsync({
                              name: newPaddyCentre.trim(),
                              prefix: "Paddy",
                            });
                            setNewPaddyCentre("");
                            toast.success(t("Paddy centre added"));
                          } catch (e: any) {
                            /* onError */
                          }
                        }}
                      >
                        {t("Create")}
                      </Button>
                    </DialogFooter>
                  </div>
                </DialogContent>
              </Dialog>
            </div>
            <Input
              placeholder={t("Search centre / truck / date / remarks")}
              value={paddySearch}
              onChange={(e) => {
                setPaddySearch(e.target.value);
                setPaddyCurrentPage(1);
              }}
              className="mb-3"
            />
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>
                    <TableSortHeader
                      label={t("Government Centre")}
                      sortKey="paddy_batches.govt_agencies.name"
                      currentSort={{ key: paddySortKey, direction: paddySortDirection }}
                      onSort={handlePaddySort}
                    />
                  </TableHead>
                  <TableHead className="text-right">
                    <TableSortHeader
                      label={t("Paddy Received")}
                      sortKey="net_quantity_qtl"
                      currentSort={{ key: paddySortKey, direction: paddySortDirection }}
                      onSort={handlePaddySort}
                    />
                  </TableHead>
                  <TableHead>
                    <TableSortHeader
                      label={t("Truck")}
                      sortKey="truck_number"
                      currentSort={{ key: paddySortKey, direction: paddySortDirection }}
                      onSort={handlePaddySort}
                    />
                  </TableHead>
                  <TableHead>
                    <TableSortHeader
                      label={t("Date")}
                      sortKey="intake_date"
                      currentSort={{ key: paddySortKey, direction: paddySortDirection }}
                      onSort={handlePaddySort}
                    />
                  </TableHead>
                  <TableHead>{t("Remarks")}</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {(pagePaddy ?? []).map((row: any) => (
                  <TableRow key={row.id}>
                    <TableCell className="font-medium">
                      {row.paddy_batches?.govt_agencies?.name || "—"}
                    </TableCell>
                    <TableCell className="text-right font-mono tabular-nums">
                      {ton(row.net_quantity_qtl)}
                    </TableCell>
                    <TableCell>{row.truck_number || "—"}</TableCell>
                    <TableCell className="text-sm text-muted-foreground">
                      {fmtDate(row.intake_date)}
                    </TableCell>
                    <TableCell>{row.remarks || "—"}</TableCell>
                  </TableRow>
                ))}
                {(!pagePaddy || pagePaddy.length === 0) && (
                  <TableRow>
                    <TableCell colSpan={5} className="text-center text-muted-foreground py-8">
                      {t("No government paddy received records found.")}
                    </TableCell>
                  </TableRow>
                )}
              </TableBody>
            </Table>
            {totalPaddyPages > 1 && (
              <PaginationControls
                currentPage={paddyCurrentPage}
                totalPages={totalPaddyPages}
                total={totalPaddy}
                itemsPerPage={pageSize}
                onPageChange={setPaddyCurrentPage}
              />
            )}
          </TabsContent>
          <TabsContent value="parties" className="space-y-4">
            <PartyDetailsPanel />
          </TabsContent>
          <TabsContent value="sent" className="space-y-4">
            <div className="flex items-center justify-end mb-2">
              <Dialog>
                <DialogTrigger asChild>
                  <Button size="sm">{t("Add Rice Centre")}</Button>
                </DialogTrigger>
                <DialogContent>
                  <DialogHeader>
                    <DialogTitle>{t("Add Rice Centre")}</DialogTitle>
                  </DialogHeader>
                  <div className="grid gap-2">
                    <Input
                      placeholder={t("Rice centre name")}
                      value={newRiceCentre}
                      onChange={(e) => setNewRiceCentre(e.target.value)}
                    />
                    <DialogFooter>
                      <Button
                        disabled={createCentre.isPending}
                        onClick={async () => {
                          if (!newRiceCentre.trim()) return;
                          try {
                            await createCentre.mutateAsync({
                              name: newRiceCentre.trim(),
                              prefix: "Rice",
                            });
                            setNewRiceCentre("");
                            toast.success(t("Rice centre added"));
                          } catch (e: any) {
                            /* onError */
                          }
                        }}
                      >
                        {t("Create")}
                      </Button>
                    </DialogFooter>
                  </div>
                </DialogContent>
              </Dialog>
            </div>
            <Input
              placeholder={t("Search centre / truck / date")}
              value={riceSearch}
              onChange={(e) => {
                setRiceSearch(e.target.value);
                setRiceCurrentPage(1);
              }}
              className="mb-3"
            />
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>
                    <TableSortHeader
                      label={t("Government Centre")}
                      sortKey="govt_agencies.name"
                      currentSort={{ key: riceSortKey, direction: riceSortDirection }}
                      onSort={handleRiceSort}
                    />
                  </TableHead>
                  <TableHead className="text-right">
                    <TableSortHeader
                      label={t("Rice Sent")}
                      sortKey="quantity_qtl"
                      currentSort={{ key: riceSortKey, direction: riceSortDirection }}
                      onSort={handleRiceSort}
                    />
                  </TableHead>
                  <TableHead>
                    <TableSortHeader
                      label={t("Truck")}
                      sortKey="truck_number"
                      currentSort={{ key: riceSortKey, direction: riceSortDirection }}
                      onSort={handleRiceSort}
                    />
                  </TableHead>
                  <TableHead>
                    <TableSortHeader
                      label={t("Date")}
                      sortKey="sale_date"
                      currentSort={{ key: riceSortKey, direction: riceSortDirection }}
                      onSort={handleRiceSort}
                    />
                  </TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {(pageRice ?? []).map((row: any) => (
                  <TableRow key={row.id}>
                    <TableCell className="font-medium">{row.govt_agencies?.name || "—"}</TableCell>
                    <TableCell className="text-right font-mono tabular-nums">
                      {ton(row.quantity_qtl)}
                    </TableCell>
                    <TableCell>
                      {row.truck_number || "—"}
                      {row.source_place_name ? (
                        <span className="block text-xs text-muted-foreground">
                          {t("Loaded from")}: {row.source_place_name}
                        </span>
                      ) : null}
                    </TableCell>
                    <TableCell className="text-sm text-muted-foreground">
                      {fmtDate(row.sale_date)}
                    </TableCell>
                  </TableRow>
                ))}
                {(!pageRice || pageRice.length === 0) && (
                  <TableRow>
                    <TableCell colSpan={4} className="text-center text-muted-foreground py-8">
                      {t("No government rice sent records found.")}
                    </TableCell>
                  </TableRow>
                )}
              </TableBody>
            </Table>
            {totalRicePages > 1 && (
              <PaginationControls
                currentPage={riceCurrentPage}
                totalPages={totalRicePages}
                total={totalRice}
                itemsPerPage={pageSize}
                onPageChange={setRiceCurrentPage}
              />
            )}
          </TabsContent>
        </Tabs>
      </Card>
    </div>
  );
}
