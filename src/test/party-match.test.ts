import { describe, expect, it } from "vitest";
import { findPartyByName, resolveTruckOwner, truckOwnerUpdates } from "@/lib/party-match";

const parties = [
  {
    id: "s1",
    name: "Ravi Traders",
    party_category: "supplier",
    phone: "9000000001",
    truck_number: null,
  },
  {
    id: "t1",
    name: "Suresh",
    party_category: "truck_owner",
    phone: "9000000002",
    truck_number: "AP 09 AB 1234",
  },
  { id: "c1", name: "Lakshmi Rice", party_category: "customer", phone: null, truck_number: null },
];

describe("truck owner who is also the owner party", () => {
  it("reuses the supplier with the same name instead of adding a second party", () => {
    expect(resolveTruckOwner(parties, { name: " ravi traders " })?.id).toBe("s1");
  });

  it("reuses a customer who sends their own truck", () => {
    expect(resolveTruckOwner(parties, { name: "Lakshmi Rice", truckNumber: "TS01X1" })?.id).toBe(
      "c1",
    );
  });

  it("picks the party with the typed name even when the truck number belongs to someone else", () => {
    expect(
      resolveTruckOwner(parties, { name: "Ravi Traders", truckNumber: "AP09AB1234" })?.id,
    ).toBe("s1");
  });

  it("falls back to the truck number for a known truck", () => {
    expect(resolveTruckOwner(parties, { truckNumber: "ap09ab1234" })?.id).toBe("t1");
  });

  it("adds a new party for a new name rather than renaming a supplier", () => {
    expect(resolveTruckOwner(parties, { selectedId: "s1", name: "Someone New" })).toBeUndefined();
  });

  it("keeps the supplier's phone when the truck owner phone is left blank", () => {
    expect(
      truckOwnerUpdates(parties[0]!, { name: "Ravi Traders", phone: "", truckNumber: "TS 01 X 1" }),
    ).toEqual({
      truck_number: "TS 01 X 1",
    });
  });

  it("finds a party by name in any category", () => {
    expect(findPartyByName(parties, "SURESH")?.id).toBe("t1");
    expect(findPartyByName(parties, "")).toBeUndefined();
  });
});
