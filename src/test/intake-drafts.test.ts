import { describe, expect, it } from "vitest";
import {
  boxSignature,
  hasIntakeDraftContent,
  isBlankIntakeBox,
  mergeIntakeBoxesForSave,
  newIntakeBoxesFromDrafts,
  pickUnloadForm,
  stampDraftBoxes,
  syncIntakeBoxes,
} from "@/lib/intake-drafts";
import { assignIssueNumbers, issueNumberForInsert, issueToUnloadLabel } from "@/lib/intake-drafts";
import { addDraftOwners, addDraftTrucks, buildTruckDirectory } from "@/lib/truck-suggestions";

describe("truck suggestions", () => {
  it("suggests a truck whose owner is saved as a supplier", () => {
    const list = buildTruckDirectory(
      [
        {
          id: "p1",
          name: "Jagan",
          phone: "7702077020",
          truck_number: "TS08EW8399",
          party_category: "supplier",
        },
      ],
      [],
    );
    expect(list).toEqual([
      { id: "p1", truck_number: "TS08EW8399", owner_name: "Jagan", owner_number: "7702077020" },
    ]);
  });

  it("remembers every truck used on an earlier intake, once each", () => {
    const list = buildTruckDirectory(
      [
        {
          id: "p1",
          name: "Jagan",
          phone: "",
          truck_number: "TS08EW8399",
          party_category: "supplier",
        },
      ],
      [
        { truck_number: "AP 09 AB 1111", truck_owner_party_id: "p1" },
        { truck_number: "ts08-ew-8399", truck_owner_party_id: "p1" },
        { truck_number: "AP09AB1111", truck_owner_party_id: null },
      ],
    );
    expect(list.map((row) => [row.truck_number, row.owner_name])).toEqual([
      ["AP 09 AB 1111", "Jagan"],
      ["ts08-ew-8399", "Jagan"],
    ]);
  });
});

describe("intake drafts", () => {
  it("treats an untouched box as nothing to save", () => {
    expect(
      isBlankIntakeBox({ id: "x", intake_date: "2026-12-20", owner_type: "private", gross: "" }),
    ).toBe(true);
    expect(hasIntakeDraftContent([{ gross: "" }, { truck_number: "TS08" }])).toBe(true);
  });

  it("keeps what was typed when a pending unload is hidden and opened again", () => {
    const prefill = { lot_number: "", bag_size: "", paddy_silo_id: "" };
    const picked = pickUnloadForm(prefill, {
      form: { lot_number: "12", bag_size: "50 kg" },
      at: 5,
    });
    expect(picked.form).toEqual({ lot_number: "12", bag_size: "50 kg", paddy_silo_id: "" });
  });

  it("uses the newer of the device draft and the saved draft", () => {
    const prefill = { lot_number: "1" };
    expect(
      pickUnloadForm(
        prefill,
        { form: { lot_number: "2" }, at: 10 },
        { form: { lot_number: "3" }, at: 20 },
      ).form.lot_number,
    ).toBe("3");
    expect(
      pickUnloadForm(
        prefill,
        { form: { lot_number: "2" }, at: 30 },
        { form: { lot_number: "3" }, at: 20 },
      ).form.lot_number,
    ).toBe("2");
    expect(pickUnloadForm(prefill).form.lot_number).toBe("1");
  });

  it("never replaces the silo fixed when unloading started", () => {
    const picked = pickUnloadForm(
      { lot_number: "", paddy_silo_id: "silo-a" },
      { form: { lot_number: "7", paddy_silo_id: "silo-b" }, at: 1 },
      null,
      { paddy_silo_id: "silo-a" },
    );
    expect(picked.form).toEqual({ lot_number: "7", paddy_silo_id: "silo-a" });
  });
});

describe("New Paddy Intake drafts shared across logins and devices", () => {
  const a = { id: "a", truck_number: "TS08EW8399", variety: "HMT" };
  const b = { id: "b", truck_number: "TS09342124", variety: "SONA" };
  const blank = { id: "blank", truck_number: "" };

  it("shows a draft saved by another login, including older per-user drafts", () => {
    const saved = newIntakeBoxesFromDrafts([
      { draft_key: "new:some-other-user", data: { boxes: [a] } },
      { draft_key: "new:mill", data: { boxes: [b] } },
      { draft_key: "unload:x", data: { form: {} } },
    ]);
    expect(saved.map((box) => box.id)).toEqual(["b", "a"]);
    const result = syncIntakeBoxes([blank], saved, new Map(), true);
    expect(result.boxes.map((box) => box.id)).toEqual(["b", "a"]);
    expect(result.added).toBe(2);
  });

  it("drops a box that was issued or removed on another device", () => {
    const known = new Map([
      ["a", boxSignature(a)],
      ["b", boxSignature(b)],
    ]);
    expect(syncIntakeBoxes([a, b], [b], known).boxes).toEqual([b]);
  });

  it("keeps what this device is still typing and takes changes to untouched boxes", () => {
    const known = new Map([
      ["a", boxSignature(a)],
      ["b", boxSignature(b)],
    ]);
    const typing = { ...a, variety: "BPT" };
    const changed = { variety: "RNR", truck_number: b.truck_number, id: "b" };
    const unsaved = { id: "c", truck_number: "AP01" };
    expect(syncIntakeBoxes([typing, b, unsaved], [a, changed], known).boxes).toEqual([
      typing,
      changed,
      unsaved,
    ]);
  });

  it("does not bring back a box this device removed, and saving keeps another device's new box", () => {
    const known = new Map([["a", boxSignature(a)]]);
    expect(syncIntakeBoxes([blank], [a], known).boxes).toEqual([blank]);
    expect(mergeIntakeBoxesForSave([blank], [a, b], known)).toEqual([b]);
  });
});

