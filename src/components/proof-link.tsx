import { toast } from "sonner";
import { supabase } from "@/lib/db";
import { useLanguage } from "@/lib/language";

const BUCKET = "payment-proofs";

/** Text stored with a payment: an optional reference followed by `proof:<file>`. */
export function hasProof(value: unknown): boolean {
  return typeof value === "string" && value.includes("proof:");
}

/**
 * Opens a payment proof. Proof files are private, so the link is created on
 * demand for the signed-in user and expires after a few minutes. Older records
 * that stored a full web address still open directly.
 */
export function ProofLink({ value }: { value: unknown }) {
  const { t } = useLanguage();
  if (!hasProof(value)) return null;
  const target = String(value).split("proof:").pop()?.trim() ?? "";

  async function open() {
    if (/^https?:\/\//i.test(target)) {
      window.open(target, "_blank", "noopener,noreferrer");
      return;
    }
    const { data, error } = await supabase.storage.from(BUCKET).createSignedUrl(target, 300);
    if (error || !data?.signedUrl) {
      toast.error(t("Could not open the proof. Please try again."));
      return;
    }
    window.open(data.signedUrl, "_blank", "noopener,noreferrer");
  }

  return (
    <div className="mt-1 text-xs">
      <button type="button" className="underline" onClick={() => void open()}>
        {t("View proof")}
      </button>
    </div>
  );
}
