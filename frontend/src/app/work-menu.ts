import type { ModuleLayout } from "./clinic-menu";
export const workGroups: ModuleLayout[] = [
  {
    title: "Clinic setup",
    icon: "layers",
    id: "sites",
    sections: [
      {
        title: "Locations & policy",
        pages: [
          ["op_branch", "Branches"],
          ["op_policy", "Country & document rules"],
        ],
      },
      {
        title: "Patient administration",
        pages: [
          ["op_ownership", "Ownership transfers"],
          ["op_duplicate", "Duplicate review"],
        ],
      },
    ],
    aliases: "branch policy ownership duplicate",
  },
  {
    title: "Doctor scheduling",
    icon: "today",
    id: "scheduling",
    sections: [
      {
        title: "Doctor availability",
        pages: [
          ["op_shift", "Doctor shifts"],
          ["op_block", "Leave & closures"],
          ["op_slots", "Available slots"],
        ],
      },
      {
        title: "Reception desk",
        pages: [
          ["op_queue", "Token queue"],
          ["op_offer", "Waitlist offers"],
        ],
      },
    ],
    aliases: "shift block slots queue offer",
  },
  {
    title: "Tariff management",
    icon: "receipt",
    id: "pricing",
    sections: [
      {
        title: "Rates & quotations",
        pages: [
          ["op_rate", "Price rules"],
          ["op_invoice", "Estimates & invoices"],
        ],
      },
    ],
    aliases: "rate invoice",
  },
  {
    title: "Cashier",
    icon: "receipt",
    id: "cash",
    sections: [
      {
        title: "Collections",
        pages: [
          ["op_deposit", "Advance deposits"],
          ["op_payment", "Receipts"],
          ["op_refund", "Refunds & credits"],
        ],
      },
    ],
    aliases: "deposit payment refund",
  },
  {
    id: "cashplus",
    title: "Insurance & plans",
    icon: "file",
    sections: [
      {
        title: "Coverage",
        pages: [
          ["op_claim", "Insurance claims"],
          ["op_plan", "Memberships"],
          ["op_redeem", "Benefit use"],
        ],
      },
    ],
    aliases: "claim plan redeem",
  },
  {
    title: "Commissions",
    icon: "user",
    id: "commission",
    sections: [
      {
        title: "Provider earnings",
        pages: [
          ["op_rule", "Commission rules"],
          ["op_earning", "Review & settlement"],
        ],
      },
    ],
    aliases: "rule earning",
  },
  {
    title: "Finance & reports",
    icon: "list",
    id: "finance",
    sections: [
      {
        title: "Accounts",
        pages: [
          ["op_journal", "Journal"],
          ["op_expense", "Operating expenses"],
          ["op_report", "Branch performance"],
          ["desk_accounts", "Financial statements"],
          ["desk_ledger", "General ledger"],
          ["desk_payables", "Supplier balances"],
        ],
      },
      {
        title: "Reconciliation",
        pages: [
          ["desk_bank", "Bank reconciliation"],
          ["desk_unmatched", "Unmatched postings"],
          ["desk_bankHistory", "Reconciliation history"],
        ],
      },
    ],
    aliases:
      "journal expense report profit reconciliation statement bank suppliers",
  },
  {
    id: "financeplus",
    title: "Staff & payroll",
    icon: "people",
    sections: [
      {
        title: "Staff & payroll",
        pages: [
          ["op_timecard", "Attendance"],
          ["op_payroll", "Payroll runs"],
        ],
      },
    ],
    aliases: "timecard payroll",
  },
  {
    title: "Purchasing",
    icon: "box",
    id: "stores",
    sections: [
      {
        title: "Procurement",
        pages: [
          ["op_purchase", "Purchase orders"],
          ["op_lot", "Goods receipts"],
        ],
      },
    ],
    aliases: "purchase lot",
  },
  {
    id: "storesplus",
    title: "Pharmacy fulfilment",
    icon: "pill",
    sections: [
      {
        title: "Stock ledger",
        pages: [
          ["op_movement", "Transfers & issues"],
          ["op_balance", "Stock by batch"],
          ["op_dispense", "Dispensing"],
          ["op_return", "Patient returns"],
        ],
      },
    ],
    aliases: "movement balance dispense return",
  },
  {
    title: "Clinical services",
    icon: "heart",
    id: "services",
    sections: [
      {
        title: "Orders & treatment",
        pages: [
          ["op_template", "Note templates"],
          ["op_encounter", "Clinical encounters"],
          ["op_prescription", "Prescription review"],
          ["op_treatment", "Charge review"],
          ["op_surgery", "Theatre list"],
          ["op_anaesthesia", "Anaesthesia chart"],
        ],
      },
      {
        title: "Diagnostics",
        pages: [
          ["op_lab", "Laboratory orders"],
          ["op_imaging", "Imaging studies"],
          ["op_result", "Results & sign-off"],
        ],
      },
    ],
    aliases:
      "template encounter prescription treatment surgery anaesthesia lab imaging result",
  },
  {
    title: "Animal programmes",
    icon: "paw",
    id: "animals",
    sections: [
      {
        title: "Prevention & support",
        pages: [
          ["op_prevention", "Vaccines & deworming"],
          ["op_chip", "Microchip registration"],
          ["op_blood", "Blood bank"],
          ["op_transfusion", "Blood unit allocation"],
          ["op_planCare", "Diet & rehabilitation"],
        ],
      },
      {
        title: "Field & facilities",
        pages: [
          ["op_stay", "Boarding & grooming"],
          ["op_field", "Ambulance & home visits"],
          ["op_herd", "Herd campaigns"],
          ["op_campaign", "Campaign progress"],
          ["op_equine", "Equine billing shares"],
        ],
      },
      {
        title: "Life events",
        pages: [
          ["op_breeding", "Breeding & reproduction"],
          ["op_adoption", "Rescue & adoption"],
          ["op_travel", "Travel documents"],
          ["op_aftercare", "Mortality & aftercare"],
        ],
      },
    ],
    aliases:
      "prevention chip blood transfusion planCare stay field herd campaign equine breeding adoption travel aftercare",
  },
  {
    title: "Owner services",
    icon: "user",
    id: "engagement",
    sections: [
      {
        title: "Client contact",
        pages: [
          ["op_message", "Communication queue"],
          ["op_share", "Owner access"],
          ["op_video", "Teleconsultations"],
        ],
      },
    ],
    aliases: "message share video",
  },
  {
    id: "engagementplus",
    title: "Data exchange",
    icon: "grid",
    sections: [
      { title: "Integrations", pages: [["op_exchange", "Interface queue"]] },
    ],
    aliases: "exchange",
  },
];
export const workAccess: Record<string, string[]> = {
  op_branch: ["admin", "vet", "nurse", "reception", "billing", "inventory"],
  op_policy: ["admin", "vet", "nurse", "reception", "billing", "inventory"],
  op_ownership: ["admin", "reception", "vet"],
  op_duplicate: ["admin", "vet", "nurse", "reception"],
  op_shift: ["admin", "vet", "nurse", "reception"],
  op_block: ["admin", "vet", "nurse", "reception"],
  op_slots: ["admin", "vet", "nurse", "reception"],
  op_queue: ["admin", "vet", "nurse", "reception", "billing"],
  op_offer: ["admin", "vet", "nurse", "reception"],
  op_rate: ["admin", "reception", "billing"],
  op_invoice: ["admin", "reception", "billing", "vet", "nurse"],
  op_deposit: ["admin", "billing", "reception"],
  op_payment: ["admin", "billing", "reception"],
  op_refund: ["admin", "billing"],
  op_claim: ["admin", "reception", "billing"],
  op_plan: ["admin", "reception", "billing", "vet", "nurse"],
  op_redeem: ["admin", "reception", "billing", "vet"],
  op_rule: ["admin", "billing"],
  op_earning: ["admin", "billing"],
  op_journal: ["admin", "billing"],
  op_expense: ["admin", "billing"],
  op_report: ["admin", "billing"],
  op_timecard: ["admin"],
  op_payroll: ["admin"],
  op_purchase: ["admin", "inventory"],
  op_lot: ["admin", "inventory", "vet", "nurse"],
  op_movement: ["admin", "inventory"],
  op_balance: ["admin", "inventory", "vet", "nurse"],
  op_dispense: ["admin", "inventory", "vet", "nurse"],
  op_return: ["admin", "inventory"],
  op_template: ["admin", "vet", "nurse"],
  op_encounter: ["admin", "vet", "nurse"],
  op_prescription: ["admin", "vet", "inventory"],
  op_treatment: ["admin", "vet", "nurse", "billing"],
  op_surgery: ["admin", "vet", "nurse"],
  op_anaesthesia: ["admin", "vet", "nurse"],
  op_lab: ["admin", "vet", "nurse"],
  op_imaging: ["admin", "vet", "nurse"],
  op_result: ["admin", "vet", "nurse"],
  op_prevention: ["admin", "vet", "nurse", "reception"],
  op_chip: ["admin", "vet", "nurse", "reception"],
  op_blood: ["admin", "vet", "nurse"],
  op_transfusion: ["admin", "vet"],
  op_planCare: ["admin", "vet", "nurse"],
  op_stay: ["admin", "vet", "nurse", "reception"],
  op_field: ["admin", "vet", "nurse", "reception"],
  op_herd: ["admin", "vet", "nurse"],
  op_campaign: ["admin", "vet", "nurse"],
  op_equine: ["admin", "reception", "billing"],
  op_breeding: ["admin", "vet"],
  op_adoption: ["admin", "vet", "nurse", "reception"],
  op_travel: ["admin", "vet", "nurse"],
  op_aftercare: ["admin", "vet"],
  op_message: ["admin", "vet", "nurse", "reception"],
  op_share: ["admin", "vet"],
  op_video: ["admin", "vet", "nurse", "reception"],
  op_exchange: ["admin"],
};
export function decimals(currency: string) {
  if (["KWD", "OMR", "BHD", "JOD", "TND", "IQD", "LYD"].includes(currency))
    return 3;
  if (
    [
      "JPY",
      "KRW",
      "VND",
      "CLP",
      "XOF",
      "XAF",
      "XPF",
      "RWF",
      "BIF",
      "DJF",
      "GNF",
      "KMF",
      "PYG",
      "UGX",
      "VUV",
    ].includes(currency)
  )
    return 0;
  return 2;
}