describe("suggestions from drafts", () => {
  const known = [
    { id: "p1", truck_number: "TS08EW8399", owner_name: "Jagan", owner_number: "7702077020" },
  ];

  it("suggests a truck and truck owner that are only in a draft", () => {
    const list = addDraftTrucks(known, [
      {
        id: "b1",
        truck_number: "AP09AB1111",
        truck_owner_name: "Ravi",
        truck_owner_number: "9000000000",
      },
    ]);
    expect(list[0]).toEqual({
      id: "",
      truck_number: "AP09AB1111",
      owner_name: "Ravi",
      owner_number: "9000000000",
    });
    expect(list).toHaveLength(2);
  });

  it("does not repeat a truck the mill already knows", () => {
    expect(
      addDraftTrucks(known, [
        { id: "b1", truck_number: "ts08 ew 8399", truck_owner_name: "jagan" },
      ]),
    ).toEqual(known);
  });

  it("suggests a paddy owner that is only in a draft", () => {
    const list = addDraftOwners(
      [{ id: "p1", name: "Jagan" }],
      [
        { id: "b1", owner_name: "Suresh", owner_contact_no: "9111111111" },
        { id: "b2", owner_name: "jagan" },
      ],
    );
    expect(list.map((row) => row.name)).toEqual(["Suresh", "Jagan"]);
  });
});

describe("who first saved a draft", () => {
  it("marks a box on its first save and never changes the mark later", () => {
    const first = stampDraftBoxes(
      [{ id: "b1", truck_number: "TS1" }],
      [],
      "Ravi",
      "2026-12-21T10:00:00Z",
    );
    expect(first[0]).toMatchObject({
      draft_saved_by: "Ravi",
      draft_saved_at: "2026-12-21T10:00:00Z",
    });
    const again = stampDraftBoxes(
      [{ id: "b1", truck_number: "TS2" }],
      first,
      "Suresh",
      "2026-12-21T11:00:00Z",
    );
    expect(again[0]).toMatchObject({
      truck_number: "TS2",
      draft_saved_by: "Ravi",
      draft_saved_at: "2026-12-21T10:00:00Z",
    });
  });
});

describe("Issue to Unload number", () => {
  it("shows the box's own number, not its position on the screen", () => {
    expect(issueToUnloadLabel("Issue to Unload", 7)).toBe("Issue to Unload 7");
    expect(issueToUnloadLabel("Issue to Unload", undefined)).toBe("Issue to Unload");
  });

  it("saves the reserved number and lets the database pick when there is none", () => {
    expect(issueNumberForInsert(7)).toBe(7);
    expect(issueNumberForInsert("")).toBeNull();
    expect(issueNumberForInsert(0)).toBeNull();
  });

  it("numbers new boxes straight after the last issued truck, with no gaps", () => {
    expect(assignIssueNumbers([{ id: "a" }, { id: "b" }], 4)).toEqual([
      { id: "a", issue_no: 4 },
      { id: "b", issue_no: 5 },
    ]);
  });

  it("keeps a box's number and fills the free ones around it", () => {
    const boxes = [{ id: "a", issue_no: 4 }, { id: "b" }, { id: "c", issue_no: 5 }];
    expect(assignIssueNumbers(boxes, 4)).toEqual([
      { id: "a", issue_no: 4 },
      { id: "b", issue_no: 6 },
      { id: "c", issue_no: 5 },
    ]);
  });

  it("renumbers a box whose number a truck has already used", () => {
    // Truck 1 is pending unload, so the next truck is 2: an open box still marked 1 becomes 2.
    expect(assignIssueNumbers([{ id: "a", issue_no: 1 }], 2)).toEqual([{ id: "a", issue_no: 2 }]);
    expect(
      assignIssueNumbers(
        [
          { id: "a", issue_no: 1 },
          { id: "b", issue_no: 2 },
        ],
        2,
      ),
    ).toEqual([
      { id: "a", issue_no: 3 },
      { id: "b", issue_no: 2 },
    ]);
  });

  it("never leaves two boxes with the same number", () => {
    expect(
      assignIssueNumbers(
        [
          { id: "a", issue_no: 4 },
          { id: "b", issue_no: 4 },
        ],
        4,
      ),
    ).toEqual([
      { id: "a", issue_no: 4 },
      { id: "b", issue_no: 5 },
    ]);
  });
});
