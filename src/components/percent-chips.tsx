function ChipRow({
  chips,
  onPick,
}: {
  chips: Array<{ label: string; value: string; active: boolean }>;
  onPick: (next: string) => void;
}) {
  if (chips.length === 0) return null;
  return (
    <div className="flex min-w-0 flex-wrap justify-end gap-1">
      {chips.map((chip) => (
        <button
          key={chip.value}
          type="button"
          aria-pressed={chip.active}
          onClick={() => onPick(chip.value)}
          className={`h-7 min-w-9 whitespace-nowrap rounded-full border px-2 text-xs font-semibold transition-colors ${
            chip.active
              ? "border-primary bg-primary text-primary-foreground"
              : "border-border bg-background text-foreground hover:bg-muted"
          }`}
        >
          {chip.label}
        </button>
      ))}
    </div>
  );
}

/** Small one-tap percentage shortcuts that sit beside a field label; the field stays typeable. */
export function PercentChips({
  options,
  value,
  onPick,
}: {
  options: number[];
  value: number | string | null | undefined;
  onPick: (next: string) => void;
}) {
  const current = value === "" || value == null ? null : Number(value);
  return (
    <ChipRow
      onPick={onPick}
      chips={options.map((option) => ({
        label: String(option),
        value: String(option),
        active: current === option,
      }))}
    />
  );
}

/** One-tap text shortcuts (such as bag sizes) beside a field label. */
export function TextChips({
  options,
  isActive,
  onPick,
}: {
  options: string[];
  isActive: (option: string) => boolean;
  onPick: (next: string) => void;
}) {
  return (
    <ChipRow
      onPick={onPick}
      chips={options.map((option) => ({ label: option, value: option, active: isActive(option) }))}
    />
  );
}

/** One-tap shortcuts whose label differs from the value they fill in. */
export function LabelChips({
  options,
  onPick,
}: {
  options: Array<{ label: string; value: string; active: boolean }>;
  onPick: (value: string) => void;
}) {
  return <ChipRow chips={options} onPick={onPick} />;
}
