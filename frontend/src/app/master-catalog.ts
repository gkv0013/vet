export interface MasterList {
  key: string;
  title: string;
  singular: string;
  parent?: string;
  amount?: "percent" | "price";
}
interface MasterGroup {
  title: string;
  lists: MasterList[];
}
export const masterGroups: MasterGroup[] = [
  {
    title: "Practice setup",
    lists: [
      { key: "departments", title: "Departments", singular: "department" },
      {
        key: "specialties",
        title: "Specialties",
        singular: "specialty",
        parent: "departments",
      },
      { key: "locations", title: "Locations", singular: "location" },
      { key: "designations", title: "Designations", singular: "designation" },
    ],
  },
  {
    title: "Animals & wards",
    lists: [
      { key: "species", title: "Species", singular: "species" },
      { key: "breeds", title: "Breeds", singular: "breed", parent: "species" },
      { key: "wards", title: "Wards", singular: "ward" },
      {
        key: "kennels",
        title: "Kennels & beds",
        singular: "kennel",
        parent: "wards",
      },
    ],
  },
  {
    title: "Clinical lists",
    lists: [
      {
        key: "complaints",
        title: "Chief complaints",
        singular: "chief complaint",
      },
      { key: "diagnoses", title: "Diagnoses", singular: "diagnosis" },
      { key: "vitals", title: "Vital signs", singular: "vital sign" },
      { key: "procedures", title: "Procedures", singular: "procedure" },
      { key: "vaccines", title: "Vaccines", singular: "vaccine" },
    ],
  },
  {
    title: "Services & diagnostics",
    lists: [
      { key: "services", title: "Services", singular: "service" },
      { key: "tests", title: "Lab tests", singular: "lab test" },
      { key: "specimens", title: "Specimen types", singular: "specimen type" },
      { key: "laboratories", title: "Laboratories", singular: "laboratory" },
    ],
  },
  {
    title: "Products & suppliers",
    lists: [
      { key: "products", title: "Products", singular: "product" },
      { key: "medicines", title: "Medicines", singular: "medicine" },
      { key: "units", title: "Units of measure", singular: "unit" },
      { key: "suppliers", title: "Suppliers", singular: "supplier" },
      {
        key: "manufacturers",
        title: "Manufacturers",
        singular: "manufacturer",
      },
    ],
  },
  {
    title: "Billing setup",
    lists: [
      {
        key: "tariffs",
        title: "Service tariffs",
        singular: "tariff",
        parent: "services",
        amount: "price",
      },
      {
        key: "taxes",
        title: "Tax rates",
        singular: "tax rate",
        amount: "percent",
      },
      {
        key: "discounts",
        title: "Discounts",
        singular: "discount",
        amount: "percent",
      },
      { key: "payers", title: "Payers", singular: "payer" },
    ],
  },
];
export const masterLists = masterGroups.flatMap((g) => g.lists);
export const masterByKey = new Map(masterLists.map((m) => [m.key, m]));
export const masterFields: Record<string, string> = {
  species: "species",
  care_item: "vaccines",
  breed: "breeds",
  ward: "wards",
  service: "services",
  receiving_service: "services",
  chief_complaint: "complaints",
  problem: "diagnoses",
  observation_name: "vitals",
  procedure: "procedures",
  test_name: "tests",
  specimen_type: "specimens",
  laboratory: "laboratories",
  product_name: "products",
  medicine: "medicines",
  stock_unit: "units",
  quantity_unit: "units",
  unit: "units",
};
export interface MasterRow {
  id: string;
  code: string;
  name: string;
  parentId: string | null;
  parentName: string | null;
  active: boolean;
  amount: number | null;
  notes: string;
  version: number;
  updatedAt: string;
}