// Includes roles with workflow actions on existing entries, even when creation is automatic.
export const workActions: Record<string, string[]> = {
  op_branch: ["admin"],
  op_policy: ["admin"],
  op_ownership: ["admin", "reception"],
  op_duplicate: ["admin", "nurse", "reception", "vet"],
  op_shift: ["admin", "reception"],
  op_block: ["admin", "reception"],
  op_slots: ["admin", "vet", "nurse", "reception"],
  op_queue: ["admin", "nurse", "reception", "vet"],
  op_offer: ["admin", "nurse", "reception", "vet"],
  op_rate: ["admin"],
  op_invoice: ["admin", "billing", "reception"],
  op_deposit: ["admin", "billing"],
  op_payment: ["admin", "billing"],
  op_refund: ["admin", "billing"],
  op_claim: ["admin", "billing", "reception"],
  op_plan: ["admin", "billing", "reception"],
  op_redeem: ["admin", "billing", "reception", "vet"],
  op_rule: ["admin"],
  op_earning: ["admin", "billing"],
  op_journal: [],
  op_expense: ["admin", "billing"],
  op_report: [],
  op_timecard: ["admin"],
  op_payroll: ["admin"],
  op_purchase: ["admin", "inventory"],
  op_lot: ["admin", "inventory"],
  op_movement: ["admin", "inventory"],
  op_balance: [],
  op_dispense: ["admin", "inventory", "vet"],
  op_return: ["admin", "inventory"],
  op_template: ["admin", "vet"],
  op_encounter: ["admin", "nurse", "vet"],
  op_prescription: ["admin", "vet"],
  op_treatment: ["admin", "billing", "nurse", "vet"],
  op_surgery: ["admin", "vet"],
  op_anaesthesia: ["admin", "nurse", "vet"],
  op_lab: ["admin", "nurse", "vet"],
  op_imaging: ["admin", "nurse", "vet"],
  op_result: ["admin", "nurse", "vet"],
  op_prevention: ["admin", "nurse", "vet"],
  op_chip: ["admin", "nurse", "reception", "vet"],
  op_blood: ["admin", "nurse", "vet"],
  op_transfusion: ["admin", "vet"],
  op_planCare: ["admin", "nurse", "vet"],
  op_stay: ["admin", "nurse", "reception", "vet"],
  op_field: ["admin", "nurse", "reception", "vet"],
  op_herd: ["admin", "nurse", "vet"],
  op_campaign: ["admin", "nurse", "vet"],
  op_equine: ["admin", "billing", "reception"],
  op_breeding: ["admin", "vet"],
  op_adoption: ["admin", "nurse", "reception", "vet"],
  op_travel: ["admin", "nurse", "vet"],
  op_aftercare: ["admin", "vet"],
  op_message: ["admin", "nurse", "reception", "vet"],
  op_share: ["admin", "vet"],
  op_video: ["admin", "nurse", "reception", "vet"],
  op_exchange: ["admin"],
};
