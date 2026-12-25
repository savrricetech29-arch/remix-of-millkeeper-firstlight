import { Button } from "@/components/ui/button";
import { useLanguage } from "@/lib/language";
import { addQuantity, roundQuantity } from "@/lib/quick-fill";
import { useBadgePresets } from "@/lib/use-badge-presets";

export type QuickFill = { label: string; value: number };

/** One-tap quantity shortcuts shown above a quantity field. */
export function QuickFillChips({
  value,
  onChange,
  max = null,
  fills = [],
}: {
  value: number | string | null | undefined;
  onChange: (next: number) => void;
  max?: number | null;
  fills?: QuickFill[];
}) {
  const { t } = useLanguage();
  const steps = useBadgePresets().quantity_step;
  const current = Number(value) || 0;
  const chip = "h-10 px-3 text-sm sm:h-8 sm:text-xs";
  return (
    <div className="flex flex-wrap gap-2" data-no-card-flip="true">
      {fills.map((fill) => (
        <Button
          key={fill.label}
          type="button"
          variant="outline"
          className={`${chip} border-emerald-400 bg-emerald-50 font-semibold text-emerald-800 hover:bg-emerald-100`}
          disabled={fill.value <= 0}
          onClick={() => onChange(roundQuantity(fill.value))}
        >
          {fill.label}
        </Button>
      ))}
      {steps.map((step) => (
        <Button
          key={step}
          type="button"
          variant="outline"
          className={chip}
          disabled={max != null && current >= max}
          onClick={() => onChange(addQuantity(current, step, max))}
        >
          +{step}
        </Button>
      ))}
      <Button
        type="button"
        variant="ghost"
        className={chip}
        disabled={current <= 0}
        onClick={() => onChange(0)}
      >
        {t("Clear")}
      </Button>
    </div>
  );
}
