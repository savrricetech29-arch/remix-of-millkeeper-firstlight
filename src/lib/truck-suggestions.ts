/** Trucks and truck owners the mill has already seen, for the suggestion lists in Paddy Intake. */
export type TruckEntry = {
  /** The truck owner's party id, or "" when the truck was entered without an owner. */
  id: string;
  truck_number: string;
  owner_name: string;
  owner_number: string;
};

type PartyRow = {
  id: string;
  name?: string | null;
  phone?: string | null;
  truck_number?: string | null;
  party_category?: string | null;
};

type IntakeRow = { truck_number?: string | null; truck_owner_party_id?: string | null };

export const normalizeTruckNumber = (value: string | null | undefined) =>
  (value ?? "")
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9]/g, "");

/**
 * Every truck number used on an earlier intake (newest first), then trucks saved on a person's
 * record, then truck owners without a truck. The owner may be saved as a supplier or customer:
 * the same person can own the paddy and the truck.
 */
export function buildTruckDirectory(parties: PartyRow[], intakes: IntakeRow[]): TruckEntry[] {
  const byId = new Map(parties.map((party) => [party.id, party]));
  const seenTrucks = new Set<string>();
  const ownersListed = new Set<string>();
  const out: TruckEntry[] = [];

  const push = (truckNumber: string, owner: PartyRow | undefined) => {
    const key = normalizeTruckNumber(truckNumber);
    if (!key || seenTrucks.has(key)) return;
    seenTrucks.add(key);
    if (owner) ownersListed.add(owner.id);
    out.push({
      id: owner?.id ?? "",
      truck_number: truckNumber.trim(),
      owner_name: owner?.name ?? "",
      owner_number: owner?.phone ?? "",
    });
  };

  for (const intake of intakes) {
    push(intake.truck_number ?? "", byId.get(intake.truck_owner_party_id ?? ""));
  }
  for (const party of parties) {
    push(party.truck_number ?? "", party);
  }
  for (const party of parties) {
    if (party.party_category !== "truck_owner" || ownersListed.has(party.id)) continue;
    out.push({
      id: party.id,
      truck_number: "",
      owner_name: party.name ?? "",
      owner_number: party.phone ?? "",
    });
  }
  return out;
}

type DraftBox = Record<string, unknown>;
const text = (value: unknown) => (typeof value === "string" ? value.trim() : "");

/**
 * Adds trucks and truck owners typed into New Paddy Intake boxes that are still drafts, so they are
 * suggested before the truck is issued. A truck the mill already knows keeps its saved record.
 */
export function addDraftTrucks(
  directory: TruckEntry[],
  boxes: ReadonlyArray<DraftBox>,
): TruckEntry[] {
  const seenTrucks = new Set(
    directory.map((entry) => normalizeTruckNumber(entry.truck_number)).filter(Boolean),
  );
  const seenOwners = new Set(
    directory.map((entry) => entry.owner_name.trim().toLowerCase()).filter(Boolean),
  );
  const drafts: TruckEntry[] = [];
  for (const box of boxes) {
    const truckNumber = text(box["truck_number"]);
    const ownerName = text(box["truck_owner_name"]);
    const truckKey = normalizeTruckNumber(truckNumber);
    const ownerKey = ownerName.toLowerCase();
    const newTruck = !!truckKey && !seenTrucks.has(truckKey);
    const newOwner = !!ownerKey && !seenOwners.has(ownerKey);
    if (!newTruck && !newOwner) continue;
    if (truckKey) seenTrucks.add(truckKey);
    if (ownerKey) seenOwners.add(ownerKey);
    drafts.push({
      id: text(box["truck_owner_party_id"]),
      truck_number: newTruck ? truckNumber : "",
      owner_name: ownerName,
      owner_number: text(box["truck_owner_number"]),
    });
  }
  return [...drafts, ...directory];
}

export type OwnerEntry = {
  id: string;
  name: string;
  phone: string | null;
  party_category?: string | null;
};

/** Adds paddy owners typed into draft boxes to the saved people, so they are suggested too. */
export function addDraftOwners<T extends { name?: string | null }>(
  parties: ReadonlyArray<T>,
  boxes: ReadonlyArray<DraftBox>,
): Array<T | OwnerEntry> {
  const seen = new Set(
    parties.map((party) => (party.name ?? "").trim().toLowerCase()).filter(Boolean),
  );
  const drafts: OwnerEntry[] = [];
  for (const box of boxes) {
    const name = text(box["owner_name"]);
    const key = name.toLowerCase();
    if (!key || seen.has(key)) continue;
    seen.add(key);
    drafts.push({
      id: text(box["owner_party_id"]),
      name,
      phone: text(box["owner_contact_no"]) || null,
      party_category: null,
    });
  }
  return [...drafts, ...parties];
}
