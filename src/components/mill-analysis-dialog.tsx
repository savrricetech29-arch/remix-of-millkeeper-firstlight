import { useEffect, useMemo, useState } from "react";
import { Dialog, DialogContent } from "@/components/ui/dialog";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { useLanguage } from "@/lib/language";

type MillAnalysisStage = "before" | "during" | "after";

type MillAnalysisDialogProps = {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  transfer: { id?: string | null; batchNumber?: string | null } | null;
  isSaving?: boolean;
  onSave: (payload: {
    transferId: string;
    stage: MillAnalysisStage;
    broken: number | null;
    rice: number | null;
    discolourGrain: number | null;
    moisture: number | null;
  }) => void;
};

const initialForm = () => ({
  stage: "before" as MillAnalysisStage,
  broken: "",
  rice: "",
  discolour_grain: "",
  moisture: "",
});

export function MillAnalysisDialog({
  open,
  onOpenChange,
  transfer,
  isSaving = false,
  onSave,
}: MillAnalysisDialogProps) {
  const { t } = useLanguage();
  const [formData, setFormData] = useState(initialForm());
  const [validationError, setValidationError] = useState("");

  useEffect(() => {
    if (open) {
      setFormData(initialForm());
      setValidationError("");
    }
  }, [open, transfer?.id]);

  const validationMessage = useMemo(() => {
    const values = [
      formData.broken,
      formData.rice,
      formData.discolour_grain,
      formData.moisture,
    ].map((value) => (value === "" ? null : Number(value)));
    return values.some(
      (value) => value !== null && (Number.isNaN(value) || value < 0 || value > 100),
    )
      ? t("All entered percentage values must be between 0 and 100%")
      : "";
  }, [formData, t]);

  useEffect(() => setValidationError(validationMessage), [validationMessage]);

  const save = () => {
    if (!transfer?.id || validationMessage) return;
    onSave({
      transferId: transfer.id,
      stage: formData.stage,
      broken: formData.broken === "" ? null : Number(formData.broken),
      rice: formData.rice === "" ? null : Number(formData.rice),
      discolourGrain: formData.discolour_grain === "" ? null : Number(formData.discolour_grain),
      moisture: formData.moisture === "" ? null : Number(formData.moisture),
    });
  };

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="fixed z-50 max-w-md" style={{ zIndex: 9999 }}>
        <div className="space-y-4">
          <div>
            <div className="text-2xl font-semibold">{t("MILL ANALYSIS")}</div>
            <div className="mt-2 text-sm text-muted-foreground">
              {t("Batch:")} {transfer?.batchNumber || "—"}
            </div>
          </div>
          <div>
            <div className="mb-2 text-sm font-medium">{t("Analysis Stage:")}</div>
            <div className="space-y-2">
              {(["before", "during", "after"] as MillAnalysisStage[]).map((stage) => (
                <label key={stage} className="flex items-center gap-2 text-sm">
                  <input
                    type="radio"
                    name="mill-analysis-stage"
                    checked={formData.stage === stage}
                    onChange={() => setFormData((current) => ({ ...current, stage }))}
                  />
                  <span>
                    {stage === "before"
                      ? t("Before Milling")
                      : stage === "during"
                        ? t("During Milling")
                        : t("After Milling")}
                  </span>
                </label>
              ))}
            </div>
          </div>
          {(
            [
              ["broken", t("Broken (%)"), "1"],
              ["rice", t("Rice (%)"), "1"],
              ["discolour_grain", t("DISCOLOUR GRAIN (%)"), "0.1"],
              ["moisture", t("Moisture (%)"), "0.1"],
            ] as const
          ).map(([field, label, step]) => (
            <div key={field}>
              <Label className="mb-1 block text-xs">{label}</Label>
              <Input
                type="number"
                step={step}
                min="0"
                max="100"
                value={formData[field]}
                onChange={(event) =>
                  setFormData((current) => ({ ...current, [field]: event.target.value }))
                }
                className="h-8 text-sm"
                placeholder="—"
              />
            </div>
          ))}
          {validationError ? (
            <div className="rounded border border-red-200 bg-red-50 p-2 text-xs font-medium text-red-700">
              {validationError}
            </div>
          ) : null}
        </div>
        <div className="mt-4 flex justify-between gap-2">
          <Button variant="outline" onClick={() => onOpenChange(false)}>
            {t("Cancel")}
          </Button>
          <Button onClick={save} disabled={isSaving || !!validationError}>
            {isSaving ? t("Saving…") : t("SAVE")}
          </Button>
        </div>
      </DialogContent>
    </Dialog>
  );
}
