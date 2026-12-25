import { useEffect, useMemo, useState } from "react";
import { Dialog, DialogContent } from "@/components/ui/dialog";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { useLanguage } from "@/lib/language";
import { useEquipmentWords } from "@/lib/cooker-equipment";

type CookerAnalysisStage = "before" | "during" | "after";

type CookerAnalysisDialogProps = {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  cookerBatch: {
    id?: string | null;
    plantBatchId?: string | null;
    cookerOperationId?: string | null;
    batchNumber?: number | string | null;
    batchType?: "plant" | "cooked";
    beforeOnly?: boolean;
    combined?: boolean;
  } | null;
  initialStage?: CookerAnalysisStage;
  isSaving?: boolean;
  onSave: (payload: {
    plantBatchId?: string;
    cookerPlantBatchId?: string;
    cookedPlantBatchId?: string;
    cookerOperationId?: string | null;
    combined?: boolean;
    stage: CookerAnalysisStage;
    broken: number | null;
    rice: number | null;
    discolourGrain: number | null;
    moisture: number | null;
  }) => void;
};

const initialForm = () => ({
  stage: "before" as CookerAnalysisStage,
  broken: "",
  rice: "",
  discolour_grain: "",
  moisture: "",
});

export function CookerAnalysisDialog({
  open,
  onOpenChange,
  cookerBatch,
  initialStage = "before",
  isSaving = false,
  onSave,
}: CookerAnalysisDialogProps) {
  const { t } = useLanguage();
  const w = useEquipmentWords();
  const [formData, setFormData] = useState(initialForm());
  const [validationError, setValidationError] = useState("");

  useEffect(() => {
    if (!open) return;
    setFormData({ ...initialForm(), stage: initialStage });
    setValidationError("");
  }, [open, cookerBatch?.id, cookerBatch?.beforeOnly, initialStage]);

  const validationMessage = useMemo(() => {
    const values = [
      formData.broken,
      formData.rice,
      formData.discolour_grain,
      formData.moisture,
    ].map((value) => (value === "" ? null : Number(value)));
    if (
      values.some((value) => value !== null && (Number.isNaN(value) || value < 0 || value > 100))
    ) {
      return t("All entered percentage values must be between 0 and 100%");
    }
    return "";
  }, [formData, t]);

  useEffect(() => {
    setValidationError(validationMessage);
  }, [validationMessage]);

  const handleSave = () => {
    if (!cookerBatch?.id && !cookerBatch?.plantBatchId && !cookerBatch?.cookerOperationId) {
      onOpenChange(false);
      return;
    }
    if (validationMessage) {
      setValidationError(validationMessage);
      return;
    }
    onSave({
      ...(cookerBatch.plantBatchId ? { plantBatchId: cookerBatch.plantBatchId } : {}),
      combined: cookerBatch.combined,
      ...(cookerBatch.batchType === "plant" && cookerBatch.id
        ? { cookerPlantBatchId: cookerBatch.id }
        : cookerBatch.batchType === "cooked" && cookerBatch.id
          ? { cookedPlantBatchId: cookerBatch.id }
          : { cookerOperationId: cookerBatch.cookerOperationId }),
      stage: formData.stage,
      broken: formData.broken === "" ? null : Number(formData.broken),
      rice: formData.rice === "" ? null : Number(formData.rice),
      discolourGrain: formData.discolour_grain === "" ? null : Number(formData.discolour_grain),
      moisture: formData.moisture === "" ? null : Number(formData.moisture),
    });
  };

  const setField = (field: keyof ReturnType<typeof initialForm>, value: string) => {
    setFormData((current) => ({ ...current, [field]: value }));
  };
  const stages: CookerAnalysisStage[] = cookerBatch?.beforeOnly
    ? ["before"]
    : ["before", "during", "after"];

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent
        className="fixed z-50 max-w-md"
        style={{ zIndex: 9999 }}
        data-testid="cooker-analysis-dialog"
      >
        <div className="space-y-4">
          <div>
            <div className="text-2xl font-semibold">{w(t("COOKER ANALYSIS"))}</div>
            <div className="mt-2 text-sm text-muted-foreground">
              {t("Batch:")}{" "}
              {cookerBatch?.plantBatchId
                ? t("PLANT BATCH {batchNumber}", {
                    batchNumber: cookerBatch.batchNumber ?? cookerBatch.plantBatchId,
                  })
                : cookerBatch?.cookerOperationId
                  ? w(t("COMBINED COOKER ANALYSIS"))
                  : cookerBatch?.id
                    ? cookerBatch.combined
                      ? w(t("COMBINED COOKER ANALYSIS"))
                      : t("{batchType} {batchNumber}", {
                          batchType: w(
                            t(cookerBatch.batchType === "plant" ? "COOKING BATCH" : "COOKED BATCH"),
                          ),
                          batchNumber: cookerBatch.batchNumber ?? cookerBatch.id,
                        })
                    : "—"}
            </div>
          </div>
          <div>
            <div className="mb-2 text-sm font-medium">{t("Analysis Stage:")}</div>
            <div className="space-y-2">
              {stages.map((stage) => (
                <label key={stage} className="flex items-center gap-2 text-sm">
                  <input
                    type="radio"
                    name="cooker-analysis-stage"
                    checked={formData.stage === stage}
                    onChange={() => setField("stage", stage)}
                  />
                  <span>
                    {stage === "before"
                      ? w(t("Before Cooking"))
                      : stage === "during"
                        ? w(t("During Cooking"))
                        : w(t("After Cooking"))}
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
                onChange={(event) => setField(field, event.target.value)}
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
          <Button variant="outline" data-no-card-flip="true" onClick={() => onOpenChange(false)}>
            {t("Cancel")}
          </Button>
          <Button
            data-no-card-flip="true"
            onClick={handleSave}
            disabled={isSaving || !!validationError}
          >
            {isSaving ? t("Saving…") : t("SAVE")}
          </Button>
        </div>
      </DialogContent>
    </Dialog>
  );
}
