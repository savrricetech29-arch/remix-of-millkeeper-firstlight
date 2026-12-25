// Party names are unique across every category, so one person who is both the
// owner party and the truck owner (or a customer who sends their own truck)
// must resolve to the same row instead of being inserted a second time.

export interface PartyLike {
  id: string;
  name?: string | null;
  party_category?: string | null;
  phone?: string | null;
  truck_number?: string | null;
}

const normName = (value: string | null | undefined) => (value ?? "").trim().toLowerCase();
const normTruck = (value: string | null | undefined) =>
  (value ?? "").replace(/[^a-z0-9]/gi, "").toLowerCase();

export function findPartyByName<T extends PartyLike>(
  parties: readonly T[],
  name: string | null | undefined,
): T | undefined {
  const wanted = normName(name);
  if (!wanted) return undefined;
  return parties.find((party) => normName(party.name) === wanted);
}

export function resolveTruckOwner<T extends PartyLike>(
  parties: readonly T[],
  input: { selectedId?: string | null; name?: string | null; truckNumber?: string | null },
): T | undefined {
  // The typed name wins: whoever already carries it, in any category, is the truck owner.
  const byName = findPartyByName(parties, input.name);
  if (byName) return byName;
  const nameGiven = normName(input.name) !== "";
  // A different name may rename a truck-owner record, but never a supplier or customer.
  const usable = (party: T | undefined) =>
    party && (!nameGiven || party.party_category === "truck_owner") ? party : undefined;
  const selected = usable(parties.find((party) => party.id === input.selectedId));
  if (selected) return selected;
  const truck = normTruck(input.truckNumber);
  if (!truck) return undefined;
  return usable(
    parties.find(
      (party) => party.party_category === "truck_owner" && normTruck(party.truck_number) === truck,
    ),
  );
}

export function truckOwnerUpdates(
  party: PartyLike,
  input: { name?: string | null; phone?: string | null; truckNumber?: string | null },
): Record<string, string | null> {
  const updates: Record<string, string | null> = {};
  const isTruckOwner = party.party_category === "truck_owner";
  const phone = (input.phone ?? "").trim();
  const truckNumber = (input.truckNumber ?? "").trim();
  const name = (input.name ?? "").trim();
  // A supplier or customer keeps their own details when the truck fields are left blank.
  if ((party.phone ?? "") !== phone && (isTruckOwner || phone)) updates["phone"] = phone || null;
  if ((party.truck_number ?? "") !== truckNumber && (isTruckOwner || truckNumber))
    updates["truck_number"] = truckNumber || null;
  if (isTruckOwner && name && (party.name ?? "") !== name) updates["name"] = name;
  return updates;
}

// Inserts a party, or returns the existing row when the name is already taken
// (for example saved a moment ago, before the party list refreshed).
export async function insertOrReuseParty(
  db: any,
  payload: {
    name: string;
    party_category: string;
    phone?: string | null;
    truck_number?: string | null;
  },
): Promise<any> {
  const { data, error } = await db.from("parties").insert(payload).select("*").single();
  if (!error && data) return data;
  if (error?.code !== "23505") throw error ?? new Error("Failed to save party");
  const { data: existing, error: lookupError } = await db
    .from("parties")
    .select("*")
    .eq("name", payload.name)
    .maybeSingle();
  if (lookupError || !existing) throw lookupError ?? error;
  return existing;
}
