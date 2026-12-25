import { useId } from "react";
import { Checkbox } from "@/components/ui/checkbox";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import {
  APP_TAB_OPTIONS,
  ISSUE_TO_PRODUCTION_PERMISSION,
  type AppAccessPermission,
  type AppTabPath,
} from "@/lib/tab-access";
import type { AppRole } from "@/lib/format";
import { useLanguage } from "@/lib/language";

export function UserTabsPicker({
  role,
  selectedTabs,
  onChange,
  disabled = false,
}: {
  role: AppRole;
  selectedTabs: AppAccessPermission[];
  onChange: (tabs: AppAccessPermission[]) => void;
  disabled?: boolean;
}) {
  const { t } = useLanguage();
  const idPrefix = useId().replaceAll(":", "");
  const options =
    role === "owner"
      ? APP_TAB_OPTIONS
      : APP_TAB_OPTIONS.filter((option) => !("ownerOnly" in option && option.ownerOnly));
  const paths = options.map(({ path }) => path);
  const allSelected = paths.every((path) => selectedTabs.includes(path));
  const partiallySelected = paths.some((path) => selectedTabs.includes(path)) && !allSelected;
  const groups = [...new Set(options.map(({ group }) => group))];

  function toggleTab(path: AppTabPath, checked: boolean) {
    onChange(
      checked ? [...new Set([...selectedTabs, path])] : selectedTabs.filter((tab) => tab !== path),
    );
  }

  function toggleIssuePermission(checked: boolean) {
    onChange(
      checked
        ? [...new Set([...selectedTabs, ISSUE_TO_PRODUCTION_PERMISSION])]
        : selectedTabs.filter((permission) => permission !== ISSUE_TO_PRODUCTION_PERMISSION),
    );
  }

  return (
    <div className="space-y-3 rounded-md border p-3">
      <div className="flex items-center gap-2">
        <Checkbox
          id={`${idPrefix}-user-tabs-select-all`}
          checked={allSelected ? true : partiallySelected ? "indeterminate" : false}
          disabled={disabled}
          onCheckedChange={(checked) => onChange(checked === true ? paths : [])}
        />
        <Label
          htmlFor={`${idPrefix}-user-tabs-select-all`}
          className="cursor-pointer text-sm font-medium"
        >
          {t("Select all tabs")}
        </Label>
        {selectedTabs.length > 0 && (
          <Button
            type="button"
            variant="ghost"
            size="sm"
            className="ml-auto h-7 px-2 text-xs"
            disabled={disabled}
            onClick={() => onChange([])}
          >
            {t("Clear")}
          </Button>
        )}
      </div>
      <div className="max-h-64 space-y-4 overflow-y-auto">
        {groups.map((group) => (
          <fieldset key={group} className="space-y-2">
            <legend className="text-xs font-medium text-muted-foreground">{t(group)}</legend>
            <div className="grid gap-2 sm:grid-cols-2">
              {options
                .filter((option) => option.group === group)
                .map((option) => (
                  <div key={option.path} className="flex items-center gap-2">
                    <Checkbox
                      id={`${idPrefix}-user-tab-${option.path.slice(1).replaceAll("/", "-")}`}
                      checked={selectedTabs.includes(option.path)}
                      disabled={disabled}
                      onCheckedChange={(checked) => toggleTab(option.path, checked === true)}
                    />
                    <Label
                      htmlFor={`${idPrefix}-user-tab-${option.path.slice(1).replaceAll("/", "-")}`}
                      className="cursor-pointer text-sm font-normal"
                    >
                      {t(option.label)}
                    </Label>
                  </div>
                ))}
            </div>
          </fieldset>
        ))}
        <fieldset className="space-y-2">
          <legend className="text-xs font-medium text-muted-foreground">{t("Actions")}</legend>
          <div className="flex items-center gap-2">
            <Checkbox
              id={`${idPrefix}-issue-to-production`}
              checked={selectedTabs.includes(ISSUE_TO_PRODUCTION_PERMISSION)}
              disabled={disabled}
              onCheckedChange={(checked) => toggleIssuePermission(checked === true)}
            />
            <Label
              htmlFor={`${idPrefix}-issue-to-production`}
              className="cursor-pointer text-sm font-normal"
            >
              {t("Issue Paddy to Production Manager")}
            </Label>
          </div>
        </fieldset>
      </div>
      {!disabled && !paths.some((path) => selectedTabs.includes(path)) && (
        <p className="text-xs text-destructive">{t("Select at least one tab.")}</p>
      )}
    </div>
  );
}
