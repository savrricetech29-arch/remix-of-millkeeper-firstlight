import { useEffect, useMemo, useState } from "react";
import { Dialog, DialogContent } from "@/components/ui/dialog";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { useLanguage } from "@/lib/language";

type DryAnalysisStage = "before" | "during" | "after";

type DriedPlantBatchSelection = {
  driedPlantBatchId?: string | null;
  driedBatchNumber?: string | null;
  sessionId?: string | null;
};

type DryAnalysisDialogProps = {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  driedPlantBatch: DriedPlantBatchSelection | null;
  isSaving?: boolean;
  resolvedStage?: DryAnalysisStage;
  onSave: (payload: {
    driedBatchId: string;
    sessionId?: string | null;
    stage: DryAnalysisStage;
    broken: number | null;
    rice: number | null;
    discolourGrain: number | null;
    moisture: number | null;
  }) => void;
};

const defaultFormData = () => ({
  stage: "before" as DryAnalysisStage,
  broken: "",
  rice: "",
  discolour_grain: "",
  moisture: "",
});

export function DryAnalysisDialog({
  open,
  onOpenChange,
  driedPlantBatch,
  isSaving = false,
  resolvedStage = "before",
  onSave,
}: DryAnalysisDialogProps) {
  const { t } = useLanguage();
  const [formData, setFormData] = useState(defaultFormData());
  const [validationError, setValidationError] = useState("");

  useEffect(() => {
    if (!open) return;
    setFormData({ ...defaultFormData(), stage: resolvedStage });
    setValidationError("");
  }, [open, driedPlantBatch?.driedPlantBatchId, resolvedStage]);

  const validationMessage = useMemo(() => {
    const broken = formData.broken === "" ? null : Number(formData.broken);
    const rice = formData.rice === "" ? null : Number(formData.rice);
    const discolourGrain =
      formData.discolour_grain === "" ? null : Number(formData.discolour_grain);
    const moisture = formData.moisture === "" ? null : Number(formData.moisture);

    const hasAnyValue = [broken, rice, discolourGrain, moisture].some(
      (value) => value !== null && value !== undefined && !Number.isNaN(value),
    );

    if (!hasAnyValue) return "";

    if (
      (broken !== null && (broken < 0 || broken > 100)) ||
      (rice !== null && (rice < 0 || rice > 100)) ||
      (discolourGrain !== null && (discolourGrain < 0 || discolourGrain > 100)) ||
      (moisture !== null && (moisture < 0 || moisture > 100))
    ) {
      return t("All entered percentage values must be between 0 and 100%");
    }

    return "";
  }, [formData, t]);

  useEffect(() => {
    setValidationError(validationMessage);
  }, [validationMessage]);

  const handleSave = () => {
    const message = validationMessage;
    if (message) {
      setValidationError(message);
      return;
    }

    if (!driedPlantBatch?.driedPlantBatchId) {
      onOpenChange(false);
      return;
    }

    onSave({
      driedBatchId: driedPlantBatch.driedPlantBatchId,
      sessionId: driedPlantBatch.sessionId ?? null,
      stage: formData.stage,
      broken: formData.broken === "" ? null : Number(formData.broken),
      rice: formData.rice === "" ? null : Number(formData.rice),
      discolourGrain: formData.discolour_grain === "" ? null : Number(formData.discolour_grain),
      moisture: formData.moisture === "" ? null : Number(formData.moisture),
    });
  };

  return (
    <Dialog open={open} onOpenChange={(nextOpen) => onOpenChange(nextOpen)}>
      <DialogContent
        className="max-w-md z-50 fixed"
        style={{ zIndex: 9999 }}
        data-testid="dry-analysis-dialog"
      >
        <div className="space-y-4">
          <div>
            <div className="text-2xl font-semibold">{t("DRY ANALYSIS")}</div>
            <div className="mt-2 text-sm text-muted-foreground">
              {t("Batch:")}{" "}
              {driedPlantBatch?.driedPlantBatchId
                ? t("DRIED PLANT BATCH {batchNumber}", {
                    batchNumber:
                      driedPlantBatch.driedBatchNumber ?? driedPlantBatch.driedPlantBatchId,
                  })
                : "—"}
            </div>
          </div>

          <div>
            <div className="text-sm font-medium mb-2">{t("Analysis Stage:")}</div>
            <div className="space-y-2">
              {(["before", "during", "after"] as DryAnalysisStage[]).map((stage) => (
                <label key={stage} className="flex items-center gap-2 text-sm">
                  <input
                    type="radio"
                    name="dry-analysis-stage"
                    checked={formData.stage === stage}
                    onChange={() => setFormData((prev) => ({ ...prev, stage }))}
                    disabled={stage !== resolvedStage}
                  />
                  <span className={stage !== resolvedStage ? "text-muted-foreground" : ""}>
                    {stage === "before"
                      ? t("Before Drying")
                      : stage === "during"
                        ? t("During Drying")
                        : t("After Drying")}
                    {stage === resolvedStage && (
                      <span className="text-xs text-blue-600 ml-1">
                        {t("(based on dryer state)")}
                      </span>
                    )}
                  </span>
                </label>
              ))}
            </div>
          </div>

          <div>
            <Label className="text-xs mb-1 block">{t("Broken (%)")}</Label>
            <Input
              type="number"
              step="1"
              min="0"
              max="100"
              value={formData.broken}
              onChange={(e) => setFormData((prev) => ({ ...prev, broken: e.target.value }))}
              className="h-8 text-sm"
              placeholder="—"
            />
          </div>

          <div>
            <Label className="text-xs mb-1 block">{t("Rice (%)")}</Label>
            <Input
              type="number"
              step="1"
              min="0"
              max="100"
              value={formData.rice}
              onChange={(e) => setFormData((prev) => ({ ...prev, rice: e.target.value }))}
              className="h-8 text-sm"
              placeholder="—"
            />
          </div>

          <div>
            <Label className="text-xs mb-1 block">{t("DISCOLOUR GRAIN (%)")}</Label>
            <Input
              type="number"
              step="0.1"
              min="0"
              max="100"
              value={formData.discolour_grain}
              onChange={(e) =>
                setFormData((prev) => ({ ...prev, discolour_grain: e.target.value }))
              }
              className="h-8 text-sm"
              placeholder="—"
            />
          </div>

          <div>
            <Label className="text-xs mb-1 block">{t("Moisture (%)")}</Label>
            <Input
              type="number"
              step="0.1"
              min="0"
              max="100"
              value={formData.moisture}
              onChange={(e) => setFormData((prev) => ({ ...prev, moisture: e.target.value }))}
              className="h-8 text-sm"
              placeholder={t("optional")}
            />
          </div>

          {validationError && (
            <div className="rounded bg-red-50 border border-red-200 p-2 text-xs text-red-700 font-medium">
              {validationError}
            </div>
          )}
        </div>

        <div className="mt-4 flex justify-between gap-2">
          <Button
            variant="outline"
            data-no-card-flip="true"
            onClick={(event) => {
              event.preventDefault();
              event.stopPropagation();
              onOpenChange(false);
            }}
          >
            {t("Cancel")}
          </Button>
          <Button
            data-no-card-flip="true"
            onClick={(event) => {
              event.preventDefault();
              event.stopPropagation();
              handleSave();
            }}
            disabled={isSaving || !!validationError}
          >
            {isSaving ? t("Saving…") : t("SAVE")}
          </Button>
        </div>
      </DialogContent>
    </Dialog>
  );
}
