import { ChevronUp, ChevronDown } from "lucide-react";
import { Button } from "@/components/ui/button";
import { SortDirection } from "@/lib/table-utils";
import { useLanguage } from "@/lib/language";

interface TableSortHeaderProps {
  label: string;
  sortKey: string;
  currentSort: { key: string | null; direction: SortDirection };
  onSort: (key: string) => void;
}

export function TableSortHeader({ label, sortKey, currentSort, onSort }: TableSortHeaderProps) {
  const { t } = useLanguage();
  const isActive = currentSort.key === sortKey;
  const isAsc = currentSort.direction === "asc";
  const isDesc = currentSort.direction === "desc";

  return (
    <button
      onClick={() => onSort(sortKey)}
      className="flex items-center gap-1 font-semibold hover:text-primary"
      title={t("Sort by {label}", { label: t(label) })}
      aria-label={t("Sort by {label}", { label: t(label) })}
    >
      {t(label)}
      <div className="flex flex-col gap-0">
        <ChevronUp
          className={`h-3 w-3 ${
            isActive && isAsc ? "text-primary" : "text-muted-foreground opacity-30"
          }`}
        />
        <ChevronDown
          className={`h-3 w-3 -mt-1 ${
            isActive && isDesc ? "text-primary" : "text-muted-foreground opacity-30"
          }`}
        />
      </div>
    </button>
  );
}
