import { Button } from "@/components/ui/button";
import { ChevronLeft, ChevronRight } from "lucide-react";
import { useLanguage } from "@/lib/language";

interface PaginationControlsProps {
  currentPage: number;
  totalPages: number;
  total: number;
  itemsPerPage: number;
  onPageChange: (page: number) => void;
  showingText?: boolean;
}

export function PaginationControls({
  currentPage,
  totalPages,
  total,
  itemsPerPage,
  onPageChange,
  showingText = true,
}: PaginationControlsProps) {
  const { t } = useLanguage();
  const start = (currentPage - 1) * itemsPerPage + 1;
  const end = Math.min(currentPage * itemsPerPage, total);

  return (
    <div className="flex items-center justify-between py-4 px-2">
      <div className="text-sm text-muted-foreground">
        {showingText && t("Showing {start}-{end} of {total}", { start, end, total })}
      </div>
      <div className="flex gap-2">
        <Button
          variant="outline"
          size="sm"
          onClick={() => onPageChange(currentPage - 1)}
          disabled={currentPage === 1}
          className="gap-1"
          aria-label={t("Previous page")}
        >
          <ChevronLeft className="h-4 w-4" />
          {t("Previous")}
        </Button>
        <div className="flex items-center gap-1 px-2">
          <span className="text-sm">
            {t("Page {currentPage} of {totalPages}", { currentPage, totalPages })}
          </span>
        </div>
        <Button
          variant="outline"
          size="sm"
          onClick={() => onPageChange(currentPage + 1)}
          disabled={currentPage === totalPages}
          className="gap-1"
          aria-label={t("Next page")}
        >
          {t("Next")}
          <ChevronRight className="h-4 w-4" />
        </Button>
      </div>
    </div>
  );
}
