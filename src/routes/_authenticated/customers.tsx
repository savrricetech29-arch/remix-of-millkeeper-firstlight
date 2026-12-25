import { loadedRows } from "@/lib/loaded-rows";
import { createFileRoute } from "@tanstack/react-router";
import { useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/lib/db";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { inr } from "@/lib/format";
import { filterBySearch, sortByKey, SortDirection, paginate } from "@/lib/table-utils";
import { TableSortHeader } from "@/components/table-sort-header";
import { PaginationControls } from "@/components/pagination-controls";
import { useLanguage } from "@/lib/language";

export const Route = createFileRoute("/_authenticated/customers")({ component: Page });

function Page() {
  const { t } = useLanguage();
  const [search, setSearch] = useState("");
  const [sortKey, setSortKey] = useState<string | null>(null);
  const [sortDirection, setSortDirection] = useState<SortDirection>(null);
  const [currentPage, setCurrentPage] = useState(1);

  const { data } = useQuery({
    queryKey: ["customers"],
    queryFn: async () =>
      loadedRows(await supabase.from("customers").select("*").order("name"), "customers"),
  });

  // Filter by search
  const filteredData = filterBySearch(data ?? [], {
    query: search,
    fields: ["name", "phone", "gstin"],
  });

  // Sort the data
  const sortedData = sortByKey(filteredData, { key: sortKey, direction: sortDirection });

  // Paginate
  const pageSize = 15;
  const { items: pageItems, total, totalPages } = paginate(sortedData, currentPage, pageSize);

  const handleSort = (newKey: string) => {
    if (sortKey === newKey) {
      if (sortDirection === "asc") {
        setSortDirection("desc");
      } else if (sortDirection === "desc") {
        setSortDirection(null);
        setSortKey(null);
      }
    } else {
      setSortKey(newKey);
      setSortDirection("asc");
    }
    setCurrentPage(1);
  };

  return (
    <div className="max-w-6xl mx-auto">
      <PageHeader
        title={t("Customers")}
        description={t("Customers and outstanding receivables.")}
      />
      <Card>
        <div className="p-4 border-b">
          <Input
            placeholder={t("Search customer name / phone / GSTIN")}
            value={search}
            onChange={(e) => {
              setSearch(e.target.value);
              setCurrentPage(1);
            }}
          />
        </div>
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>
                <TableSortHeader
                  label={t("Name")}
                  sortKey="name"
                  currentSort={{ key: sortKey, direction: sortDirection }}
                  onSort={handleSort}
                />
              </TableHead>
              <TableHead>
                <TableSortHeader
                  label={t("Phone")}
                  sortKey="phone"
                  currentSort={{ key: sortKey, direction: sortDirection }}
                  onSort={handleSort}
                />
              </TableHead>
              <TableHead>
                <TableSortHeader
                  label={t("GSTIN")}
                  sortKey="gstin"
                  currentSort={{ key: sortKey, direction: sortDirection }}
                  onSort={handleSort}
                />
              </TableHead>
              <TableHead className="text-right">
                <TableSortHeader
                  label={t("Outstanding")}
                  sortKey="outstanding"
                  currentSort={{ key: sortKey, direction: sortDirection }}
                  onSort={handleSort}
                />
              </TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {(pageItems ?? []).map((s: any) => (
              <TableRow key={s.id}>
                <TableCell className="font-medium">{s.name}</TableCell>
                <TableCell>{s.phone || "—"}</TableCell>
                <TableCell>{s.gstin || "—"}</TableCell>
                <TableCell className="text-right font-mono tabular-nums font-semibold">
                  {inr(s.outstanding)}
                </TableCell>
              </TableRow>
            ))}
            {(!pageItems || pageItems.length === 0) && (
              <TableRow>
                <TableCell colSpan={4} className="text-center text-muted-foreground py-8">
                  {t("No customers found.")}
                </TableCell>
              </TableRow>
            )}
          </TableBody>
        </Table>
        {totalPages > 1 && (
          <PaginationControls
            currentPage={currentPage}
            totalPages={totalPages}
            total={total}
            itemsPerPage={pageSize}
            onPageChange={setCurrentPage}
          />
        )}
      </Card>
    </div>
  );
}
