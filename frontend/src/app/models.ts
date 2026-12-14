export type Role =
  | "admin"
  | "vet"
  | "nurse"
  | "reception"
  | "billing"
  | "inventory";
export interface Session {
  user: {
    id: string;
    name: string;
    email: string;
    role: Role;
    deskBranch?: string;
    mfa?: boolean;
    federated?: boolean;
  };
  tenant: {
    id: string;
    name: string;
    code: string;
    country: string;
    currency: string;
    timeZone: string;
  };
  csrfToken: string;
}
export interface Owner {
  id: string;
  name: string;
  phone: string;
  email: string;
  notes: string;
  version: number;
}
export interface Animal {
  id: string;
  ownerId: string;
  name: string;
  species: string;
  breed: string;
  sex: string;
  birthDate: string | null;
  weightKg: number | null;
  microchip: string;
  alerts: string[];
  version: number;
  ownerName: string;
}
export interface CareTask {
  id: string;
  admissionId: string;
  name: string;
  kind: string;
  dueAt: string;
  status: string;
  actualAt: string | null;
  recordedAt: string | null;
  performedBy: string | null;
  note: string | null;
  version: number;
}
export interface ResultHistory {
  fromStatus: string | null;
  toStatus: string;
  summary: string;
  actor: string;
  actorId?: string;
  at: string;
}
export interface LabResult {
  id: string;
  admissionId: string;
  name: string;
  status: string;
  summary: string | null;
  reviewedBy: string | null;
  reviewedAt: string | null;
  version: number;
  history?: ResultHistory[];
}
export interface Handover {
  note: string;
  fromStaff: string;
  toStaff: string;
  toStaffId?: string | null;
  acceptedAt: string | null;
  acceptedBy: string | null;
  version: number;
}
export interface Discharge {
  medicalApproved: boolean;
  instructionsReady: boolean;
  medicinesReady: boolean;
  followUpAssigned: boolean;
  ownerInformed: boolean;
}
export interface Admission {
  visitId?: string | null;
  pendingVisit?: string;
  id: string;
  animalId: string;
  animalName: string;
  species: string;
  ownerName: string;
  ward: string;
  bed: string;
  condition: string;
  conditionAssessedAt: string | null;
  conditionAssessedBy: string | null;
  reason: string;
  attending: string;
  nurse: string;
  stage: string;
  admittedAt: string;
  dischargedAt: string | null;
  disposition?: string | null;
  departureNote?: string | null;
  version: number;
  alerts: string[];
  tasks: CareTask[];
  results: LabResult[];
  handover: Handover | null;
  discharge: Discharge;
}
export interface Whiteboard {
  patients: Admission[];
  serverTime: string;
  revision: number | string;
  total?: number;
  limit?: number;
  truncated?: boolean;
  more?: boolean;
}
export interface ModuleField {
  key: string;
  label: string;
  type:
    | "text"
    | "textarea"
    | "number"
    | "date"
    | "datetime"
    | "select"
    | "checkbox";
  options?: string[];
  required?: boolean;
}
export interface ModuleDefinition {
  id: string;
  name: string;
  group: string;
  description: string;
  fields: ModuleField[];
  states: string[];
  primaryAction: string;
  [key: string]: unknown;
}
export interface ModuleRecord {
  transaction?: { state: string; version: number; assigned: string | null; due: string | null } | null;
  id: string;
  moduleId: string;
  title: string;
  status: string;
  data: Record<string, unknown>;
  version: number;
  createdAt: string;
  updatedAt: string;
}
export interface AuditEvent {
  hasDetail?: boolean;
  actorId?: string;
  requestId?: string;
  id: string;
  at: string;
  actor: string;
  action: string;
  entityType: string;
  entityId: string;
  summary: string;
}
