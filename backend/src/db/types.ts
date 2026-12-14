import type { ColumnType, Generated, Insertable, Selectable, Updateable } from "kysely";

type Timestamp = ColumnType<Date, Date | string | undefined, Date | string>;
type Json = ColumnType<unknown, string | undefined, string>;

export interface UsersTable {
  id: string;
  email: string | null;
  phone: string | null;
  status: Generated<"active" | "suspended" | "deleted">;
  cohorts: Generated<string[]>;
  country: Generated<string>;
  created_at: Timestamp;
  updated_at: Timestamp;
  deleted_at: Date | null;
}

export interface ProfilesTable {
  user_id: string;
  display_name: Generated<string>;
  avatar_path: string | null;
  birth_date: ColumnType<Date | null, string | null | undefined, string | null>;
  sex: "male" | "female" | null;
  height_cm: ColumnType<string | null, number | null | undefined, number | null>;
  weight_kg: ColumnType<string | null, number | null | undefined, number | null>;
  goal: "lose_fat" | "build_muscle" | "tone" | "maintain" | null;
  activity_level: "sedentary" | "light" | "moderate" | "active" | "very_active" | null;
  experience: "beginner" | "intermediate" | "advanced" | null;
  language: Generated<"ar" | "en">;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export interface GymsTable {
  id: Generated<string>;
  name: string;
  slug: string;
  owner_user_id: string;
  city: Generated<string>;
  currency: Generated<string>;
  status: Generated<"active" | "suspended" | "closed">;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export interface GymBranchesTable {
  id: Generated<string>;
  gym_id: string;
  name: string;
  city: Generated<string>;
  address: Generated<string>;
  latitude: number | null;
  longitude: number | null;
  timezone: Generated<string>;
  opening_hours: Json;
  status: Generated<"active" | "closed">;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export interface RolesTable {
  code: string;
  scope: "platform" | "gym" | "branch" | "self";
  rank: number;
  description: string;
}

export interface PermissionsTable {
  code: string;
  description: string;
}

export interface RolePermissionsTable {
  role_code: string;
  permission_code: string;
}

export interface UserRolesTable {
  id: Generated<string>;
  user_id: string;
  role_code: string;
  gym_id: string | null;
  branch_id: string | null;
  granted_by: string | null;
  created_at: Timestamp;
}

export interface AuditLogsTable {
  id: Generated<string>;
  actor_user_id: string | null;
  action: string;
  entity_type: string;
  entity_id: string | null;
  gym_id: string | null;
  before: Json | null;
  after: Json | null;
  ip: string | null;
  user_agent: string | null;
  request_id: string | null;
  created_at: Timestamp;
}

export interface FeatureFlagsTable {
  key: string;
  description: Generated<string>;
  enabled: Generated<boolean>;
  created_at: Timestamp;
  updated_at: Timestamp;
}

export interface FeatureFlagRulesTable {
  id: Generated<string>;
  flag_key: string;
  priority: Generated<number>;
  country: string | null;
  gym_id: string | null;
  cohort: string | null;
  min_app_version: string | null;
  max_app_version: string | null;
  percentage: number | null;
  enabled: boolean;
  created_at: Timestamp;
}

export interface PushDevicesTable {
  id: Generated<string>;
  user_id: string;
  token: string;
  platform: "android" | "ios" | "web";
  app_version: string | null;
  last_seen_at: Timestamp;
  created_at: Timestamp;
}

export interface DB {
  users: UsersTable;
  profiles: ProfilesTable;
  gyms: GymsTable;
  gym_branches: GymBranchesTable;
  roles: RolesTable;
  permissions: PermissionsTable;
  role_permissions: RolePermissionsTable;
  user_roles: UserRolesTable;
  audit_logs: AuditLogsTable;
  feature_flags: FeatureFlagsTable;
  feature_flag_rules: FeatureFlagRulesTable;
  push_devices: PushDevicesTable;
}

export type User = Selectable<UsersTable>;
export type Profile = Selectable<ProfilesTable>;
export type Gym = Selectable<GymsTable>;
export type GymBranch = Selectable<GymBranchesTable>;
export type NewAuditLog = Insertable<AuditLogsTable>;
export type ProfileUpdate = Updateable<ProfilesTable>;
